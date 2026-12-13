import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// SHA-256 of a certificate, as lower-case hex.
String certFingerprint(X509Certificate cert) => sha256.convert(cert.der).toString();

/// What to show someone deciding whether to trust a server certificate
/// that this device could not verify.
class CertInfo {
  CertInfo({required this.subject, required this.issuer, required this.fingerprint, required this.validUntil});

  factory CertInfo.of(X509Certificate cert) => CertInfo(
        subject: cert.subject,
        issuer: cert.issuer,
        fingerprint: certFingerprint(cert),
        validUntil: cert.endValidity,
      );

  final String subject;
  final String issuer;
  final String fingerprint;
  final DateTime validUntil;

  bool get selfSigned => subject == issuer;
  bool get expired => validUntil.isBefore(DateTime.now());

  String get name => commonName(subject);
  String get issuerName => commonName(issuer);

  /// The fingerprint in pairs, for reading against the server's own.
  String get fingerprintText {
    final up = fingerprint.toUpperCase();
    return [for (var i = 0; i + 2 <= up.length; i += 2) up.substring(i, i + 2)].join(':');
  }

  /// The name in a certificate subject such as `/C=US/O=TAK/CN=takserver`.
  static String commonName(String dn) {
    final m = RegExp(r'CN=([^/,]+)').firstMatch(dn);
    return m == null ? dn : m.group(1)!.trim();
  }
}

/// The message of the error raised when a server shows a certificate other
/// than the one trusted for it.
const String pinMismatchMessage = 'the server certificate is not the one that was trusted for this server';

/// True when [e] is a TLS failure caused by the server's certificate, which
/// is the case where asking the user about the certificate can help.
bool isCertificateFailure(Object e) {
  if (e is! TlsException) return false;
  final text = '${e.message} ${e.osError?.message ?? ''}';
  return text.contains('CERTIFICATE_VERIFY_FAILED') || text.contains(pinMismatchMessage);
}

/// Completes the TLS handshake on [raw]. A server certificate that fails
/// checking is let through only when it is one of [trusted] (fingerprints
/// the user accepted for this server), or when [allowAny].
Future<SecureSocket> secureChecked(
  Socket raw, {
  required String host,
  SecurityContext? context,
  List<String> trusted = const [],
  bool allowAny = false,
  Duration timeout = const Duration(seconds: 20),
  void Function(X509Certificate cert)? onRejected,
}) async {
  var failed = false;
  final socket = await SecureSocket.secure(
    raw,
    host: host,
    context: context,
    onBadCertificate: (cert) {
      failed = true;
      onRejected?.call(cert);
      return allowAny || trusted.isNotEmpty;
    },
  ).timeout(timeout);
  if (failed && !allowAny) {
    final leaf = socket.peerCertificate;
    if (leaf == null || !trusted.contains(certFingerprint(leaf))) {
      socket.destroy();
      throw const HandshakeException(pinMismatchMessage);
    }
  }
  return socket;
}

/// Fetches the certificate a server presents, without checking it and
/// without sending anything over the connection. Null when the server
/// cannot be reached or does not complete a handshake.
Future<CertInfo?> probeCertificate(String host, int port, {SecurityContext? context}) async {
  SecureSocket? socket;
  try {
    socket = await SecureSocket.connect(host, port,
        context: context, onBadCertificate: (_) => true, timeout: const Duration(seconds: 15));
    final cert = socket.peerCertificate;
    return cert == null ? null : CertInfo.of(cert);
  } catch (_) {
    return null;
  } finally {
    socket?.destroy();
  }
}
