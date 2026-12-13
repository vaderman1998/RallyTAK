import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tandemtak/core/settings.dart';
import 'package:tandemtak/core/tak/cert_info.dart';

void main() {
  test('describes a certificate for the user', () {
    final c = CertInfo(
      subject: '/C=US/ST=XX/O=TAK/CN=takserver',
      issuer: '/C=US/O=TAK/CN=intermediate-ca',
      fingerprint: 'ab01ff',
      validUntil: DateTime(2020),
    );
    expect(c.name, 'takserver');
    expect(c.issuerName, 'intermediate-ca');
    expect(c.selfSigned, isFalse);
    expect(c.expired, isTrue);
    expect(c.fingerprintText, 'AB:01:FF');
    expect(CertInfo.commonName('no common name'), 'no common name');
  });

  test('tells certificate failures from other TLS failures', () {
    expect(isCertificateFailure(const HandshakeException('CERTIFICATE_VERIFY_FAILED: self signed certificate')),
        isTrue);
    expect(isCertificateFailure(const HandshakeException(pinMismatchMessage)), isTrue);
    expect(isCertificateFailure(const HandshakeException('WRONG_VERSION_NUMBER')), isFalse);
    expect(isCertificateFailure(const SocketException('Connection refused')), isFalse);
  });

  test('trusted certificates are kept with the server', () {
    final s = ServerConfig(name: 'A', host: 'tak.example.org')..trustedCerts = ['aa', 'bb'];
    final back = ServerConfig.fromJson(s.toJson());
    expect(back.trustedCerts, ['aa', 'bb']);
    expect(ServerConfig.fromJson({'name': 'old', 'host': 'h'}).trustedCerts, isEmpty);
  });
}
