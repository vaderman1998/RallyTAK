import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

/// TAK team colours, in the order ATAK lists them, with their map colours.
const Map<String, Color> teamColors = {
  'White': Color(0xFFFFFFFF),
  'Yellow': Color(0xFFFFFF00),
  'Orange': Color(0xFFFF7700),
  'Magenta': Color(0xFFFF00FF),
  'Red': Color(0xFFFF0000),
  'Maroon': Color(0xFF7F0000),
  'Purple': Color(0xFF7F007F),
  'Dark Blue': Color(0xFF00007F),
  'Blue': Color(0xFF0000FF),
  'Cyan': Color(0xFF00FFFF),
  'Teal': Color(0xFF007F7F),
  'Green': Color(0xFF00FF00),
  'Dark Green': Color(0xFF007F00),
  'Brown': Color(0xFFA0714F),
};

const List<String> teamRoles = [
  'Team Member',
  'Team Lead',
  'HQ',
  'Sniper',
  'Medic',
  'Forward Observer',
  'RTO',
  'K9',
];

Color teamColor(String? name) {
  if (name == null) return const Color(0xFF00FFFF);
  final wanted = name.toLowerCase().replaceAll('_', ' ');
  for (final e in teamColors.entries) {
    if (e.key.toLowerCase() == wanted) return e.value;
  }
  return const Color(0xFFFFFFFF);
}

enum CoordFormat { mgrs, dd, dms }

enum UnitSystem { metric, imperial, nautical }

/// One TAK server connection definition.
class ServerConfig {
  ServerConfig({
    String? id,
    required this.name,
    required this.host,
    this.port = 8089,
    this.apiPort = 8443,
    this.tls = true,
    this.enabled = true,
    this.clientP12Path,
    this.clientP12Password = 'atakatak',
    this.caP12Path,
    this.caP12Password = 'atakatak',
    this.caPemPath,
    this.allowUntrusted = false,
    List<String>? trustedCerts,
    this.username = '',
    this.password = '',
    this.clientCertPemPath,
    this.clientKeyPemPath,
  })  : id = id ?? const Uuid().v4(),
        trustedCerts = trustedCerts ?? [];

  /// Optional stream credentials, for servers that authenticate by
  /// username/password instead of (or as well as) a client certificate.
  String username;
  String password;

  /// PEM client certificate chain and private key, as produced by
  /// certificate enrollment. Used when no client PKCS#12 is set.
  String? clientCertPemPath;
  String? clientKeyPemPath;

  final String id;
  String name;
  String host;
  int port;

  /// Port of the server's HTTPS API, used for channels.
  int apiPort;
  bool tls;
  bool enabled;

  /// PKCS#12 holding the client certificate and key.
  String? clientP12Path;
  String clientP12Password;

  /// PKCS#12 truststore (as shipped in TAK data packages).
  String? caP12Path;
  String caP12Password;

  /// PEM CA chain (as returned by certificate enrollment).
  String? caPemPath;

  /// Accept any server certificate. Off by default.
  bool allowUntrusted;

  /// SHA-256 fingerprints of server certificates the user chose to trust
  /// after being shown that this device could not verify them. Only these
  /// exact certificates are accepted, unlike [allowUntrusted].
  List<String> trustedCerts;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'host': host,
        'port': port,
        'apiPort': apiPort,
        'tls': tls,
        'enabled': enabled,
        'clientP12Path': clientP12Path,
        'clientP12Password': clientP12Password,
        'caP12Path': caP12Path,
        'caP12Password': caP12Password,
        'caPemPath': caPemPath,
        'allowUntrusted': allowUntrusted,
        'trustedCerts': trustedCerts,
        'username': username,
        'password': password,
        'clientCertPemPath': clientCertPemPath,
        'clientKeyPemPath': clientKeyPemPath,
      };

  factory ServerConfig.fromJson(Map<String, dynamic> j) => ServerConfig(
        id: j['id'] as String?,
        name: j['name'] as String? ?? 'TAK Server',
        host: j['host'] as String? ?? '',
        port: j['port'] as int? ?? 8089,
        apiPort: j['apiPort'] as int? ?? 8443,
        tls: j['tls'] as bool? ?? true,
        enabled: j['enabled'] as bool? ?? true,
        clientP12Path: j['clientP12Path'] as String?,
        clientP12Password: j['clientP12Password'] as String? ?? 'atakatak',
        caP12Path: j['caP12Path'] as String?,
        caP12Password: j['caP12Password'] as String? ?? 'atakatak',
        caPemPath: j['caPemPath'] as String?,
        allowUntrusted: j['allowUntrusted'] as bool? ?? false,
        trustedCerts: (j['trustedCerts'] as List?)?.map((e) => '$e').toList(),
        username: j['username'] as String? ?? '',
        password: j['password'] as String? ?? '',
        clientCertPemPath: j['clientCertPemPath'] as String?,
        clientKeyPemPath: j['clientKeyPemPath'] as String?,
      );
}

