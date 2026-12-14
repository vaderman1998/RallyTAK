import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:basic_utils/basic_utils.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:xml/xml.dart';

import '../app_log.dart';
import '../settings.dart';
import 'cert_info.dart';

Future<Directory> _certDir() async {
  final docs = await getApplicationDocumentsDirectory();
  final dir = Directory(p.join(docs.path, 'certs'));
  await dir.create(recursive: true);
  return dir;
}

String _safe(String s) => s.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');

/// Copies a certificate file the user picked into app storage, so the
/// connection keeps working after the original is moved or deleted.
Future<String> importCertFile(String sourcePath) async {
  final dir = await _certDir();
  final dest = p.join(dir.path, '${DateTime.now().millisecondsSinceEpoch}-${_safe(p.basename(sourcePath))}');
  await File(sourcePath).copy(dest);
  return dest;
}

class ProvisioningException implements Exception {
  ProvisioningException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The server answered the sign-in with a certificate this device has no
/// way to check: it is self-signed, or signed by a private authority whose
/// truststore was not supplied. Carries what the user needs to decide
/// whether to go on.
class UntrustedServerException extends ProvisioningException {
  UntrustedServerException(this.cert) : super("The server's certificate could not be verified");
  final CertInfo cert;
}

// ---------------------------------------------------------------------------
// Data packages
// ---------------------------------------------------------------------------

/// Imports the server connections defined in a TAK data package (the .zip a
/// TAK Server admin hands out: a `.pref` file plus truststore and client
/// certificate `.p12` files).
Future<List<ServerConfig>> importDataPackage(String zipPath) async {
  final Archive archive;
  try {
    archive = ZipDecoder().decodeBytes(await File(zipPath).readAsBytes());
  } catch (_) {
    throw ProvisioningException('That file is not a valid zip data package');
  }
  final files = archive.files.where((f) => f.isFile).toList();
  final prefs = files.where((f) => f.name.toLowerCase().endsWith('.pref')).toList();
  if (prefs.isEmpty) throw ProvisioningException('No .pref file in this data package');

  final entries = <String, String>{};
  for (final pref in prefs) {
    try {
      final doc = XmlDocument.parse(utf8.decode(pref.content as List<int>, allowMalformed: true));
      for (final e in doc.findAllElements('entry')) {
        final key = e.getAttribute('key');
        if (key != null) entries.putIfAbsent(key, () => e.innerText.trim());
      }
    } catch (_) {
      // A malformed pref file is skipped; others may still be usable.
    }
  }

  final dir = await _certDir();
  final stamp = DateTime.now().millisecondsSinceEpoch;
  Future<String?> extract(String? location) async {
    if (location == null || location.isEmpty) return null;
    final base = p.basename(location.replaceAll('\\', '/')).toLowerCase();
    final match = files.where((f) => p.basename(f.name).toLowerCase() == base).firstOrNull;
    if (match == null) return null;
    final dest = p.join(dir.path, '$stamp-${_safe(p.basename(match.name))}');
    await File(dest).writeAsBytes(match.content as List<int>);
    return dest;
  }

  final count = int.tryParse(entries['count'] ?? '') ?? 1;
  final out = <ServerConfig>[];
  for (var i = 0; i < (count < 1 ? 1 : count); i++) {
    final connect = entries['connectString$i'];
    if (connect == null) continue;
    final parts = connect.split(':');
    if (parts.length < 2) continue;
    final proto = parts.length > 2 ? parts[2].toLowerCase() : 'ssl';
    if (proto == 'quic') continue; // not supported
    final tls = proto == 'ssl' || proto == 'tls';
    out.add(ServerConfig(
      name: entries['description$i'] ?? parts[0],
      host: parts[0],
      port: int.tryParse(parts[1]) ?? (tls ? 8089 : 8087),
      tls: tls,
      enabled: (entries['enabled$i'] ?? 'true').toLowerCase() != 'false',
      caP12Path: await extract(entries['caLocation$i'] ?? entries['caLocation']),
      caP12Password: entries['caPassword$i'] ?? entries['caPassword'] ?? 'atakatak',
      clientP12Path: await extract(entries['certificateLocation$i'] ?? entries['certificateLocation']),
      clientP12Password: entries['clientPassword$i'] ?? entries['clientPassword'] ?? 'atakatak',
    ));
  }
  if (out.isEmpty) throw ProvisioningException('No server connection found in this data package');
  return out;
}

// ---------------------------------------------------------------------------
// Certificate enrollment
// ---------------------------------------------------------------------------

/// What an ATAK enrollment QR code holds:
/// `tak://com.atakmap.app/enroll?host=<host>&username=<user>&token=<code>`.
/// The token is used as the password for [enrollWithServer].
class EnrollLink {
  EnrollLink(this.host, this.username, this.token, {this.port});
  final String host;
  final String username;
  final String token;

