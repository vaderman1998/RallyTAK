// Runs RallyTAK's server code against a real taky server
// (https://github.com/tkuester/taky). Skipped unless RALLYTAK_TAKY names a
// folder holding two unpacked taky client packages, `c1` and `c2`:
//
//   RALLYTAK_TAKY=<folder> RALLYTAK_TAKY_HOST=127.0.0.1 \
//   RALLYTAK_TAKY_PORT=18089 RALLYTAK_TAKY_API=18443 flutter test test/live_taky_test.dart
//
// With RALLYTAK_TAKY_PLAIN=1 the server is one set up with `--no-ssl`: an
// address and a port, no certificates. taky's package server turns everyone
// away in that mode, so the package tests are left out.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tandemtak/core/cot/cot_builders.dart';
import 'package:tandemtak/core/cot/cot_event.dart';
import 'package:tandemtak/core/settings.dart';
import 'package:tandemtak/core/tak/data_package.dart';
import 'package:tandemtak/core/tak/package_client.dart';
import 'package:tandemtak/core/tak/tak_connection.dart';

final _dir = Platform.environment['RALLYTAK_TAKY'];
final _host = Platform.environment['RALLYTAK_TAKY_HOST'] ?? '127.0.0.1';
final _port = int.parse(Platform.environment['RALLYTAK_TAKY_PORT'] ?? '8089');
final _api = int.parse(Platform.environment['RALLYTAK_TAKY_API'] ?? '8443');

final _plain = Platform.environment['RALLYTAK_TAKY_PLAIN'] == '1';

ServerConfig _config(String sub) {
  if (_plain) return ServerConfig(name: 'taky', host: _host, port: _port, tls: false);
  final certs = Directory('$_dir/$sub/certs').listSync().whereType<File>().map((f) => f.path).toList();
  bool isCa(String p) => p.replaceAll('\\', '/').split('/').last.startsWith('server');
  return ServerConfig(
    name: 'taky',
    host: _host,
    port: _port,
    apiPort: _api,
    caP12Path: certs.firstWhere((p) => p.endsWith('.p12') && isCa(p)),
    clientP12Path: certs.firstWhere((p) => p.endsWith('.p12') && !isCa(p)),
  );
}

class _Client {
  _Client(String sub, this.callsign) : config = _config(sub), uid = 'RALLYTAK-TEST-$callsign' {
    conn = TakConnection(config, selfUid: uid, onEvent: (e) {
      seen.add(e);
      _events.add(e);
    });
  }
  final ServerConfig config;
  final String callsign;
  final String uid;
  late final TakConnection conn;
  final seen = <CotEvent>[];
  final _events = StreamController<CotEvent>.broadcast();

