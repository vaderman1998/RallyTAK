import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:basic_utils/basic_utils.dart';
import 'package:flutter/foundation.dart';

import '../app_log.dart';

/// A self-signed identity for the secure side of [PackageHost].
class HostIdentity {
  HostIdentity(this.certPem, this.keyPem);
  final String certPem;
  final String keyPem;

  static HostIdentity _make(int _) {
    final pair = CryptoUtils.generateRSAKeyPair(keySize: 2048);
    final private = pair.privateKey as RSAPrivateKey;
    final public = pair.publicKey as RSAPublicKey;
    final csr = X509Utils.generateRsaCsrPem({'CN': 'RallyTAK'}, private, public);
    return HostIdentity(
      X509Utils.generateSelfSignedCertificate(private, csr, 3650),
      CryptoUtils.encodeRSAPrivateKeyToPem(private),
    );
  }

  /// Makes a new identity off the UI thread; it takes a moment.
  static Future<HostIdentity> generate() => compute(_make, 0);
}

class _Offer {
  _Offer(this.bytes, this.fileName, this.expires);
  final Uint8List bytes;
  final String fileName;
  final DateTime expires;
}

/// Hands data packages straight to other devices on the same network, the
/// way TAK clients do when there is no server: the recipient is told an
/// address on this device and fetches the file from it.
///
/// It serves only files that were offered, each under a random number, and
/// only for a while.
class PackageHost {
  /// The ports TAK clients use for this; another is taken when one is busy
  /// (ATAK on the same phone holds them).
  static const int preferredHttpPort = 8080;
  static const int preferredHttpsPort = 8443;
  static const Duration offerLife = Duration(minutes: 30);

  HttpServer? _http;
  HttpServer? _https;
  final Map<String, _Offer> _offers = {};
  final Random _random = Random.secure();

  /// Called when someone has fetched an offered file, with what they said
  /// their callsign was.
  void Function(String fileName, String receiver)? onFetched;

  int? get httpPort => _http?.port;
  int? get httpsPort => _https?.port;
  bool get running => _http != null;

  /// Starts listening. [identity] adds the secure port; without it files
  /// go over plain HTTP only.
  Future<void> start({HostIdentity? identity}) async {
    if (_http != null) return;
    _http = await _bind(preferredHttpPort, null);
    _http!.listen(_serve, onError: (_) {});
    if (identity != null) {
      try {
        final ctx = SecurityContext()
          ..useCertificateChainBytes(utf8.encode(identity.certPem))
          ..usePrivateKeyBytes(utf8.encode(identity.keyPem));
        _https = await _bind(preferredHttpsPort, ctx);
        _https!.listen(_serve, onError: (_) {});
      } catch (e) {
        AppLog.add('direct', 'secure port not available: $e');
      }
    }
    AppLog.add('direct', 'serving packages on port ${_http!.port}'
        '${_https == null ? '' : ' and ${_https!.port} (secure)'}');
  }

  static Future<HttpServer> _bind(int preferred, SecurityContext? ctx) async {
    Future<HttpServer> on(int port) => ctx == null
        ? HttpServer.bind(InternetAddress.anyIPv4, port, shared: false)
        : HttpServer.bindSecure(InternetAddress.anyIPv4, port, ctx, shared: false);
    try {
      return await on(preferred);
    } on SocketException {
      return on(0);
    }
  }

  Future<void> stop() async {
    final http = _http, https = _https;
    _http = null;
    _https = null;
    _offers.clear();
    await http?.close(force: true);
    await https?.close(force: true);
  }

  /// Makes [zip] fetchable and returns the number it is filed under.
  String offer(Uint8List zip, String fileName) {
    final now = DateTime.now();
    _offers.removeWhere((_, o) => o.expires.isBefore(now));
    final id = '${_random.nextInt(0x7FFFFFFF)}';
    _offers[id] = _Offer(zip, fileName, now.add(offerLife));
    return id;
  }

  /// The address a recipient fetches offer [id] from, given the address
  /// this device has on their network.
  String urlFor(String id, String ownAddress, String senderCallsign) => Uri(
        scheme: 'http',
        host: ownAddress,
        port: httpPort,
        path: '/getfile',
        queryParameters: {'file': id, 'sender': senderCallsign},
      ).toString();

  Future<void> _serve(HttpRequest req) async {
    final res = req.response;
    try {
      final offer = req.uri.path == '/getfile' ? _offers[req.uri.queryParameters['file']] : null;
      if (req.method != 'GET' || offer == null || offer.expires.isBefore(DateTime.now())) {
        res.statusCode = HttpStatus.notFound;
        AppLog.add('direct', '${req.connectionInfo?.remoteAddress.address} asked for something not on offer');
      } else {
        res.statusCode = HttpStatus.ok;
        res.headers.contentType = ContentType('application', 'x-zip-compressed');
        res.headers.set('Content-Disposition', 'attachment; filename="${offer.fileName.replaceAll('"', '_')}"');
        res.contentLength = offer.bytes.length;
        res.add(offer.bytes);
        final who = req.uri.queryParameters['receiver'] ?? req.connectionInfo?.remoteAddress.address ?? 'someone';
        AppLog.add('direct', '$who fetched ${offer.fileName} (${offer.bytes.length} bytes)');
        onFetched?.call(offer.fileName, who);
      }
    } catch (_) {
      // A recipient that hangs up mid-transfer asks again or reports failure.
    } finally {
      await res.close().catchError((_) {});
    }
  }

  /// The address of this device that [peer] can reach: the one on the same
  /// network as the peer when that can be told, otherwise the first there is.
  static Future<String?> addressFacing(String peer) async {
    final List<NetworkInterface> all;
    try {
      all = await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false);
    } catch (_) {
      return null;
    }
    final addresses = [for (final i in all) ...i.addresses.map((a) => a.address)];
    if (addresses.isEmpty) return null;
    int shared(String a) {
      final x = a.split('.'), y = peer.split('.');
      var n = 0;
      while (n < 4 && n < x.length && n < y.length && x[n] == y[n]) {
        n++;
      }
      return n;
    }

    addresses.sort((a, b) => shared(b).compareTo(shared(a)));
    return addresses.first;
  }
}
