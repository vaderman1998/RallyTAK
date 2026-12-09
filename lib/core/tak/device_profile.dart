import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import '../settings.dart';
import 'tak_http.dart';

/// What a TAK Server's connection-time device profile asks of RallyTAK.
///
/// The admin attaches a preference file to a device profile on the server.
/// Only the block named [prefName] is read, in ATAK's preference file form:
///
/// ```xml
/// <preferences>
///   <preference version="1" name="com.rallytak.app_preferences">
///     <entry key="lockReporting" class="class java.lang.Boolean">true</entry>
///     <entry key="serverIntervalSec" class="class java.lang.Integer">30</entry>
///   </preference>
/// </preferences>
/// ```
class DeviceProfile {
  DeviceProfile({
    this.lockReporting = false,
    this.blockMarkerSharing = false,
    this.blockShapeSharing = false,
    this.blockChat = false,
    this.broadcastPosition,
    this.intervals = const {},
    this.hasOwnBlock = true,
  });

  static const prefName = 'com.rallytak.app_preferences';
  static const atakPrefName = 'com.atakmap.app_preferences';

  /// The interval settings a profile may set, in seconds.
  static const intervalKeys = [
    'serverIntervalSec',
    'meshSaIntervalSec',
    'meshtasticIntervalSec',
    'staleSec',
    'gpsIntervalSec',
  ];

  final bool lockReporting;
  final bool blockMarkerSharing;
  final bool blockShapeSharing;
  final bool blockChat;
  final bool? broadcastPosition;
  final Map<String, int> intervals;

  /// False when only ATAK's own preferences were found, with no RallyTAK ones.
  final bool hasOwnBlock;

  /// Reads the RallyTAK block out of preference file text, or null when the
  /// file has none.
  static DeviceProfile? fromPrefXml(String xml) {
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(xml);
    } catch (_) {
      return null;
    }
    Map<String, String>? read(String name) {
      final block = doc.findAllElements('preference').where((e) => e.getAttribute('name') == name).firstOrNull;
      if (block == null) return null;
      return {
        for (final e in block.findElements('entry'))
          if (e.getAttribute('key') != null) e.getAttribute('key')!: e.innerText.trim(),
      };
    }

    final own = read(prefName);
    final atak = read(atakPrefName);
    if (own == null && atak == null) return null;
    final entries = <String, String>{...?own};
    // A profile written for ATAK sets how often it reports to the server
    // under one of these names, in seconds; honour it unless ours is given.
    final theirs = atak?['dispatchLocationCotInterval'] ?? atak?['locationReportingInterval'];
    if (theirs != null) entries.putIfAbsent('serverIntervalSec', () => theirs);
    bool on(String key) => const {'true', '1', 'yes', 'on'}.contains(entries[key]?.toLowerCase());
    return DeviceProfile(
      lockReporting: on('lockReporting'),
      blockMarkerSharing: on('blockMarkerSharing'),
      blockShapeSharing: on('blockShapeSharing'),
      blockChat: on('blockChat'),
      broadcastPosition: entries.containsKey('broadcastPosition') ? on('broadcastPosition') : null,
      hasOwnBlock: own != null,
      intervals: {
        for (final k in intervalKeys)
          if (int.tryParse(entries[k] ?? '') case final int v) k: v,
      },
    );
  }

  /// Reads the profile package the server answers with: a zip holding each
  /// profile file in its own folder. Null when no file in it is for RallyTAK.
  static DeviceProfile? fromZip(List<int> bytes) {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      return null;
    }
    DeviceProfile? found;
    for (final f in archive.files) {
      if (!f.isFile || !f.name.toLowerCase().endsWith('.pref')) continue;
      final p = fromPrefXml(utf8.decode(f.content as List<int>, allowMalformed: true));
      if (p == null) continue;
      // A file with our own block beats one that only has ATAK's.
      if (p.hasOwnBlock) return p;
      found ??= p;
    }
    return found;
  }

  /// Asks a server for its connection-time profile. Returns null when the
  /// server has none for this device; throws when it could not be asked.
  static Future<DeviceProfile?> fetch(ServerConfig config, String clientUid) async {
    final res = await TakHttp.send(
      config,
      'GET',
      // -1 asks for the whole profile every time, not only what changed.
      TakHttp.uri(config, '/Marti/api/device/profile/connection', {'syncSecago': '-1', 'clientUid': clientUid}),
    );
    if (res.status == 204 || res.status == 404) return null;
    if (res.status != 200) throw TakApiException('Server answered HTTP ${res.status}', status: res.status);
    return fromZip(Uint8List.fromList(res.bytes));
  }
}
