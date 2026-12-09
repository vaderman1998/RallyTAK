import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tandemtak/core/settings.dart';
import 'package:tandemtak/core/tak/device_profile.dart';

const _own = """<?xml version='1.0' standalone='yes'?>
<preferences>
  <preference version="1" name="com.rallytak.app_preferences">
    <entry key="lockReporting" class="class java.lang.Boolean">true</entry>
    <entry key="blockChat" class="class java.lang.Boolean">yes</entry>
    <entry key="blockMarkerSharing" class="class java.lang.Boolean">false</entry>
    <entry key="meshtasticIntervalSec" class="class java.lang.Integer">300</entry>
  </preference>
  <preference version="1" name="com.atakmap.app_preferences">
    <entry key="locationReportingInterval" class="class java.lang.String">45</entry>
  </preference>
</preferences>""";

List<int> _zip(Map<String, String> files) {
  final a = Archive();
  files.forEach((name, text) {
    final b = utf8.encode(text);
    a.addFile(ArchiveFile(name, b.length, b));
  });
  return ZipEncoder().encode(a);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('reads locks and intervals from a profile file', () {
    final p = DeviceProfile.fromPrefXml(_own)!;
    expect(p.lockReporting, isTrue);
    expect(p.blockChat, isTrue);
    expect(p.blockMarkerSharing, isFalse);
    expect(p.blockShapeSharing, isFalse);
    expect(p.broadcastPosition, isNull);
    expect(p.intervals, {'meshtasticIntervalSec': 300, 'serverIntervalSec': 45});
  });

  test('a file with nothing for us is ignored', () {
    expect(DeviceProfile.fromPrefXml('<preferences><preference name="other"/></preferences>'), isNull);
    expect(DeviceProfile.fromPrefXml('not xml'), isNull);
  });

  test('finds the file inside the profile package', () {
    final p = DeviceProfile.fromZip(_zip({
      'MANIFEST/manifest.xml': '<MissionPackageManifest/>',
      'file0/atak.pref':
          '<preferences><preference name="com.atakmap.app_preferences"><entry key="x">1</entry></preference></preferences>',
      'file1/rallytak.pref': _own,
    }))!;
    expect(p.hasOwnBlock, isTrue);
    expect(p.lockReporting, isTrue);
    expect(DeviceProfile.fromZip(_zip({'file0/notes.txt': 'hello'})), isNull);
  });

  test('a server lock holds for 24 hours and no longer', () async {
    SharedPreferences.setMockInitialValues({});
    final s = await Settings.load();
    ServerPolicy at(Duration ago) => ServerPolicy(
        serverId: 'a', serverName: 'HQ', fetched: DateTime.now().subtract(ago), blockChat: true);

    s.setServerPolicy('a', at(const Duration(hours: 23)));
    expect(s.blockChat, isTrue);
    expect(s.blockMarkerSharing, isFalse);
    expect(s.adminLocked, isFalse);

    s.setServerPolicy('a', at(const Duration(hours: 25)));
    expect(s.blockChat, isFalse);

    s.setServerPolicy('a', at(Duration.zero));
    expect(s.blockChat, isTrue);
    s.setServerPolicy('a', null);
    expect(s.blockChat, isFalse);
  });
}