  Future<void> connect() async {
    // As the app does: say who this is again whenever the link comes back,
    // which is what lets the server route messages addressed by callsign.
    conn.onConnected = () => conn.send(buildSelfSa(
        uid: uid, callsign: callsign, team: 'Cyan', role: 'Team Member', lat: 39.5, lon: -104.9, staleSec: 120));
    conn.start();
    final until = DateTime.now().add(const Duration(seconds: 20));
    while (!conn.isConnected) {
      if (DateTime.now().isAfter(until)) fail('$callsign did not connect: ${conn.lastError.value}');
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    sa();
  }

  /// Sends once the link is up, waiting out a reconnect.
  Future<void> send(CotEvent e) async {
    for (var i = 0; i < 200 && !conn.send(e); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  void sa() => expect(
      conn.send(buildSelfSa(
          uid: uid, callsign: callsign, team: 'Cyan', role: 'Team Member', lat: 39.5, lon: -104.9, staleSec: 120)),
      isTrue);

  Future<CotEvent> waitFor(bool Function(CotEvent e) test, String what, {void Function()? resend}) async {
    // taky drops a client now and then and loses what was in flight, so
    // something that did not arrive is sent again before giving up.
    for (var attempt = 0; attempt < 4; attempt++) {
      for (final e in seen) {
        if (test(e)) return e;
      }
      try {
        return await _events.stream.firstWhere(test).timeout(const Duration(seconds: 5));
      } on TimeoutException {
        resend?.call();
      }
    }
    fail('$callsign never got $what');
  }
}

void main() {
  final skip = _dir == null ? 'set RALLYTAK_TAKY to run against a taky server' : null;
  final skipPackages = skip ?? (_plain ? 'taky serves no packages without certificates' : null);

  late _Client a, b;
  setUpAll(() async {
    if (_dir == null) return;
    a = _Client('c1', 'RALLY1');
    b = _Client('c2', 'RALLY2');
    await a.connect();
    await b.connect();
  });
  tearDownAll(() async {
    if (_dir == null) return;
    await a.conn.stop();
    await b.conn.stop();
  });

  test('each client sees the other', () async {
    final seenByB = await b.waitFor((e) => e.uid == a.uid, "RALLY1's position");
    expect(seenByB.callsign, 'RALLY1');
    a.sa();
    b.sa();
    final seenByA = await a.waitFor((e) => e.uid == b.uid, "RALLY2's position");
    expect(seenByA.callsign, 'RALLY2');
  }, skip: skip);

  test('a marker reaches the other client', () async {
    final m = buildMarker(name: 'Live test point', lat: 39.51, lon: -104.91, creatorUid: a.uid, creatorCallsign: 'RALLY1');
    await a.send(m);
    final got = await b.waitFor((e) => e.uid == m.uid, 'the marker', resend: () => a.conn.send(m));
    expect(got.type, m.type);
  }, skip: skip);

  test('a chat message reaches the other client', () async {
    final c = buildChat(senderUid: a.uid, senderCallsign: 'RALLY1', text: 'hello from the live test');
    await a.send(c);
    final got = await b.waitFor((e) => e.uid == c.uid, 'the chat message', resend: () => a.conn.send(c));
    expect(got.detailXml, contains('hello from the live test'));
  }, skip: skip);

  test('a data package goes up, is offered, fetched and acknowledged', () async {
    final pkg = DataPackage.ofEvents('Live test ${DateTime.now().millisecondsSinceEpoch}', [
      buildMarker(name: 'Packed point', lat: 39.52, lon: -104.92, creatorUid: a.uid, creatorCallsign: 'RALLY1'),
    ]);
    final zip = pkg.toZip();
    final hash = DataPackage.sha256Of(zip);

    final url = await PackageClient.upload(a.config, pkg.fileName, zip, a.uid);
    expect(url, contains('://'));
    // A second upload of the same file finds it already there.
    expect(await PackageClient.upload(a.config, pkg.fileName, zip, a.uid), isNotEmpty);

    final share = FileShare(
        fileName: pkg.fileName,
        url: url,
        size: zip.length,
        sha256: hash,
        senderUid: a.uid,
        senderCallsign: 'RALLY1',
        name: pkg.name);
    void offerIt() => a.conn.send(share.toEvent(toCallsigns: ['RALLY2'], ackUid: 'ack-live-1'));
    offerIt();

    final offer = FileShare.fromEvent(
        await b.waitFor((e) => e.type == FileShare.requestType, 'the offer', resend: offerIt));
    expect(offer, isNotNull);
    expect(offer!.sha256, hash);
    final Uint8List got = await PackageClient.download(offer, via: b.config, receiverCallsign: 'RALLY2');
    expect(DataPackage.sha256Of(got), hash);
    expect(DataPackage.read(got, fallbackName: 'x').items, hasLength(1));

    void ackIt() => b.conn.send(offer.ack(selfUid: b.uid, success: true, reason: 'Received')!);
    ackIt();
    final ack = FileShareAck.fromEvent(
        await a.waitFor((e) => e.type == FileShare.ackType, 'the acknowledgement', resend: ackIt));
    expect(ack?.ackUid, 'ack-live-1');
    expect(ack?.success, isTrue);

    expect(DataPackage.sha256Of(await PackageClient.fetch(b.config, hash)), hash);
  }, skip: skipPackages);

  test('a package posted for everyone shows in the server list', () async {
    final pkg = DataPackage.ofEvents('Public test ${DateTime.now().millisecondsSinceEpoch}', [
      buildMarker(name: 'Public point', lat: 39.53, lon: -104.93, creatorUid: a.uid, creatorCallsign: 'RALLY1'),
    ]);
    final zip = pkg.toZip();
    await PackageClient.upload(a.config, pkg.fileName, zip, a.uid, public: true);
    final listed = await PackageClient.list(b.config);
    expect(listed.map((p) => p.hash), contains(DataPackage.sha256Of(zip)));
  }, skip: skipPackages);
}