  /// Set only when the code gives the host as `host:port`. As in a TAK
  /// connect string, that is the port positions and chat stream over
  /// (usually 8089), not the one sign-in uses (8446).
  final int? port;

  /// Returns null when [text] is not an enrollment link.
  static EnrollLink? parse(String text) {
    final uri = Uri.tryParse(text.trim());
    if (uri == null || uri.scheme.toLowerCase() != 'tak') return null;
    if (!uri.path.toLowerCase().startsWith('/enroll')) return null;
    final q = {for (final e in uri.queryParameters.entries) e.key.toLowerCase(): e.value.trim()};
    var host = q['host'] ?? '';
    final username = q['username'] ?? '';
    final token = q['token'] ?? '';
    if (host.isEmpty || username.isEmpty || token.isEmpty) return null;
    int? port;
    final colon = host.lastIndexOf(':');
    if (colon > 0 && host.indexOf(':') == colon) {
      port = int.tryParse(host.substring(colon + 1));
      if (port != null) host = host.substring(0, colon);
    }
    return EnrollLink(host, username, token, port: port);
  }
}

class _KeyAndCsr {
  _KeyAndCsr(this.keyPem, this.csrPem);
  final String keyPem;
  final String csrPem;
}

_KeyAndCsr _generate(Map<String, String> subject) {
  final pair = CryptoUtils.generateRSAKeyPair(keySize: 2048);
  final private = pair.privateKey as RSAPrivateKey;
  final public = pair.publicKey as RSAPublicKey;
  return _KeyAndCsr(
    CryptoUtils.encodeRSAPrivateKeyToPem(private),
    X509Utils.generateRsaCsrPem(subject, private, public),
  );
}

String _pemBody(String pem) => pem.split('\n').where((l) => !l.startsWith('-----')).map((l) => l.trim()).join();

String _toPem(String body) {
  final clean = body.replaceAll(RegExp(r'\s+'), '');
  if (body.contains('-----BEGIN')) return body.trim();
  final lines = <String>[];
  for (var i = 0; i < clean.length; i += 64) {
    lines.add(clean.substring(i, i + 64 > clean.length ? clean.length : i + 64));
  }
  return '-----BEGIN CERTIFICATE-----\n${lines.join('\n')}\n-----END CERTIFICATE-----';
}

/// Enrolls with a TAK Server using a username and password: fetches the
/// server's certificate config, generates a key and signing request on the
/// device, has the server sign it, and returns a ready connection that
/// authenticates with the issued client certificate.
///
/// The private key never leaves the device.
Future<ServerConfig> enrollWithServer({
  required String host,
  required String username,
  required String password,
  required String clientUid,
  int enrollPort = 8446,
  int streamPort = 8089,
  String? name,
  String? caP12Path,
  String caP12Password = 'atakatak',
  bool allowUntrusted = false,
  List<String> acceptFingerprints = const [],
}) async {
  try {
    return await _enroll(
      host: host,
      username: username,
      password: password,
      clientUid: clientUid,
      enrollPort: enrollPort,
      streamPort: streamPort,
      name: name,
      caP12Path: caP12Path,
      caP12Password: caP12Password,
      allowUntrusted: allowUntrusted,
      acceptFingerprints: acceptFingerprints,
    );
  } on _NotASignInPort {
    // The port given is not where the server takes sign-ins; most often it
    // is the streaming port, entered or scanned in its place. Sign-in is on
    // 8446 unless the server was set up otherwise.
    if (enrollPort == defaultEnrollPort) {
      throw ProvisioningException('$host answered on port $enrollPort, but not as a TAK sign-in service. '
          'Ask your administrator which port certificate enrollment uses.');
    }
    try {
      return await _enroll(
        host: host,
        username: username,
        password: password,
        clientUid: clientUid,
        enrollPort: defaultEnrollPort,
        streamPort: streamPort == 8089 ? enrollPort : streamPort,
        name: name,
        caP12Path: caP12Path,
        caP12Password: caP12Password,
        allowUntrusted: allowUntrusted,
        acceptFingerprints: acceptFingerprints,
      );
    } on _NotASignInPort {
      throw ProvisioningException('Neither port $enrollPort nor port $defaultEnrollPort on $host takes sign-ins. '
          'Port $enrollPort looks like the streaming port; ask your administrator for the enrollment port.');
    }
  }
}

/// The port TAK servers take certificate enrollment on unless set otherwise.
const int defaultEnrollPort = 8446;

/// The port answered, but not with HTTP: it is not an enrollment port.
class _NotASignInPort implements Exception {}

Future<ServerConfig> _enroll({
  required String host,
  required String username,
  required String password,
  required String clientUid,
  required int enrollPort,
  required int streamPort,
  String? name,
  String? caP12Path,
  required String caP12Password,
  required bool allowUntrusted,
  List<String> acceptFingerprints = const [],
}) async {
  final ctx = SecurityContext(withTrustedRoots: caP12Path == null);
  if (caP12Path != null) ctx.setTrustedCertificates(caP12Path, password: caP12Password);
  // The connection is made here so that a certificate the device cannot
  // check is let through only when it is the one the user accepted, and
  // that is settled before the password goes anywhere.
  final client = HttpClient(context: ctx)
    ..connectionTimeout = const Duration(seconds: 15)
    ..connectionFactory = (uri, _, _) async => ConnectionTask.fromSocket<Socket>(() async {
          final raw = await Socket.connect(uri.host, uri.port, timeout: const Duration(seconds: 15));
          try {
            return await secureChecked(raw,
                host: uri.host,
                context: ctx,
                trusted: acceptFingerprints,
                allowAny: allowUntrusted,
                timeout: const Duration(seconds: 15));
          } catch (_) {
            raw.destroy();
            rethrow;
          }
        }(), () {});
  final auth = 'Basic ${base64Encode(utf8.encode('$username:$password'))}';
  final base = 'https://$host:$enrollPort/Marti/api/tls';

  Future<String> call(String method, String url, {String? body}) async {
    final HttpClientResponse res;
    try {
      final req = await client.openUrl(method, Uri.parse(url));
      req.headers.set(HttpHeaders.authorizationHeader, auth);
      req.headers.set(HttpHeaders.acceptHeader, 'application/xml');
      if (body != null) {
        req.headers.set(HttpHeaders.contentTypeHeader, 'application/octet-stream');
        req.add(utf8.encode(body));
      }
      res = await req.close().timeout(const Duration(seconds: 30));
    } on HandshakeException catch (e) {
      if (isCertificateFailure(e)) {
        final cert = await probeCertificate(host, enrollPort, context: ctx);
        if (cert != null) throw UntrustedServerException(cert);
      } else if (enrollPort != defaultEnrollPort) {
        // A streaming port turns away a caller with no client certificate.
        throw _NotASignInPort();
      }
      throw ProvisioningException("The server's certificate is not trusted. Supply its truststore, "
          'or allow an untrusted certificate if you are sure of the server.');
    } on SocketException catch (e) {
      throw ProvisioningException('Could not reach $host:$enrollPort (${e.osError?.message ?? e.message})');
    } on HttpException {
      // The streaming port speaks TLS but not HTTP: it takes the request
      // and hangs up.
      throw _NotASignInPort();
    } on TimeoutException {
      throw ProvisioningException('$host:$enrollPort did not answer in time');
    }
    final text = await res.transform(utf8.decoder).join();
    AppLog.add('sign-in', '$method $host:$enrollPort${Uri.parse(url).path} -> ${res.statusCode}');
    if (res.statusCode == 401) throw ProvisioningException('Wrong username or password');
    if (res.statusCode == 403) throw ProvisioningException('This account is not allowed to enroll');
    if (res.statusCode != 200) throw ProvisioningException('Server answered HTTP ${res.statusCode}');
    return text;
  }

  try {
    // 1. Which subject fields does the server want in the request?
    final subject = <String, String>{'CN': username};
    final config = await call('GET', '$base/config');
    try {
      for (final e in XmlDocument.parse(config).findAllElements('nameEntry')) {
        final n = e.getAttribute('name'), v = e.getAttribute('value');
        if (n != null && v != null && n.toUpperCase() != 'CN') subject[n] = v;
      }
    } catch (_) {
      // Servers without a config document get a CN-only subject.
    }

    // 2. Key pair and signing request (off the UI thread; it takes a moment).
    final generated = await compute(_generate, subject);

    // 3. Have the server sign it.
    final signed = await call(
      'POST',
      '$base/signClient/v2?clientUid=${Uri.encodeQueryComponent(clientUid)}&version=RallyTAK-0.29.1',
      body: _pemBody(generated.csrPem),
    );

    // 4. The reply names the client certificate `signedCert`; everything else
    //    is a CA certificate. Servers answer in XML or JSON.
    String? cert;
    final cas = <String>[];
    final trimmed = signed.trimLeft();
    if (trimmed.startsWith('{')) {
      (jsonDecode(trimmed) as Map<String, dynamic>).forEach((k, v) {
        if (v is! String || v.isEmpty) return;
        if (k == 'signedCert') {
          cert = v;
        } else {
          cas.add(v);
        }
      });
    } else {
      for (final e in XmlDocument.parse(trimmed).rootElement.childElements) {
        final v = e.innerText.trim();
        if (v.isEmpty) continue;
        if (e.name.local == 'signedCert') {
          cert = v;
        } else {
          cas.add(v);
        }
      }
    }
    if (cert == null) throw ProvisioningException('The server did not return a signed certificate');

    // 5. Store the identity and the CA chain to pin for the stream.
    final dir = await _certDir();
    final stem = '${_safe(host)}-${_safe(username)}-${DateTime.now().millisecondsSinceEpoch}';
    final certPath = p.join(dir.path, '$stem-client.pem');
    final keyPath = p.join(dir.path, '$stem-client.key');
    await File(certPath).writeAsString([_toPem(cert!), ...cas.map(_toPem)].join('\n'));
    await File(keyPath).writeAsString(generated.keyPem);
    String? caPath;
    if (cas.isNotEmpty) {
      caPath = p.join(dir.path, '$stem-ca.pem');
      await File(caPath).writeAsString(cas.map(_toPem).join('\n'));
    }
    return ServerConfig(
      name: name == null || name.isEmpty ? host : name,
      host: host,
      port: streamPort,
      tls: true,
      clientCertPemPath: certPath,
      clientKeyPemPath: keyPath,
      caPemPath: caPath,
      caP12Path: caP12Path,
      caP12Password: caP12Password,
    );
  } on FormatException {
    throw ProvisioningException('The server sent a reply that could not be understood');
  } finally {
    client.close(force: true);
  }
}