/// Restrictions a TAK Server placed on this device, and when it last
/// confirmed them. They lapse [lifetime] after that, so a phone that can no
/// longer reach the server is not left locked for good.
class ServerPolicy {
  ServerPolicy({
    required this.serverId,
    required this.serverName,
    required this.fetched,
    this.lockReporting = false,
    this.blockMarkerSharing = false,
    this.blockShapeSharing = false,
    this.blockChat = false,
  });

  static const lifetime = Duration(hours: 24);

  final String serverId;
  final String serverName;
  final DateTime fetched;
  final bool lockReporting;
  final bool blockMarkerSharing;
  final bool blockShapeSharing;
  final bool blockChat;

  DateTime get expires => fetched.add(lifetime);
  bool get live => DateTime.now().isBefore(expires);
  bool get any => lockReporting || blockMarkerSharing || blockShapeSharing || blockChat;

  Map<String, dynamic> toJson() => {
        'serverId': serverId,
        'serverName': serverName,
        'fetched': fetched.millisecondsSinceEpoch,
        'lockReporting': lockReporting,
        'blockMarkerSharing': blockMarkerSharing,
        'blockShapeSharing': blockShapeSharing,
        'blockChat': blockChat,
      };

  factory ServerPolicy.fromJson(Map<String, dynamic> j) => ServerPolicy(
        serverId: j['serverId'] as String? ?? '',
        serverName: j['serverName'] as String? ?? '',
        fetched: DateTime.fromMillisecondsSinceEpoch(j['fetched'] as int? ?? 0),
        lockReporting: j['lockReporting'] as bool? ?? false,
        blockMarkerSharing: j['blockMarkerSharing'] as bool? ?? false,
        blockShapeSharing: j['blockShapeSharing'] as bool? ?? false,
        blockChat: j['blockChat'] as bool? ?? false,
      );
}

/// User preferences, persisted with SharedPreferences.
class Settings extends ChangeNotifier {
  Settings(this._prefs);

  final SharedPreferences _prefs;

  static Future<Settings> load() async {
    final s = Settings(await SharedPreferences.getInstance());
    if (s._prefs.getString('uid') == null) {
      final prefix = Platform.isIOS ? 'IOS' : 'ANDROID';
      await s._prefs.setString('uid', '$prefix-${const Uuid().v4()}');
    }
    return s;
  }

  // ---- identity -----------------------------------------------------------

  /// Stable device UID, minted once on first launch.
  String get uid => _prefs.getString('uid')!;

  String get callsign => _prefs.getString('callsign') ?? 'RALLY-${uid.substring(uid.length - 4).toUpperCase()}';
  set callsign(String v) => _set('callsign', v.trim());

  String get team => _prefs.getString('team') ?? 'Cyan';
  set team(String v) => _set('team', v);

  String get role => _prefs.getString('role') ?? 'Team Member';
  set role(String v) => _set('role', v);

  // ---- reporting intervals (seconds) --------------------------------------

  /// Master switch for sending our own position anywhere.
  bool get broadcastPosition => _prefs.getBool('broadcastPosition') ?? true;
  set broadcastPosition(bool v) => _set('broadcastPosition', v);

