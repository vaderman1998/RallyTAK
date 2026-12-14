import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart' show X509Utils;
import 'package:flutter/foundation.dart';

import '../cot/cot_builders.dart';
import '../cot/cot_event.dart';
import '../proto/wire.dart';
import '../app_log.dart';
import '../settings.dart';
import 'cert_info.dart';
import 'takproto.dart';

enum LinkState { disabled, connecting, connected, waiting }

/// A streaming connection to one TAK server.
///
/// Speaks CoT XML at first and upgrades to TAK Protocol v1 (protobuf) when
/// the server offers it. Keeps itself alive with pings and redials with
/// backoff when the link drops.
class TakConnection {
  TakConnection(this.config, {required this.selfUid, required this.onEvent});

  final ServerConfig config;
  final String selfUid;
  final void Function(CotEvent event) onEvent;

  final ValueNotifier<LinkState> state = ValueNotifier(LinkState.disabled);

  /// Human-readable reason for the most recent failure, if any.
  final ValueNotifier<String?> lastError = ValueNotifier(null);

  /// The certificate the server showed when the last attempt failed because
  /// it could not be verified, for asking the user whether to trust it.
  final ValueNotifier<CertInfo?> refusedCert = ValueNotifier(null);

  /// Called each time the link comes up, so the owner can announce itself.
  void Function()? onConnected;

  // Timing follows the reference TAK client behaviour.
  static const _connectTimeout = Duration(seconds: 20);
  static const _rxStale = Duration(seconds: 15);
  static const _pingEvery = Duration(milliseconds: 4500);
  static const _rxTimeout = Duration(seconds: 25);
  static const _negotiationTimeout = Duration(seconds: 60);
  static const _backoff = [0, 2, 4, 8, 16, 30];
  static const _maxFrame = 8 * 1024 * 1024;
  static final _endToken = ascii.encode('</event>');

  Socket? _socket;
  StreamSubscription<Uint8List>? _sub;
  Timer? _tick;
  Timer? _redial;
  bool _running = false;
  int _attempt = 0;
  int _generation = 0;

  final BytesBuilder _rx = BytesBuilder(copy: false);
  bool _protoMode = false;
  bool _awaitingProtoResponse = false;
  DateTime? _protoRequestedAt;
  final List<CotEvent> _held = [];

  DateTime _lastRx = DateTime.now();
  DateTime _lastPing = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime? _connectedAt;
  bool _serverAnswersPings = false;

  bool get isConnected => state.value == LinkState.connected;
  bool get usingProtobuf => _protoMode;

  void start() {
    if (_running) return;
    _running = true;
    _attempt = 0;
    _dial();
  }

  Future<void> stop() async {
    _running = false;
    _redial?.cancel();
    await _teardown();
    state.value = LinkState.disabled;
  }

  /// Sends [e] if the link is up. Returns false when it was not sent.
  bool send(CotEvent e) {
    final s = _socket;
    if (s == null || !isConnected) return false;
    if (_awaitingProtoResponse) {
      // The protocol forbids XML between our upgrade request and the reply.
      if (_held.length < 64) _held.add(e);
      return true;
    }
    try {
      s.add(_protoMode ? TakProto.encodeStream(e) : utf8.encode(e.toXml()));
      return true;
    } catch (err) {
      _fail('send failed: $err');
      return false;
    }
  }

  Future<void> _dial() async {
    if (!_running) return;
    final gen = ++_generation;
    state.value = LinkState.connecting;
    try {
      final socket = await _open();
      if (gen != _generation || !_running) {
        socket.destroy();
        return;
      }
      socket.setOption(SocketOption.tcpNoDelay, true);
      _socket = socket;
      _rx.clear();
      _protoMode = false;
      _awaitingProtoResponse = false;
      _held.clear();
      _serverAnswersPings = false;
      _lastRx = DateTime.now();
      _connectedAt = DateTime.now();
      lastError.value = null;
      refusedCert.value = null;
      state.value = LinkState.connected;
      AppLog.add('server', '${config.name}: connected to ${config.host}:${config.port}');

      _sub = socket.listen(
        _onData,
        onError: (Object e) => _fail('$e'),
        onDone: () => _fail('server closed the connection'),
        cancelOnError: true,
      );
      if (config.username.isNotEmpty) {
        socket.add(utf8.encode('<?xml version="1.0"?><auth><cot username="${CotEvent.escape(config.username)}" '
            'password="${CotEvent.escape(config.password)}" uid="${CotEvent.escape(selfUid)}"/></auth>'));
      }
      _tick = Timer.periodic(const Duration(seconds: 1), (_) => _onTick());
      onConnected?.call();
    } catch (e) {
      if (gen != _generation) return;
      // Asked once, not at every redial.
      if (config.tls && isCertificateFailure(e) && refusedCert.value == null) unawaited(_noteRefused());
      _fail(_describe(e));
    }
  }

