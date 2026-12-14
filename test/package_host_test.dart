import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tandemtak/core/cot/cot_event.dart';
import 'package:tandemtak/core/tak/data_package.dart';
import 'package:tandemtak/core/tak/package_client.dart';
import 'package:tandemtak/core/tak/package_host.dart';

void main() {
  final zip = Uint8List.fromList(List.generate(5000, (i) => i % 251));

  FileShare shareFor(PackageHost host, String id, {int? httpsPort}) => FileShare(
        fileName: 'plan.zip',
        url: host.urlFor(id, '127.0.0.1', 'ALPHA 1'),
        size: zip.length,
        sha256: DataPackage.sha256Of(zip),
        senderUid: 'uid-a',
        senderCallsign: 'ALPHA 1',
        name: 'Plan',
        peerHosted: true,
        httpsPort: httpsPort,
      );

  test('a package offered with no server is fetched by the recipient', () async {
    final host = PackageHost();
    String? fetchedBy;
    host.onFetched = (_, who) => fetchedBy = who;
    await host.start();
    addTearDown(host.stop);

    final share = shareFor(host, host.offer(zip, 'plan.zip'));
    expect(share.url, contains('/getfile?file='));
    final got = await PackageClient.download(share, receiverCallsign: 'BRAVO 2');
    expect(got, zip);
    expect(fetchedBy, 'BRAVO 2');
  });

  test('the same over the secure port, with a certificate made on the device', () async {
    final host = PackageHost();
    await host.start(identity: await HostIdentity.generate());
    addTearDown(host.stop);
    expect(host.httpsPort, isNotNull);

    final share = shareFor(host, host.offer(zip, 'plan.zip'), httpsPort: host.httpsPort);
    expect(await PackageClient.download(share, receiverCallsign: 'BRAVO 2'), zip);
  });

  test('nothing but what was offered can be fetched', () async {
    final host = PackageHost();
    await host.start();
    addTearDown(host.stop);
    host.offer(zip, 'plan.zip');

    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    for (final path in ['/getfile?file=1', '/getfile', '/', '/../etc/passwd']) {
      final res = await (await client.getUrl(Uri.parse('http://127.0.0.1:${host.httpPort}$path'))).close();
      expect(res.statusCode, 404, reason: path);
      await res.drain<void>();
    }
  });

  test('the offer says it is held on the device and where the secure port is', () {
    final share = FileShare(
      fileName: 'plan.zip',
      url: 'http://192.168.1.20:8080/getfile?file=7&sender=ALPHA%201',
      size: 10,
      sha256: 'ab',
      senderUid: 'uid-a',
      senderCallsign: 'ALPHA 1',
      name: 'Plan',
      peerHosted: true,
      httpsPort: 8443,
    );
    final e = share.toEvent(toCallsigns: ['BRAVO 2'], ackUid: 'ack-1');
    final back = FileShare.fromEvent(CotEvent.tryParse(e.toXml(), source: CotSource.meshSa)!)!;
    expect(back.peerHosted, isTrue);
    expect(back.httpsPort, 8443);
    expect(back.url, share.url);
    expect(back.ackUid, 'ack-1');
    expect(utf8.decode(utf8.encode(e.toXml())), contains('<dest callsign="BRAVO 2"/>'));

    // One sent through a server says neither.
    final viaServer = FileShare(
        fileName: 'a.zip', url: 'https://s/Marti/sync/content?hash=x', size: 1, sha256: 'x',
        senderUid: 'u', senderCallsign: 'A', name: 'A');
    expect(viaServer.toEvent(toCallsigns: ['B'], ackUid: 'k').toXml(), isNot(contains('peerHosted')));
  });

  test('picks the address on the network the recipient is on', () async {
    // Whatever this machine has, the answer is one of its own addresses.
    final own = await PackageHost.addressFacing('192.168.1.50');
    final all = [
      for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) ...i.addresses.map((a) => a.address),
    ];
    if (all.isEmpty) {
      expect(own, isNull);
    } else {
      expect(all, contains(own));
    }
  });
}