  /// How often our position goes to TAK servers.
  int get serverIntervalSec => _prefs.getInt('serverIntervalSec') ?? 15;
  set serverIntervalSec(int v) => _set('serverIntervalSec', v.clamp(1, 3600));

  /// How often our position goes out on local-network mesh SA (UDP multicast).
  int get meshSaIntervalSec => _prefs.getInt('meshSaIntervalSec') ?? 10;
  set meshSaIntervalSec(int v) => _set('meshSaIntervalSec', v.clamp(1, 3600));

  /// How often our position goes out over Meshtastic. LoRa airtime is scarce,
  /// so the floor is deliberately high.
  int get meshtasticIntervalSec => _prefs.getInt('meshtasticIntervalSec') ?? 60;
  set meshtasticIntervalSec(int v) => _set('meshtasticIntervalSec', v.clamp(15, 3600));

  /// How long others should keep showing our last position as current.
  int get staleSec => _prefs.getInt('staleSec') ?? 180;
  set staleSec(int v) => _set('staleSec', v.clamp(30, 86400));

  /// How often the GPS is sampled.
  int get gpsIntervalSec => _prefs.getInt('gpsIntervalSec') ?? 2;
  set gpsIntervalSec(int v) => _set('gpsIntervalSec', v.clamp(1, 300));

  /// Keep positions, chat and the radio going with the screen off or another
  /// app in front.
  bool get runInBackground => _prefs.getBool('runInBackground') ?? true;
  set runInBackground(bool v) => _set('runInBackground', v);

  /// Whether the user has already been asked to exempt the app from battery
  /// saving. Asked once; after that it is theirs to change in Settings.
  bool get batteryPromptShown => _prefs.getBool('batteryPromptShown') ?? false;
  set batteryPromptShown(bool v) => _set('batteryPromptShown', v);

  /// Contacts not heard from for this long are removed from the map.
  int get contactMaxAgeMin => _prefs.getInt('contactMaxAgeMin') ?? 30;
  set contactMaxAgeMin(int v) => _set('contactMaxAgeMin', v.clamp(1, 1440));

  // ---- admin lock ---------------------------------------------------------

  /// `salt:hash` of the passcode that guards the lock; empty when there is
  /// no lock. This keeps a user from changing things by accident or on a
  /// whim. It does not survive the app being reinstalled.
  String get _adminHash => _prefs.getString('adminHash') ?? '';

  bool get adminLocked => _adminHash.isNotEmpty;

  static String _hashPasscode(String salt, String passcode) {
    List<int> d = utf8.encode('$salt:$passcode');
    for (var i = 0; i < 20000; i++) {
      d = sha256.convert(d).bytes;
    }
    return base64Encode(d);
  }

  void setAdminPasscode(String passcode) {
    final salt = const Uuid().v4();
    _set('adminHash', '$salt:${_hashPasscode(salt, passcode)}');
  }

  bool checkAdminPasscode(String passcode) {
    final parts = _adminHash.split(':');
    return parts.length == 2 && _hashPasscode(parts[0], passcode) == parts[1];
  }

  /// Removes the passcode and every restriction with it.
  void clearAdminLock() {
    for (final k in const ['adminHash', 'lockReportingPref', 'blockMarkerSharingPref', 'blockShapeSharingPref', 'blockChatPref']) {
      _prefs.remove(k);
    }
    notifyListeners();
  }

  bool _locked(String key) => adminLocked && (_prefs.getBool(key) ?? false);

  List<ServerPolicy>? _policies;

  List<ServerPolicy> get _allPolicies {
    if (_policies != null) return _policies!;
    try {
      final raw = jsonDecode(_prefs.getString('serverPolicies') ?? '[]') as List<dynamic>;
      return _policies = [for (final j in raw) ServerPolicy.fromJson(j as Map<String, dynamic>)];
    } catch (_) {
      return _policies = [];
    }
  }