  /// Finds out which certificate the server showed, so it can be offered to
  /// the user to trust.
  Future<void> _noteRefused() async {
    SecurityContext? ctx;
    try {
      ctx = securityContextFor(config);
    } catch (_) {
      // Unreadable certificate files: probe without them.
    }
    final cert = await probeCertificate(config.host, config.port, context: ctx);
    if (cert != null && _running && !isConnected) refusedCert.value = cert;
  }

  Future<Socket> _open() =>
      config.tls ? openTls(config, config.port) : Socket.connect(config.host, config.port, timeout: _connectTimeout);

  /// Opens a TLS connection to [port] on the server with its configured
  /// trust anchors and client identity. [verifyHost] overrides the name the
  /// server certificate is checked against.
  static Future<SecureSocket> openTls(ServerConfig config, int port, {String? verifyHost}) async {
    final hasCustomCa = hasCustomCaFor(config);
    final ctx = securityContextFor(config);

    X509Certificate? rejected;
    final raw = await Socket.connect(config.host, port, timeout: _connectTimeout);
    try {
      return await secureChecked(
        raw,
        host: verifyHost ?? config.host,
        context: ctx,
        trusted: config.trustedCerts,
        allowAny: config.allowUntrusted,
        timeout: _connectTimeout,
        onRejected: (cert) => rejected = cert,
      );
    } catch (e) {
      raw.destroy();
      // TAK server certificates are usually issued to a name other than the
      // address people connect to, and TAK clients trust the configured CA
      // rather than the hostname. When a private CA is configured, retry once
      // verifying against the name the certificate itself carries: the chain
      // must still validate against that CA, so this does not weaken trust.
      final cert = rejected;
      if (verifyHost == null && hasCustomCa && cert != null) {
        final name = _certName(cert);
        if (name != null && name != config.host) return openTls(config, port, verifyHost: name);
      }
      rethrow;
    }
  }

  /// Whether [config] names a truststore of its own.
  static bool hasCustomCaFor(ServerConfig config) => _exists(config.caP12Path) || _exists(config.caPemPath);

  /// The trust anchors and client identity configured for a server. Shared
  /// with the server's HTTPS API, which authenticates the same way.
  static SecurityContext securityContextFor(ServerConfig config) {
    final ctx = SecurityContext(withTrustedRoots: !hasCustomCaFor(config));
    if (_exists(config.caP12Path)) {
      ctx.setTrustedCertificates(config.caP12Path!, password: config.caP12Password);
    }
    if (_exists(config.caPemPath)) {
      ctx.setTrustedCertificates(config.caPemPath!);
    }
    if (_exists(config.clientP12Path)) {
      ctx.useCertificateChain(config.clientP12Path!, password: config.clientP12Password);
      ctx.usePrivateKey(config.clientP12Path!, password: config.clientP12Password);
    } else if (_exists(config.clientCertPemPath) && _exists(config.clientKeyPemPath)) {
      ctx.useCertificateChain(config.clientCertPemPath!);
      ctx.usePrivateKey(config.clientKeyPemPath!);
    }
    return ctx;
  }

  static bool _exists(String? path) => path != null && path.isNotEmpty && File(path).existsSync();

  static String? _certName(X509Certificate cert) {
    try {
      final parsed = X509Utils.x509CertificateFromPem(cert.pem);
      final sans = parsed.tbsCertificate?.extensions?.subjectAlternativNames;
      if (sans != null && sans.isNotEmpty) return sans.first;
    } catch (_) {}
    final m = RegExp(r'CN=([^/,]+)').firstMatch(cert.subject);
    return m?.group(1)?.trim();
  }

  String _describe(Object e) => describeError(e);

  /// A short, readable reason for a connection failure.
  static String describeError(Object e) {
    if (e is HandshakeException) {
      if (isCertificateFailure(e)) {
        return e.message.contains(pinMismatchMessage)
            ? 'The server is showing a different certificate from the one you trusted'
            : "The server's certificate could not be verified";
      }
      return 'TLS handshake failed: ${e.osError?.message ?? e.message}. '
          'Check the truststore and client certificate for this server.';
    }
    if (e is TlsException) return 'TLS error: ${e.osError?.message ?? e.message}';
    if (e is SocketException) return e.osError?.message ?? e.message;
    if (e is TimeoutException) return 'connection timed out';
    return '$e';
  }

  void _onTick() {
    final now = DateTime.now();
    if (_awaitingProtoResponse && now.difference(_protoRequestedAt!) > _negotiationTimeout) {
      _fail('server did not answer the protocol upgrade request');
      return;
    }
    final silent = now.difference(_lastRx);
    if (_serverAnswersPings && silent > _rxTimeout) {
      _fail('no data from server for ${silent.inSeconds}s');
      return;
    }
    if (silent > _rxStale && now.difference(_lastPing) > _pingEvery && !_awaitingProtoResponse) {
      _lastPing = now;
      send(buildPing(selfUid));
    }
  }

