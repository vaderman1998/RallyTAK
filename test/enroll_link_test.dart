import 'package:flutter_test/flutter_test.dart';
import 'package:tandemtak/core/tak/provisioning.dart';

void main() {
  test('reads an ATAK enrollment code', () {
    final l = EnrollLink.parse('tak://com.atakmap.app/enroll?host=tak.example.org&username=alice&token=s3cret%2Bx')!;
    expect(l.host, 'tak.example.org');
    expect(l.username, 'alice');
    expect(l.token, 's3cret+x');
    expect(l.port, isNull);
  });

  test('takes a port given with the host', () {
    final l = EnrollLink.parse(' TAK://com.atakmap.app/enroll?Host=10.0.0.5:9446&username=bob&token=t ')!;
    expect(l.host, '10.0.0.5');
    expect(l.port, 9446);
  });

  test('rejects other codes', () {
    expect(EnrollLink.parse('https://example.org/enroll?host=a&username=b&token=c'), isNull);
    expect(EnrollLink.parse('tak://com.atakmap.app/import?url=x'), isNull);
    expect(EnrollLink.parse('tak://com.atakmap.app/enroll?host=a&username=b'), isNull);
    expect(EnrollLink.parse('hello'), isNull);
  });
}