  /// Restrictions from TAK Servers that are still in force.
  List<ServerPolicy> get serverPolicies => [
        for (final p in _allPolicies)
          if (p.live && p.any) p
      ];

  /// Records what a server asked for, replacing what it asked before. Null
  /// means the server no longer asks for anything.
  void setServerPolicy(String serverId, ServerPolicy? policy) {
    final next = [
      for (final p in _allPolicies)
        if (p.serverId != serverId && p.live) p,
      ?policy,
    ];
    _policies = next;
    _set('serverPolicies', jsonEncode([for (final p in next) p.toJson()]));
  }

  /// The servers holding a restriction in force, for telling the user.
  List<ServerPolicy> forcedBy(bool Function(ServerPolicy p) which) => serverPolicies.where(which).toList();

  /// Whether the on-device switch for a restriction is on, whatever servers say.
  bool ownLock(String name) => _locked('${name}Pref');

  /// Position sharing and its intervals cannot be changed.
  bool get lockReporting => _locked('lockReportingPref') || serverPolicies.any((p) => p.lockReporting);
  set lockReporting(bool v) => _set('lockReportingPref', v);

  /// Points stay on this device; they cannot be sent to others.
  bool get blockMarkerSharing => _locked('blockMarkerSharingPref') || serverPolicies.any((p) => p.blockMarkerSharing);
  set blockMarkerSharing(bool v) => _set('blockMarkerSharingPref', v);

  /// Routes and shapes stay on this device.
  bool get blockShapeSharing => _locked('blockShapeSharingPref') || serverPolicies.any((p) => p.blockShapeSharing);
  set blockShapeSharing(bool v) => _set('blockShapeSharingPref', v);

  /// Chat can be read but not sent.
  bool get blockChat => _locked('blockChatPref') || serverPolicies.any((p) => p.blockChat);
  set blockChat(bool v) => _set('blockChatPref', v);

  // ---- transports ---------------------------------------------------------

  bool get meshSaEnabled => _prefs.getBool('meshSaEnabled') ?? true;
  set meshSaEnabled(bool v) => _set('meshSaEnabled', v);

  /// `ble`, `tcp`, `usb`, or empty for none.
  String get meshtasticTransport => _prefs.getString('meshtasticTransport') ?? '';
  set meshtasticTransport(String v) => _set('meshtasticTransport', v);

  /// BLE remote id, `host[:port]`, or USB device name for the last radio.
  String get meshtasticAddress => _prefs.getString('meshtasticAddress') ?? '';
  set meshtasticAddress(String v) => _set('meshtasticAddress', v);

  int get meshtasticChannel => _prefs.getInt('meshtasticChannel') ?? 0;
  set meshtasticChannel(int v) => _set('meshtasticChannel', v.clamp(0, 7));

  /// Show plain Meshtastic nodes (not running a TAK client) on the map.
  bool get showMeshtasticNodes => _prefs.getBool('showMeshtasticNodes') ?? false;
  set showMeshtasticNodes(bool v) => _set('showMeshtasticNodes', v);

  /// Send markers placed or deleted here over the radio as well.
  bool get meshtasticMarkers => _prefs.getBool('meshtasticMarkers') ?? true;
  set meshtasticMarkers(bool v) => _set('meshtasticMarkers', v);

  /// Bluetooth address of the Beartooth radio in use, or empty for none.
  String get beartoothAddress => _prefs.getString('beartoothAddress') ?? '';
  set beartoothAddress(String v) => _set('beartoothAddress', v);

  /// What that radio called itself when it was found.
  String get beartoothName => _prefs.getString('beartoothName') ?? '';
  set beartoothName(String v) => _set('beartoothName', v);

  /// How often our position goes out over Beartooth.
  int get beartoothIntervalSec => _prefs.getInt('beartoothIntervalSec') ?? 30;
  set beartoothIntervalSec(int v) => _set('beartoothIntervalSec', v.clamp(10, 3600));

  /// Send points placed here over Beartooth as well.
  bool get beartoothMarkers => _prefs.getBool('beartoothMarkers') ?? true;
  set beartoothMarkers(bool v) => _set('beartoothMarkers', v);