  void _onData(Uint8List chunk) {
    _lastRx = DateTime.now();
    _rx.add(chunk);
    var buf = _rx.takeBytes();
    var offset = 0;
    while (offset < buf.length) {
      final consumed = _protoMode ? _readProto(buf, offset) : _readXml(buf, offset);
      if (consumed <= 0) break;
      offset += consumed;
    }
    if (offset < buf.length) {
      if (buf.length - offset > _maxFrame) {
        _fail('oversized frame from server');
        return;
      }
      _rx.add(Uint8List.sublistView(buf, offset));
    }
  }

  /// Consumes one XML event. Returns bytes consumed, or 0 if incomplete.
  int _readXml(Uint8List buf, int offset) {
    final end = _indexOf(buf, _endToken, offset);
    if (end < 0) return 0;
    final stop = end + _endToken.length;
    final xml = utf8.decode(Uint8List.sublistView(buf, offset, stop), allowMalformed: true);
    final e = CotEvent.tryParse(xml, source: CotSource.server, sourceName: config.name);
    if (e != null) _dispatch(e);
    return stop - offset;
  }

  /// Consumes one protobuf frame. Returns bytes consumed, or 0 if incomplete.
  int _readProto(Uint8List buf, int offset) {
    var p = offset;
    while (p < buf.length && buf[p] != TakProto.magic) {
      p++; // resync on the magic byte
    }
    if (p >= buf.length) return buf.length - offset;
    final len = readBareVarint(buf, p + 1);
    if (len == null) return p == offset ? 0 : p - offset;
    final (size, used) = len;
    if (size > _maxFrame) {
      _fail('oversized frame from server');
      return 0;
    }
    final start = p + 1 + used;
    if (start + size > buf.length) return p == offset ? 0 : p - offset;
    final e = TakProto.decodeMessage(Uint8List.sublistView(buf, start, start + size),
        source: CotSource.server, sourceName: config.name);
    if (e != null) _dispatch(e);
    return start + size - offset;
  }

  static int _indexOf(Uint8List hay, List<int> needle, int from) {
    final last = hay.length - needle.length;
    outer:
    for (var i = from; i <= last; i++) {
      for (var j = 0; j < needle.length; j++) {
        if (hay[i + j] != needle[j]) continue outer;
      }
      return i;
    }
    return -1;
  }

  void _dispatch(CotEvent e) {
    if (e.isPong || (e.isPing && e.uid == '$selfUid-ping')) {
      _serverAnswersPings = true;
      return;
    }
    if (e.isTakControl) {
      _onControl(e);
      return;
    }
    if (e.uid == selfUid && !e.isChat) return; // our own SA echoed back
    onEvent(e);
  }

  void _onControl(CotEvent e) {
    final control = e.child('TakControl');
    if (e.type == 't-x-takp-v' && !_protoMode && !_awaitingProtoResponse) {
      final versions = control?.childElements
              .where((x) => x.name.local == 'TakProtocolSupport')
              .map((x) => x.getAttribute('version'))
              .toList() ??
          const <String?>[];
      if (!versions.contains('1')) return;
      final now = DateTime.now().toUtc();
      final req = CotEvent(
        uid: e.uid,
        type: 't-x-takp-q',
        how: 'm-g',
        lat: 0,
        lon: 0,
        hae: 0,
        time: now,
        start: now,
        stale: now.add(const Duration(seconds: 60)),
        detailXml: '<TakControl><TakRequest version="1"/></TakControl>',
      );
      try {
        _socket?.add(utf8.encode(req.toXml()));
        _awaitingProtoResponse = true;
        _protoRequestedAt = DateTime.now();
      } catch (err) {
        _fail('send failed: $err');
      }
    } else if (e.type == 't-x-takp-r' && _awaitingProtoResponse) {
      final ok = control?.getElement('TakResponse')?.getAttribute('status') == 'true';
      _awaitingProtoResponse = false;
      // From the byte after this event the stream is protobuf-framed.
      _protoMode = ok;
      final held = List<CotEvent>.of(_held);
      _held.clear();
      held.forEach(send);
    }
  }

  void _fail(String reason) {
    if (!_running) return;
    if (lastError.value != reason) AppLog.add('server', '${config.name} (${config.host}:${config.port}): $reason');
    lastError.value = reason;
    final heldFor = _connectedAt == null ? Duration.zero : DateTime.now().difference(_connectedAt!);
    if (heldFor > const Duration(seconds: 10)) _attempt = 0;
    _teardown();
    _generation++;
    final delay = _backoff[_attempt.clamp(0, _backoff.length - 1)];
    _attempt++;
    state.value = LinkState.waiting;
    _redial?.cancel();
    _redial = Timer(Duration(seconds: delay), _dial);
  }

  Future<void> _teardown() async {
    _tick?.cancel();
    _tick = null;
    _connectedAt = null;
    final sub = _sub;
    final socket = _socket;
    _sub = null;
    _socket = null;
    await sub?.cancel();
    socket?.destroy();
  }
}
