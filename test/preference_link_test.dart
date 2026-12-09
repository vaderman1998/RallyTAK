import 'package:flutter_test/flutter_test.dart';
import 'package:tandemtak/core/tak/preference_link.dart';

void main() {
  test('reads numbered groups until the first gap', () {
    final p = PreferenceLink.parse('tak://com.atakmap.app/preference?key1=locationCallsign&type1=string&value1=ALPHA%201'
        '&key2=blockChat&type2=boolean&value2=true&key4=ignored&value4=x')!;
    expect(p, {'locationCallsign': 'ALPHA 1', 'blockChat': 'true'});
  });

  test('rejects other links', () {
    expect(PreferenceLink.parse('tak://com.atakmap.app/enroll?host=a&username=b&token=c'), isNull);
    expect(PreferenceLink.parse('https://example.org/preference?key1=a&value1=b'), isNull);
    expect(PreferenceLink.parse('tak://com.atakmap.app/preference'), isEmpty);
  });

  test('yes/no values are read leniently', () {
    expect(PreferenceLink.asBool('ON'), isTrue);
    expect(PreferenceLink.asBool('0'), isFalse);
    expect(PreferenceLink.asBool('maybe'), isNull);
    expect(PreferenceLink.asBool(null), isNull);
  });
}