  /// Send room and group chat as whole CoT events, which ATAK can show.
  bool get meshtasticFullChat => _prefs.getBool('meshtasticFullChat') ?? false;
  set meshtasticFullChat(bool v) => _set('meshtasticFullChat', v);

  List<ServerConfig> get servers {
    final raw = _prefs.getString('servers');
    if (raw == null) return [];
    try {
      return (jsonDecode(raw) as List).map((e) => ServerConfig.fromJson(e as Map<String, dynamic>)).toList();
    } catch (_) {
      return [];
    }
  }

  set servers(List<ServerConfig> v) => _set('servers', jsonEncode(v.map((e) => e.toJson()).toList()));

  /// JSON list of chat groups we created or were added to.
  String get chatGroups => _prefs.getString('chatGroups') ?? '[]';
  set chatGroups(String v) => _set('chatGroups', v);

  /// JSON of the missions we are subscribed to on each server.
  String get missionSubscriptions => _prefs.getString('missionSubscriptions') ?? '{}';
  set missionSubscriptions(String v) => _set('missionSubscriptions', v);

  // ---- display ------------------------------------------------------------

  CoordFormat get coordFormat => CoordFormat.values[(_prefs.getInt('coordFormat') ?? 0).clamp(0, 2)];
  set coordFormat(CoordFormat v) => _set('coordFormat', v.index);

  UnitSystem get units => UnitSystem.values[(_prefs.getInt('units') ?? 0).clamp(0, 2)];
  set units(UnitSystem v) => _set('units', v.index);

  bool get keepScreenOn => _prefs.getBool('keepScreenOn') ?? true;
  set keepScreenOn(bool v) => _set('keepScreenOn', v);

  String get mapSourceId => _prefs.getString('mapSourceId') ?? 'osm';
  set mapSourceId(String v) => _set('mapSourceId', v);

  /// Ids of offline/overlay layers drawn above the base map.
  List<String> get overlayIds => _prefs.getStringList('overlayIds') ?? [];
  set overlayIds(List<String> v) => _set('overlayIds', v);

  /// Points dropped for my own map only, never sent to anyone.
  /// Pictures laid over the map, as JSON.
  String get imageOverlays => _prefs.getString('imageOverlays') ?? '[]';
  set imageOverlays(String v) => _set('imageOverlays', v);

  List<String> get unsharedMarkers => _prefs.getStringList('unsharedMarkers') ?? [];
  set unsharedMarkers(List<String> v) => _set('unsharedMarkers', v);

  /// JSON list of user-added map sources.
  String get customMapSources => _prefs.getString('customMapSources') ?? '[]';
  set customMapSources(String v) => _set('customMapSources', v);

  double get lastLat => _prefs.getDouble('lastLat') ?? 0;
  double get lastLon => _prefs.getDouble('lastLon') ?? 0;
  double get lastZoom => _prefs.getDouble('lastZoom') ?? 3;
  (double, double, double)? _camera;
  Timer? _cameraTimer;

  /// Remembers where the map is looking. Called for every frame of a drag,
  /// so the write waits until the map has been still for a moment.
  void saveCamera(double lat, double lon, double zoom) {
    _camera = (lat, lon, zoom);
    _cameraTimer?.cancel();
    _cameraTimer = Timer(const Duration(milliseconds: 700), () {
      final c = _camera;
      if (c == null) return;
      _prefs.setDouble('lastLat', c.$1);
      _prefs.setDouble('lastLon', c.$2);
      _prefs.setDouble('lastZoom', c.$3);
    });
  }

  void _set(String key, Object value) {
    switch (value) {
      case final String v:
        _prefs.setString(key, v);
      case final int v:
        _prefs.setInt(key, v);
      case final bool v:
        _prefs.setBool(key, v);
      case final double v:
        _prefs.setDouble(key, v);
      case final List<String> v:
        _prefs.setStringList(key, v);
    }
    notifyListeners();
  }
}
