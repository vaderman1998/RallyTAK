import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:battery_plus/battery_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_compass/flutter_compass.dart';
import 'package:geolocator/geolocator.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:uuid/uuid.dart';

import 'core/beartooth/beartooth_service.dart';
import 'core/app_log.dart';
import 'core/chat_groups.dart';
import 'core/cot/cot_builders.dart';
import 'core/cot/cot_event.dart';
import 'core/cot/shapes.dart';
import 'core/geo.dart';
import 'core/map/image_overlay.dart';
import 'core/map/kml.dart';
import 'core/map/map_source.dart';
import 'core/map/tile_store.dart';
import 'core/meshtastic/meshtastic_service.dart';
import 'core/package_record.dart';
import 'core/settings.dart';
import 'core/tak/data_package.dart';
import 'core/tak/device_profile.dart';
import 'core/tak/mesh_sa.dart';
import 'core/tak/missions.dart';
import 'core/tak/package_client.dart';
import 'core/tak/package_host.dart';
import 'core/tak/provisioning.dart';
import 'core/tak/server_groups.dart';
import 'core/tak/tak_connection.dart';
import 'core/tak/tak_http.dart';

/// Where the user is navigating to: a tracked item (which may move) or a
/// fixed point.
class NavTarget {
  NavTarget({this.uid, required this.name, required this.lat, required this.lon, this.leg});
  final String? uid;

  /// When following a route ([uid]), the waypoint being headed for.
  final int? leg;
  final String name;
  final double lat;
  final double lon;
}

/// Everything the UI shows: own position, contacts, markers, chat, and the
/// state of each link. Owns the transports and the timers that report our
/// position on them.
class AppState extends ChangeNotifier {
  AppState(this.settings, this.tiles) {
    meshSa = MeshSa(selfUid: settings.uid, onEvent: ingest);
    meshtastic = MeshtasticService(selfUid: settings.uid, selfCallsign: () => settings.callsign, onEvent: ingest)
      ..chatRoomFor = radioRoomKind;
    meshtastic.takRole.addListener(() {
      if (meshtastic.takRole.value) {
        notice.value = 'Your Meshtastic radio is in a TAK role, which stops other TAK apps reading what you send. '
            'See Settings > Meshtastic radio.';
      }
    });
    beartooth = BeartoothService(selfUid: settings.uid, selfCallsign: () => settings.callsign, onEvent: ingest);
    for (final l in <Listenable>[
      meshSa.running,
      meshSa.lastError,
      meshtastic.state,
      meshtastic.lastError,
      meshtastic.nodesRevision,
      beartooth.state,
      beartooth.lastError,
      beartooth.revision,
    ]) {
      l.addListener(notifyListeners);
    }
    settings.addListener(_onSettingsChanged);
  }

  static const _platform = MethodChannel('tandemtak/platform');

  final Settings settings;
  final TileStore tiles;
  late final MeshSa meshSa;
  late final MeshtasticService meshtastic;
  late final BeartoothService beartooth;
  final Map<String, TakConnection> connections = {};

  // ---- own position -------------------------------------------------------

  Position? fix;
  double? compassHeading;
  int? battery;
  String? locationError;
  StreamSubscription<Position>? _gpsSub;
  StreamSubscription<CompassEvent>? _compassSub;
  int _gpsIntervalInUse = 0;
  bool _backgroundInUse = false;

  bool get hasFix => fix != null;

  /// Direction the device is facing: compass when available, else GPS course.
  double? get heading => compassHeading ?? (fix != null && fix!.speed > 0.5 ? fix!.heading : null);

  // ---- shared picture -----------------------------------------------------

  /// People and devices reporting their own position, by UID.
  final Map<String, CotEvent> contacts = {};

  /// Points placed on the map by us or others, by UID.
  final Map<String, CotEvent> markers = {};
  final Set<String> _ownMarkers = {};

  final Map<String, List<ChatMessage>> chats = {};
  final Map<String, String> chatNames = {allChatRooms: allChatRooms};
  final Map<String, int> unread = {};
  final Set<String> _seenMessages = {};
  String? openConversation;

  /// Chat groups we created or were added to, by id.
  final Map<String, ChatGroup> groups = {};

  /// Channels offered by each TLS server, by server id, once fetched.
  final Map<String, List<ServerGroup>> serverGroups = {};

  /// Why the last channel fetch or change for a server failed, by server id.
  final Map<String, String> serverGroupErrors = {};
  final Set<String> _groupFetches = {};

  NavTarget? _nav;

  List<MapSource> customSources = [];
  List<MapSource> get allSources => [...builtInMapSources, ...customSources];
  MapSource get baseSource =>
      allSources.firstWhere((s) => s.id == settings.mapSourceId, orElse: () => builtInMapSources.first);
  List<MapSource> get overlays => settings.overlayIds
      .map((id) => allSources.where((s) => s.id == id).firstOrNull)
      .whereType<MapSource>()
      .toList();

  Timer? _ticker;
  DateTime _lastServerSa = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastMeshSa = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastMeshtasticSa = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastBeartoothSa = DateTime.fromMillisecondsSinceEpoch(0);
  String _identityKey = '';

  // ---- lifecycle ----------------------------------------------------------

  Future<void> start() async {
    customSources = MapSource.listFromJson(settings.customMapSources);
    try {
      await _rebasePaths();
    } catch (_) {
      // Paths stay as they were; a missing file shows up where it is used.
    }
    await _loadMarkers();
    await _loadImageOverlays();
    await _loadPackages();
    for (final g in ChatGroup.listFromJson(settings.chatGroups)) {
      groups[g.id] = g;
    }
    await _loadChats();
    missionSubs.addAll(MissionSubscription.storeFromJson(settings.missionSubscriptions));
    _identityKey = _identity();
    _applyKeepScreenOn();
    syncServers();
    if (settings.meshSaEnabled) unawaited(meshSa.start());
    meshtastic
      ..showPlainNodes = settings.showMeshtasticNodes
      ..channel = settings.meshtasticChannel;
    if (settings.meshtasticTransport.isNotEmpty && settings.meshtasticAddress.isNotEmpty) {
      unawaited(meshtastic.connect(settings.meshtasticTransport, settings.meshtasticAddress));
    }
    if (settings.beartoothAddress.isNotEmpty) unawaited(beartooth.connect(settings.beartoothAddress));
    unawaited(_startLocation());
    unawaited(_startSensors());
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  String _identity() => '${settings.callsign}|${settings.team}|${settings.role}';

  void _onSettingsChanged() {
    meshtastic
      ..showPlainNodes = settings.showMeshtasticNodes
      ..channel = settings.meshtasticChannel;
    if (settings.meshSaEnabled != meshSa.running.value) {
      settings.meshSaEnabled ? unawaited(meshSa.start()) : unawaited(meshSa.stop());
    }
    if ((_gpsIntervalInUse != settings.gpsIntervalSec || _backgroundInUse != settings.runInBackground) &&
        _gpsSub != null) {
      unawaited(_startLocation());
    }
    _applyKeepScreenOn();
    // A new callsign, team or role should reach everyone straight away.
    final id = _identity();
    if (id != _identityKey) {
      _identityKey = id;
      _lastServerSa = _lastMeshSa = DateTime.fromMillisecondsSinceEpoch(0);
    }
    notifyListeners();
  }

  void _applyKeepScreenOn() {
    if (Platform.isAndroid || Platform.isIOS) {
      _platform.invokeMethod('keepScreenOn', settings.keepScreenOn).catchError((_) => null);
    }
  }

  /// Whether this platform lets an app close itself. An iPhone does not.
  bool get canExit => Platform.isAndroid;

  /// Stops everything and closes the app, so nothing carries on in the
  /// background.
  Future<void> exitApp() async {
    _ticker?.cancel();
    // Ending the position stream is what removes the background notification.
    await _gpsSub?.cancel().catchError((_) {});
    _gpsSub = null;
    await _compassSub?.cancel().catchError((_) {});
    for (final c in connections.values) {
      c.stop();
    }
    try {
      await Future.wait<void>([
        Future<void>.sync(meshSa.stop),
        Future<void>.sync(packageHost.stop),
        Future<void>.sync(meshtastic.disconnect),
        Future<void>.sync(beartooth.disconnect),
      ]).timeout(const Duration(seconds: 3));
    } catch (_) {}
    try {
      await _platform.invokeMethod('exitApp');
    } catch (_) {
      await SystemNavigator.pop();
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _gpsSub?.cancel();
    _compassSub?.cancel();
    for (final c in connections.values) {
      c.stop();
    }
    meshSa.stop();
    meshtastic.disconnect();
    beartooth.disconnect();
    super.dispose();
  }

  // ---- location and sensors -----------------------------------------------

  Future<void> _startLocation() async {
    await _gpsSub?.cancel();
    _gpsSub = null;
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        locationError = 'Location is turned off on this device';
        notifyListeners();
        return;
      }
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
        locationError = 'Location permission was not granted';
        notifyListeners();
        return;
      }
      locationError = null;
      _gpsIntervalInUse = settings.gpsIntervalSec;
      final interval = Duration(seconds: _gpsIntervalInUse);
      final background = _backgroundInUse = settings.runInBackground;
      if (background && Platform.isIOS && perm == LocationPermission.whileInUse) {
        // Staying connected with the screen off needs "Always" on an iPhone.
        // iOS only offers the change once "While Using" has been granted.
        _platform.invokeMethod('requestAlwaysLocation').catchError((_) => null);
      }
      if (background && Platform.isAndroid) {
        // The notification that keeps the app alive is hidden without this,
        // though the app still runs.
        try {
          await Permission.notification.request();
          // Once, on first run: otherwise the phone may cut the connection
          // after it has sat still a while.
          if (!settings.batteryPromptShown) {
            if (!await Permission.ignoreBatteryOptimizations.isGranted) {
              await Permission.ignoreBatteryOptimizations.request();
            }
            settings.batteryPromptShown = true;
          }
        } catch (_) {}
      }
      // Following our position in the background is what keeps the whole app
      // running there: server connections, the radio and chat all ride on it.
      final LocationSettings ls = Platform.isAndroid
          ? AndroidSettings(
              accuracy: LocationAccuracy.best,
              intervalDuration: interval,
              foregroundNotificationConfig: background
                  ? const ForegroundNotificationConfig(
                      notificationTitle: 'RallyTAK is running',
                      notificationText: 'Staying connected. Tap to return to the app.',
                      notificationChannelName: 'Running in the background',
                      notificationIcon: AndroidResource(name: 'ic_stat_tandem', defType: 'drawable'),
                      enableWakeLock: true,
                      enableWifiLock: true,
                      setOngoing: true,
                    )
                  : null,
            )
          : Platform.isIOS
              ? AppleSettings(
                  accuracy: LocationAccuracy.best,
                  activityType: ActivityType.otherNavigation,
                  allowBackgroundLocationUpdates: background,
                  showBackgroundLocationIndicator: background,
                  pauseLocationUpdatesAutomatically: false,
                )
              : const LocationSettings(accuracy: LocationAccuracy.best);
      var shown = false;
      void showRunning() {
        if (!background || !Platform.isAndroid || _gpsSub == null) return;
        // Our own notification, which opens the app when tapped, in place of
        // the location plugin's, which Android hides behind a stand-in.
        _platform.invokeMethod('showRunningNotification', {
          'title': 'RallyTAK is running',
          'text': 'Staying connected. Tap to return to the app.',
        }).catchError((_) => null);
      }

      _gpsSub = Geolocator.getPositionStream(locationSettings: ls).listen((pos) {
        if (!shown) {
          shown = true;
          showRunning();
        }
        final first = fix == null;
        fix = pos;
        _advanceRoute();
        locationError = null;
        if (first) _lastServerSa = _lastMeshSa = DateTime.fromMillisecondsSinceEpoch(0);
        notifyListeners();
      }, onError: (Object e) {
        locationError = 'Location unavailable';
        notifyListeners();
      });
      // The plugin's service takes a moment to start; replace its
      // notification once it has, without waiting for a first position.
      final started = _gpsSub;
      Future<void>.delayed(const Duration(seconds: 2), () {
        if (identical(started, _gpsSub)) showRunning();
      });
    } catch (e) {
      locationError = 'Location unavailable: $e';
      notifyListeners();
    }
  }

  /// Re-requests location after the user fixes permissions or settings.
  Future<void> retryLocation() => _startLocation();

  Future<void> _startSensors() async {
    try {
      _compassSub = FlutterCompass.events?.listen((e) {
        final h = e.heading;
        if (h == null) return;
        final norm = (h + 360) % 360;
        // Skip sub-degree jitter so the map is not rebuilt constantly.
        if (compassHeading == null || (norm - compassHeading!).abs() >= 1.5) {
          compassHeading = norm;
          notifyListeners();
        }
      }, onError: (_) {});
    } catch (_) {}
    final b = Battery();
    Future<void> read() async {
      try {
        battery = await b.batteryLevel;
      } catch (_) {}
    }

    await read();
    Timer.periodic(const Duration(minutes: 1), (_) => read());
  }

  // ---- servers ------------------------------------------------------------

  /// Brings running connections in line with the configured server list.
  void syncServers() {
    final wanted = {for (final s in settings.servers.where((s) => s.enabled)) s.id: s};
    for (final id in connections.keys.toList()) {
      if (!wanted.containsKey(id)) {
        final c = connections.remove(id)!;
        c.state.removeListener(notifyListeners);
        c.lastError.removeListener(notifyListeners);
        c.refusedCert.removeListener(notifyListeners);
        c.stop();
        serverGroups.remove(id);
        serverGroupErrors.remove(id);
        serverMissions.remove(id);
        missionErrors.remove(id);
      }
    }
    for (final s in wanted.values) {
      if (connections.containsKey(s.id)) continue;
      final c = TakConnection(s, selfUid: settings.uid, onEvent: ingest);
      c.onConnected = () {
        final sa = _selfSa(settings.staleSec);
        if (sa != null) c.send(sa);
        if (s.tls) {
          unawaited(refreshServerGroups(s.id));
          unawaited(_syncSubscribedMissions(s.id));
          unawaited(refreshServerPolicy(s.id));
        }
      };
      c.state.addListener(notifyListeners);
      c.lastError.addListener(notifyListeners);
      c.refusedCert.addListener(notifyListeners);
      c.refusedCert.addListener(() {
        // Said once for each certificate, not at every redial.
        final cert = c.refusedCert.value;
        if (cert != null && _refusedTold.add('${s.id}|${cert.fingerprint}')) {
          notice.value = '${s.name} could not be verified. Open Settings, TAK servers to review its certificate.';
        }
      });
      connections[s.id] = c..start();
    }
    notifyListeners();
  }

  void saveServer(ServerConfig server) {
    final list = settings.servers;
    final i = list.indexWhere((s) => s.id == server.id);
    if (i >= 0) {
      list[i] = server;
    } else {
      list.add(server);
    }
    settings.servers = list;
    // Restart so edits (host, certificates) take effect.
    final old = connections.remove(server.id);
    if (old != null) {
      old.state.removeListener(notifyListeners);
      old.lastError.removeListener(notifyListeners);
      old.refusedCert.removeListener(notifyListeners);
      old.stop();
    }
    syncServers();
  }

  final Set<String> _refusedTold = {};

  /// Trusts one server certificate that this device could not verify, and
  /// reconnects.
  void trustServerCert(String serverId, String fingerprint) {
    final server = settings.servers.where((s) => s.id == serverId).firstOrNull;
    if (server == null) return;
    if (!server.trustedCerts.contains(fingerprint)) server.trustedCerts = [...server.trustedCerts, fingerprint];
    saveServer(server);
  }

  /// An iPhone can move the app's folder when the app is updated, which
  /// leaves the stored paths of certificates and map files pointing at
  /// nothing. Points them back at the same files in the folder as it is now.
  Future<void> _rebasePaths() async {
    final docs = (await getApplicationDocumentsDirectory()).path;
    String? moved(String? path) {
      if (path == null || path.isEmpty || File(path).existsSync()) return null;
      final norm = path.replaceAll('\\', '/');
      for (final folder in const ['/certs/', '/maps/']) {
        final i = norm.lastIndexOf(folder);
        if (i < 0) continue;
        final candidate = p.join(docs, norm.substring(i + 1));
        if (File(candidate).existsSync()) return candidate;
      }
      return null;
    }

    final servers = settings.servers;
    var changed = false;
    for (final s in servers) {
      String? v;
      if ((v = moved(s.clientP12Path)) != null) (s.clientP12Path = v, changed = true);
      if ((v = moved(s.caP12Path)) != null) (s.caP12Path = v, changed = true);
      if ((v = moved(s.caPemPath)) != null) (s.caPemPath = v, changed = true);
      if ((v = moved(s.clientCertPemPath)) != null) (s.clientCertPemPath = v, changed = true);
      if ((v = moved(s.clientKeyPemPath)) != null) (s.clientKeyPemPath = v, changed = true);
    }
    if (changed) settings.servers = servers;

    var sourcesChanged = false;
    customSources = [
      for (final s in customSources)
        () {
          final v = moved(s.filePath);
          if (v == null) return s;
          sourcesChanged = true;
          return s.withFilePath(v);
        }(),
    ];
    if (sourcesChanged) settings.customMapSources = MapSource.listToJson(customSources);
  }

  void deleteServer(String id) {
    settings.servers = settings.servers.where((s) => s.id != id).toList();
    for (final name in missionSubs.remove(id)?.keys.toList() ?? const <String>[]) {
      _dropMissionItems(id, name);
    }
    _saveMissionSubs();
    syncServers();
  }

  int get connectedServers => connections.values.where((c) => c.isConnected).length;

  // ---- data sync (missions) ----------------------------------------------

  /// Missions each TLS server offers this account, by server id.
  final Map<String, List<Mission>> serverMissions = {};

  /// Why the last mission call for a server failed, by server id.
  final Map<String, String> missionErrors = {};

  /// Our subscriptions: server id, then mission name.
  final Map<String, Map<String, MissionSubscription>> missionSubs = {};

  /// Full contents of subscribed missions, by [missionKey].
  final Map<String, Mission> missionDetails = {};
  final Map<String, List<MissionChange>> missionChanges = {};

  /// UIDs of the map items each mission put on the map, by [missionKey].
  final Map<String, Set<String>> _missionItems = {};
  final Set<String> _missionBusy = {};
  final Map<String, Timer> _missionSyncTimers = {};

  /// Called by the home screen so other pages can jump to a place on the map.
  void Function(double lat, double lon)? onShowOnMap;

  /// Opens a route or shape for editing on the map.
  void Function(String uid)? onEditShape;

  static String missionKey(String serverId, String mission) => '$serverId|$mission';

  bool isMissionItem(String uid) => _missionItems.values.any((s) => s.contains(uid));

  /// Missions on connected servers that contain the item, as (server id, name).
  List<(String, String)> missionsContaining(String uid) => [
        for (final e in _missionItems.entries)
          if (e.value.contains(uid)) (e.key.substring(0, e.key.indexOf('|')), e.key.substring(e.key.indexOf('|') + 1))
      ];

  bool isMissionBusy(String serverId, [String? mission]) =>
      _missionBusy.contains(mission == null ? serverId : missionKey(serverId, mission));

  MissionSubscription? missionSub(String serverId, String mission) => missionSubs[serverId]?[mission];

  /// Subscribed missions we may add to, as (server id, subscription).
  List<(String, MissionSubscription)> get writableMissions => [
        for (final s in missionSubs.entries)
          if (connections[s.key]?.isConnected ?? false)
            for (final sub in s.value.values)
              if (sub.canWrite) (s.key, sub)
      ];

  void _saveMissionSubs() => settings.missionSubscriptions = MissionSubscription.storeToJson(missionSubs);

  /// Runs a mission call, recording failure in [missionErrors]. Returns a
  /// reason on failure.
  Future<String?> _missionCall(String serverId, String? mission, Future<void> Function(ServerConfig c) run) async {
    final config = connections[serverId]?.config;
    if (config == null) return 'server not connected';
    final busy = mission == null ? serverId : missionKey(serverId, mission);
    _missionBusy.add(busy);
    notifyListeners();
    try {
      await run(config);
      if (mission == null) missionErrors.remove(serverId);
      return null;
    } catch (e) {
      final reason = TakHttp.describe(e);
      if (mission == null) missionErrors[serverId] = reason;
      return reason;
    } finally {
      _missionBusy.remove(busy);
      notifyListeners();
    }
  }

  /// Fetches the list of missions on a server.
  Future<String?> refreshMissions(String serverId) =>
      _missionCall(serverId, null, (c) async => serverMissions[serverId] = await MissionClient.list(c));

  /// Brings a subscribed mission's contents, and its items on the map, up to
  /// date with the server.
  Future<String?> syncMission(String serverId, String mission) {
    final sub = missionSub(serverId, mission);
    if (sub == null) return Future.value('not subscribed');
    final key = missionKey(serverId, mission);
    return _missionCall(serverId, mission, (c) async {
      final detail = await MissionClient.get(c, mission, token: sub.token);
      final events = await MissionClient.cot(c, mission, token: sub.token, sourceName: c.name);
      missionDetails[key] = detail;
      final now = <String>{};
      for (final e in events) {
        if (e.uid == settings.uid || e.isChat || e.type.startsWith('t-')) continue;
        now.add(e.uid);
        // Our own copy of something we placed is the one to keep.
        if (!_ownMarkers.contains(e.uid)) markers[e.uid] = _placed(e);
      }
      final before = _missionItems[key] ?? const <String>{};
      _missionItems[key] = now;
      for (final uid in before.difference(now)) {
        if (!isMissionItem(uid) && !_ownMarkers.contains(uid)) markers.remove(uid);
      }
      try {
        missionChanges[key] = await MissionClient.changes(c, mission, token: sub.token);
      } catch (_) {
        // History is a nicety; the contents above are what matters.
      }
    });
  }

  Future<void> _syncSubscribedMissions(String serverId) async {
    for (final name in missionSubs[serverId]?.keys.toList() ?? const <String>[]) {
      final problem = await syncMission(serverId, name);
      // The server no longer has it, or no longer lets us in.
      if (problem != null && problem.contains('could not find')) _forgetMission(serverId, name);
    }
  }

  /// Syncs shortly after a change notice, so a burst of changes is one sync.
  void _scheduleMissionSync(String serverId, String mission, [Duration after = const Duration(seconds: 1)]) {
    final key = missionKey(serverId, mission);
    _missionSyncTimers[key]?.cancel();
    _missionSyncTimers[key] = Timer(after, () {
      _missionSyncTimers.remove(key);
      unawaited(syncMission(serverId, mission));
    });
  }

  void _dropMissionItems(String serverId, String mission) {
    final key = missionKey(serverId, mission);
    final uids = _missionItems.remove(key) ?? const <String>{};
    for (final uid in uids) {
      if (!isMissionItem(uid) && !_ownMarkers.contains(uid)) markers.remove(uid);
    }
    missionDetails.remove(key);
    missionChanges.remove(key);
  }

  void _forgetMission(String serverId, String mission) {
    missionSubs[serverId]?.remove(mission);
    _dropMissionItems(serverId, mission);
    _saveMissionSubs();
    notifyListeners();
  }

  Future<String?> subscribeMission(String serverId, String mission, {String? password}) async {
    final problem = await _missionCall(serverId, mission, (c) async {
      final sub = await MissionClient.subscribe(c, mission, settings.uid, password: password);
      missionSubs.putIfAbsent(serverId, () => {})[mission] = sub;
      _saveMissionSubs();
    });
    return problem ?? await syncMission(serverId, mission);
  }

  Future<String?> unsubscribeMission(String serverId, String mission) async {
    final sub = missionSub(serverId, mission);
    final problem = await _missionCall(
        serverId, mission, (c) => MissionClient.unsubscribe(c, mission, settings.uid, token: sub?.token));
    // A mission the server has already lost is gone either way.
    if (problem == null || problem.contains('could not find')) {
      _forgetMission(serverId, mission);
      return null;
    }
    return problem;
  }

  Future<String?> createMission(String serverId, String name, {String description = '', String? password}) async {
    final problem = await _missionCall(serverId, null, (c) async {
      var sub = await MissionClient.create(c, name, settings.uid, description: description, password: password);
      try {
        // Subscribing is what makes the server send us changes, and gives a
        // lasting token.
        final joined = await MissionClient.subscribe(c, name, settings.uid, password: password);
        sub = MissionSubscription(
            name: name, token: joined.token ?? sub.token, role: 'MISSION_OWNER', permissions: joined.permissions);
      } catch (_) {
        // The creator's token still works.
      }
      missionSubs.putIfAbsent(serverId, () => {})[name] = sub;
      _saveMissionSubs();
      serverMissions[serverId] = await MissionClient.list(c);
    });
    return problem ?? await syncMission(serverId, name);
  }

  Future<String?> deleteMission(String serverId, String mission) async {
    final sub = missionSub(serverId, mission);
    final problem = await _missionCall(serverId, mission, (c) async {
      await MissionClient.delete(c, mission, settings.uid, token: sub?.token);
      serverMissions[serverId]?.removeWhere((m) => m.name == mission);
    });
    if (problem == null) _forgetMission(serverId, mission);
    return problem;
  }

  /// Publishes a marker into a mission. The item travels on the streaming
  /// connection, addressed to the mission, which is what makes the server
  /// keep it and pass it to the other subscribers.
  Future<String?> addMarkerToMission(String serverId, String mission, String uid) async {
    final e = markers[uid];
    final conn = connections[serverId];
    final sub = missionSub(serverId, mission);
    if (e == null) return 'that item is no longer on the map';
    if (!canShareItem(e)) return sharingBlockedText;
    if (conn == null || !conn.isConnected) return 'server not connected';
    if (sub == null || !sub.canWrite) return 'you cannot add to this mission';
    final addressed = CotEvent(
      uid: e.uid,
      type: e.type,
      how: e.how,
      lat: e.lat,
      lon: e.lon,
      hae: e.hae,
      ce: e.ce,
      le: e.le,
      time: DateTime.now().toUtc(),
      start: e.start,
      stale: e.stale,
      detailXml: '${e.detailXml.replaceAll(RegExp(r'<marti>.*?</marti>|<marti\s*/>', dotAll: true), '')}'
          '<marti><dest mission="${CotEvent.escape(mission)}"/></marti>',
    );
    if (!conn.send(addressed)) return 'server not connected';
    _missionItems.putIfAbsent(missionKey(serverId, mission), () => {}).add(uid);
    notifyListeners();
    _scheduleMissionSync(serverId, mission, const Duration(seconds: 2));
    return null;
  }

  Future<String?> removeFromMission(String serverId, String mission, {String? uid, String? hash}) async {
    final sub = missionSub(serverId, mission);
    final problem = await _missionCall(serverId, mission,
        (c) => MissionClient.removeContent(c, mission, settings.uid, uid: uid, hash: hash, token: sub?.token));
    return problem ?? await syncMission(serverId, mission);
  }

  /// Uploads a file to the server and attaches it to a mission.
  Future<String?> addFileToMission(String serverId, String mission, String fileName, Uint8List bytes) async {
    final sub = missionSub(serverId, mission);
    final problem = await _missionCall(serverId, mission, (c) async {
      final hash = await MissionClient.upload(c, fileName, bytes, settings.uid);
      await MissionClient.addContents(c, mission, settings.uid, hashes: [hash], token: sub?.token);
    });
    return problem ?? await syncMission(serverId, mission);
  }

  /// Adds a log entry to a mission, or changes [existing].
  Future<String?> saveMissionLog(String serverId, String mission, String content, {MissionLogEntry? existing}) async {
    final sub = missionSub(serverId, mission);
    final problem = await _missionCall(
        serverId,
        mission,
        (c) => MissionClient.saveLog(
              c,
              mission,
              // An edit keeps the entry's author, time and attachments.
              existing?.creatorUid ?? settings.uid,
              id: existing?.id,
              content: content,
              dtg: existing?.dtg ?? DateTime.now().toUtc(),
              entryUid: existing?.entryUid ?? const Uuid().v4(),
              keywords: existing?.keywords ?? const [],
              contentHashes: existing?.contentHashes ?? const [],
              token: sub?.token,
            ));
    return problem ?? await syncMission(serverId, mission);
  }

  Future<String?> deleteMissionLog(String serverId, String mission, MissionLogEntry entry) async {
    final sub = missionSub(serverId, mission);
    final problem =
        await _missionCall(serverId, mission, (c) => MissionClient.deleteLog(c, entry.id, token: sub?.token));
    return problem ?? await syncMission(serverId, mission);
  }

  /// Downloads a mission file. Throws a [TakApiException] on failure.
  Future<Uint8List> downloadMissionFile(String serverId, MissionFile file) {
    final config = connections[serverId]?.config;
    if (config == null) throw TakApiException('server not connected');
    return MissionClient.download(config, file.hash);
  }

  void _onMissionNotice(CotEvent e) {
    final notice = MissionNotice.fromEvent(e);
    if (notice == null) return;
    for (final c in connections.values.where((c) => c.config.name == e.sourceName)) {
      final id = c.config.id;
      final subscribed = missionSub(id, notice.mission) != null;
      if (notice.isDelete) {
        serverMissions[id]?.removeWhere((m) => m.name == notice.mission);
        if (subscribed) _forgetMission(id, notice.mission);
        notifyListeners();
      } else if (notice.isCreate || notice.isInvite) {
        unawaited(refreshMissions(id));
      } else if (subscribed) {
        _scheduleMissionSync(id, notice.mission);
      }
    }
  }

  // ---- server policy ------------------------------------------------------

  final Map<String, DateTime> _policyAsked = {};

  /// Asks a server for its device profile and applies what it says about
  /// RallyTAK: intervals to use, and what to lock. A lock lasts 24 hours from
  /// the server's last answer, so this is asked again on every connect and
  /// hourly while connected. When the server cannot be asked, what it said
  /// last stands until it lapses.
  Future<void> refreshServerPolicy(String serverId) async {
    final config = connections[serverId]?.config;
    if (config == null || !config.tls) return;
    _policyAsked[serverId] = DateTime.now();
    final DeviceProfile? profile;
    try {
      profile = await DeviceProfile.fetch(config, settings.uid);
    } catch (_) {
      return;
    }
    if (profile == null) {
      if (settings.serverPolicies.any((p) => p.serverId == serverId)) {
        settings.setServerPolicy(serverId, null);
        notice.value = '${config.name} lifted its restrictions on this device';
      }
      return;
    }
    final had = settings.serverPolicies.any((p) => p.serverId == serverId);
    // Values first: once reporting is locked they are the ones that stay.
    final share = profile.broadcastPosition;
    if (share != null && share != settings.broadcastPosition) settings.broadcastPosition = share;
    profile.intervals.forEach((key, v) {
      switch (key) {
        case 'serverIntervalSec' when settings.serverIntervalSec != v:
          settings.serverIntervalSec = v;
        case 'meshSaIntervalSec' when settings.meshSaIntervalSec != v:
          settings.meshSaIntervalSec = v;
        case 'meshtasticIntervalSec' when settings.meshtasticIntervalSec != v:
          settings.meshtasticIntervalSec = v;
        case 'staleSec' when settings.staleSec != v:
          settings.staleSec = v;
        case 'gpsIntervalSec' when settings.gpsIntervalSec != v:
          settings.gpsIntervalSec = v;
      }
    });
    final policy = ServerPolicy(
      serverId: serverId,
      serverName: config.name,
      fetched: DateTime.now(),
      lockReporting: profile.lockReporting,
      blockMarkerSharing: profile.blockMarkerSharing,
      blockShapeSharing: profile.blockShapeSharing,
      blockChat: profile.blockChat,
    );
    settings.setServerPolicy(serverId, policy);
    if (policy.any && !had) notice.value = '${config.name} has set restrictions on this device';
  }

  // ---- server channels ----------------------------------------------------

  /// Fetches the channels this device's account has on a server.
  /// [sendLatestSa] also asks the server to resend everyone's position.
  Future<void> refreshServerGroups(String serverId, {bool sendLatestSa = false}) async {
    final config = connections[serverId]?.config;
    if (config == null || !config.tls || !_groupFetches.add(serverId)) return;
    notifyListeners();
    try {
      serverGroups[serverId] = await ServerGroupsClient.fetch(config, sendLatestSa: sendLatestSa);
      serverGroupErrors.remove(serverId);
    } catch (e) {
      serverGroupErrors[serverId] = ServerGroupsClient.describe(e);
    } finally {
      _groupFetches.remove(serverId);
      notifyListeners();
    }
  }

  bool isFetchingServerGroups(String serverId) => _groupFetches.contains(serverId);

  /// Switches one channel on or off. Returns a reason when the server did
  /// not accept the change.
  Future<String?> setServerGroupActive(String serverId, ServerGroup group, bool active) async {
    final config = connections[serverId]?.config;
    final list = serverGroups[serverId];
    if (config == null || list == null) return 'server not connected';
    final was = group.active;
    group.active = active;
    notifyListeners();
    try {
      await ServerGroupsClient.setActive(config, settings.uid, list);
    } catch (e) {
      group.active = was;
      notifyListeners();
      return ServerGroupsClient.describe(e);
    }
    // What we could see through the old set of channels may no longer be
    // ours to see; the server sends everything current for the new set.
    _forgetFromServer(config.name);
    unawaited(_syncSubscribedMissions(serverId));
    return null;
  }

  void _forgetFromServer(String serverName) {
    bool fromIt(CotEvent e) => e.source == CotSource.server && e.sourceName == serverName;
    contacts.removeWhere((_, e) => fromIt(e));
    markers.removeWhere((uid, e) => !_ownMarkers.contains(uid) && fromIt(e));
    notifyListeners();
  }

  /// The server says our channels changed (an admin moved us, or another of
  /// our devices switched them).
  void _onServerGroupsChanged(String? serverName) {
    for (final c in connections.values.where((c) => c.config.name == serverName)) {
      _forgetFromServer(c.config.name);
      unawaited(refreshServerGroups(c.config.id, sendLatestSa: true));
      unawaited(_syncSubscribedMissions(c.config.id));
    }
  }

  // ---- reporting our position --------------------------------------------

  CotEvent? _selfSa(int staleSec, {String? endpoint}) {
    final f = fix;
    if (f == null || !settings.broadcastPosition) return null;
    return buildSelfSa(
      uid: settings.uid,
      callsign: settings.callsign,
      team: settings.team,
      role: settings.role,
      lat: f.latitude,
      lon: f.longitude,
      hae: f.altitude,
      accuracyM: f.accuracy > 0 ? f.accuracy : null,
      altAccuracyM: f.altitudeAccuracy > 0 ? f.altitudeAccuracy : null,
      speedMps: f.speed >= 0 ? f.speed : 0,
      courseDeg: heading ?? 0,
      battery: battery,
      staleSec: staleSec,
      device: Platform.isIOS ? 'iPhone' : 'Android',
      os: Platform.operatingSystemVersion,
      endpoint: endpoint ?? MeshSa.serverOnlyEndpoint,
    );
  }

  /// Stale time to advertise on a link: never shorter than a few missed
  /// reports, so we do not flicker stale between updates.
  int _staleFor(int intervalSec) {
    final floor = intervalSec * 2 + 15;
    return settings.staleSec > floor ? settings.staleSec : floor;
  }

  void _tick() {
    final now = DateTime.now();
    for (final c in connections.values) {
      final asked = _policyAsked[c.config.id];
      if (c.isConnected && asked != null && now.difference(asked).inMinutes >= 60) {
        unawaited(refreshServerPolicy(c.config.id));
      }
    }
    if (now.difference(_lastServerSa).inSeconds >= settings.serverIntervalSec) {
      final sa = _selfSa(_staleFor(settings.serverIntervalSec));
      if (sa != null && connections.isNotEmpty) {
        for (final c in connections.values) {
          c.send(sa);
        }
        _lastServerSa = now;
      }
    }
    if (meshSa.running.value && now.difference(_lastMeshSa).inSeconds >= settings.meshSaIntervalSec) {
      final stale = _staleFor(settings.meshSaIntervalSec);
      if (_selfSa(stale) != null) {
        // Each network gets a report carrying our address on that network,
        // so peers can send us direct messages.
        meshSa.sendSelf((endpoint) => _selfSa(stale, endpoint: endpoint)!);
        _lastMeshSa = now;
      }
    }
    if (meshtastic.isConnected && now.difference(_lastMeshtasticSa).inSeconds >= settings.meshtasticIntervalSec) {
      final sa = _selfSa(_staleFor(settings.meshtasticIntervalSec));
      if (sa != null) {
        meshtastic.send(sa);
        _lastMeshtasticSa = now;
      }
    }
    if (beartooth.isConnected && now.difference(_lastBeartoothSa).inSeconds >= settings.beartoothIntervalSec) {
      final sa = _selfSa(_staleFor(settings.beartoothIntervalSec));
      if (sa != null) {
        beartooth.sendPosition(sa);
        _lastBeartoothSa = now;
      }
    }
    if (now.second % 10 == 0) _prune();
  }

  /// Sends our position on every link right now.
  void reportNow() {
    _lastServerSa = _lastMeshSa = _lastMeshtasticSa = _lastBeartoothSa = DateTime.fromMillisecondsSinceEpoch(0);
    _tick();
  }

  void _prune() {
    final now = DateTime.now().toUtc();
    final maxAge = Duration(minutes: settings.contactMaxAgeMin);
    var changed = false;
    contacts.removeWhere((_, e) {
      final gone = now.difference(e.receivedAt) > maxAge && e.isStale;
      changed |= gone;
      return gone;
    });
    markers.removeWhere((uid, e) {
      final gone = !_ownMarkers.contains(uid) && !isMissionItem(uid) && e.isStale;
      changed |= gone;
      return gone;
    });
    // Contacts also change appearance as they go stale, so repaint regardless.
    if (changed || contacts.isNotEmpty) notifyListeners();
  }

  // ---- incoming -----------------------------------------------------------

  void ingest(CotEvent e) {
    if (e.isDelete) {
      final target = e.attr('link', 'uid') ?? e.uid;
      final hadMarker = markers.remove(target) != null;
      final hadContact = contacts.remove(target) != null;
      if (hadMarker || hadContact) {
        _ownMarkers.remove(target);
        _saveMarkers();
        notifyListeners();
      }
      return;
    }
    if (e.type.startsWith('t-x-m-')) {
      if (e.source == CotSource.server) _onMissionNotice(e);
      return;
    }
    if (e.type == 't-x-g-c') {
      if (e.source == CotSource.server && !e.uid.contains(settings.uid)) _onServerGroupsChanged(e.sourceName);
      return;
    }
    if (e.isChat) {
      final msg = parseChat(e, selfUid: settings.uid, knownGroup: groups.containsKey);
      if (msg != null && !msg.mine) _onChat(msg);
      return;
    }
    if (e.type == FileShare.requestType) {
      _onFileShare(e);
      return;
    }
    if (e.type == FileShare.ackType) {
      _onFileAck(e);
      return;
    }
    if (e.uid == settings.uid) return;
    if (e.type.startsWith('b-t-f') || e.type.startsWith('t-')) return; // receipts, control
    if (isShapeType(e.type)) {
      // Routes and drawn shapes; a route has no position of its own.
      if (MapShape.fromEvent(e) == null) return;
      markers[e.uid] = _placed(e);
      notifyListeners();
      return;
    }
    if (e.lat == 0 && e.lon == 0) return; // "location hidden"
    if (e.isSelfReported) {
      final known = contacts[e.uid];
      // A direct link beats a slower one for the same contact.
      if (known != null && e.source.isRadio && !known.source.isRadio && !known.isStale) {
        return;
      }
      contacts[e.uid] = e;
      notifyListeners();
    } else if (e.isAtom || e.type.startsWith('b-m-p')) {
      markers[e.uid] = e;
      notifyListeners();
    }
  }

  // ---- chat ---------------------------------------------------------------

  void _addMessage(ChatMessage m) {
    if (!_seenMessages.add('${m.senderUid}|${m.id}')) return;
    final thread = chats.putIfAbsent(m.conversationId, () => [])..add(m);
    if (thread.length > maxStoredPerConversation) {
      for (final old in thread.sublist(0, thread.length - maxStoredPerConversation)) {
        _seenMessages.remove('${old.senderUid}|${old.id}');
      }
      thread.removeRange(0, thread.length - maxStoredPerConversation);
    }
    chatNames[m.conversationId] = m.conversationName;
    if (!m.mine && openConversation != m.conversationId) {
      unread[m.conversationId] = (unread[m.conversationId] ?? 0) + 1;
    }
    _saveChats();
    notifyListeners();
  }

  // ---- chat history on disk ----------------------------------------------

  /// Oldest messages beyond this many are dropped from a conversation.
  static const int maxStoredPerConversation = 500;

  Timer? _chatSave;

  Future<File> _chatFile() async => File(p.join((await getApplicationDocumentsDirectory()).path, 'chats.json'));

  /// What goes in the history file.
  static String encodeChats(
          Map<String, List<ChatMessage>> chats, Map<String, String> names, Map<String, int> unread) =>
      jsonEncode({
        'names': names,
        'unread': unread,
        'messages': [for (final thread in chats.values) ...thread.map((m) => m.toJson())],
      });

  /// Reads a history file back. Entries that cannot be read are skipped.
  static ({Map<String, List<ChatMessage>> chats, Map<String, String> names, Map<String, int> unread}) decodeChats(
      String raw) {
    final chats = <String, List<ChatMessage>>{};
    final names = <String, String>{};
    final unread = <String, int>{};
    try {
      final j = jsonDecode(raw);
      if (j is Map) {
        (j['names'] as Map?)?.forEach((k, v) => names['$k'] = '$v');
        (j['unread'] as Map?)?.forEach((k, v) {
          if (v is int && v > 0) unread['$k'] = v;
        });
        for (final m in (j['messages'] as List? ?? const []).map(ChatMessage.fromJson).whereType<ChatMessage>()) {
          chats.putIfAbsent(m.conversationId, () => []).add(m);
        }
      }
    } catch (_) {
      // A damaged file only loses history.
    }
    return (chats: chats, names: names, unread: unread);
  }

  Future<void> _loadChats() async {
    try {
      final f = await _chatFile();
      if (!await f.exists()) return;
      final saved = decodeChats(await f.readAsString());
      chats.addAll(saved.chats);
      chatNames.addAll(saved.names);
      unread.addAll(saved.unread);
      for (final thread in chats.values) {
        _seenMessages.addAll(thread.map((m) => '${m.senderUid}|${m.id}'));
      }
    } catch (_) {
      // Start with no history rather than fail to start.
    }
  }

  /// Writes the history shortly after a change, so a burst of messages is
  /// one write.
  void _saveChats() {
    _chatSave?.cancel();
    _chatSave = Timer(const Duration(milliseconds: 300), () async {
      try {
        final f = await _chatFile();
        // Write beside the file and swap it in, so a crash mid-write cannot
        // leave half a file.
        final tmp = File('${f.path}.tmp');
        await tmp.writeAsString(encodeChats(chats, chatNames, unread), flush: true);
        await tmp.rename(f.path);
      } catch (_) {
        // History stays in memory; the next change tries again.
      }
    });
  }

  /// Deletes a conversation's messages from this device.
  void clearConversation(String conversationId) {
    for (final m in chats.remove(conversationId) ?? const <ChatMessage>[]) {
      _seenMessages.remove('${m.senderUid}|${m.id}');
    }
    unread.remove(conversationId);
    if (kindOf(conversationId) == ChatKind.direct) chatNames.remove(conversationId);
    _saveChats();
    notifyListeners();
  }

  int get totalUnread => unread.values.fold(0, (a, b) => a + b);

  void markRead(String conversationId) {
    openConversation = conversationId;
    if (unread.remove(conversationId) != null) {
      _saveChats();
      notifyListeners();
    }
  }

  void _onChat(ChatMessage msg) {
    if (msg.deleteChild != null) {
      // Only the creator can delete a group, and never one of ours.
      final g = groups[msg.deleteChild];
      if (g != null && !g.owner) _dropGroup(g.id);
      return;
    }
    if (msg.kind == ChatKind.group) {
      _mergeGroup(msg);
      if (msg.text == updatedContactsText || msg.text == kickedFromGroupText) return;
    }
    _addMessage(msg);
  }

  /// Creates or updates a group from a message sent to it.
  void _mergeGroup(ChatMessage msg) {
    final existing = groups[msg.conversationId];
    if (existing != null && existing.owner) return; // we decide who is in ours
    final self = settings.uid;
    final g = existing ?? (groups[msg.conversationId] = ChatGroup(id: msg.conversationId, name: msg.conversationName, owner: false));
    if (msg.conversationName != msg.conversationId) g.name = msg.conversationName;
    final listed = msg.hierarchyMembers;
    if (listed != null) {
      final others = Map.of(listed)..remove(self);
      if (msg.groupOwner) {
        g.members
          ..clear()
          ..addAll(others);
        g.locked = !listed.containsKey(self);
      } else {
        g.members.addAll(others);
      }
    } else {
      for (final uid in msg.listedUids) {
        if (uid != self) g.members.putIfAbsent(uid, () => contacts[uid]?.displayName ?? uid);
      }
    }
    g.members.putIfAbsent(msg.senderUid, () => msg.senderCallsign);
    if (msg.text == kickedFromGroupText) g.locked = true;
    chatNames[g.id] = g.name;
    _saveGroups();
    notifyListeners();
  }

  void _saveGroups() => settings.chatGroups = ChatGroup.listToJson(groups.values);

  void _dropGroup(String id) {
    groups.remove(id);
    chats.remove(id);
    unread.remove(id);
    chatNames.remove(id);
    _saveGroups();
    _saveChats();
    notifyListeners();
  }

  /// Our team's room, and our role's room when the role has one.
  String get teamRoomId => settings.team;
  String? get roleRoomId => isRoleRoom(settings.role) ? settings.role : null;

  ChatKind kindOf(String conversationId) {
    if (conversationId == allChatRooms) return ChatKind.everyone;
    if (groups.containsKey(conversationId)) return ChatKind.group;
    if (isTeamRoom(conversationId)) return ChatKind.team;
    if (isRoleRoom(conversationId)) return ChatKind.role;
    return ChatKind.direct;
  }

  /// What kind of room [id] is when it is one we should hear on the radio:
  /// our own team's or role's room, or a group we are in.
  ChatKind? radioRoomKind(String id) {
    final g = groups[id];
    if (g != null) return g.locked ? null : ChatKind.group;
    if (isTeamRoom(id)) return id == settings.team ? ChatKind.team : null;
    if (isRoleRoom(id)) return id == settings.role ? ChatKind.role : null;
    return null;
  }

  String conversationName(String conversationId) =>
      groups[conversationId]?.name ?? chatNames[conversationId] ?? contacts[conversationId]?.displayName ?? conversationId;

  /// The other people in a room, UID to callsign. Team and role rooms hold
  /// whoever currently reports that team or role.
  Map<String, String> roomMembers(String conversationId) {
    switch (kindOf(conversationId)) {
      case ChatKind.group:
        return Map.of(groups[conversationId]!.members);
      case ChatKind.team:
        final wanted = conversationId.toLowerCase();
        return {
          for (final c in contacts.values)
            if (c.team?.toLowerCase() == wanted) c.uid: c.displayName
        };
      case ChatKind.role:
        return {
          for (final c in contacts.values)
            if (c.role == conversationId) c.uid: c.displayName
        };
      case ChatKind.everyone || ChatKind.direct:
        return const {};
    }
  }

  /// Sends a chat message to everyone, a room, a group or one contact.
  /// Returns a warning when it could not go out on any link (it is still
  /// shown locally).
  Future<String?> sendChat(String text, {String toUid = allChatRooms, String? toCallsign}) async {
    if (settings.blockChat) return chatBlockedText;
    switch (kindOf(toUid)) {
      case ChatKind.team:
        return _sendToMembers(text: text, id: toUid, name: toUid, parent: teamGroupsParent, members: roomMembers(toUid));
      case ChatKind.role:
        return _sendToMembers(text: text, id: toUid, name: toUid, parent: rootContactGroup, members: roomMembers(toUid));
      case ChatKind.group:
        final g = groups[toUid]!;
        if (g.locked) return 'Not sent: you are no longer in this group';
        return _sendGroup(g, text);
      case ChatKind.everyone || ChatKind.direct:
        break;
    }
    final f = fix;
    final e = buildChat(
      senderUid: settings.uid,
      senderCallsign: settings.callsign,
      text: text,
      toUid: toUid,
      toCallsign: toCallsign,
      lat: f?.latitude ?? 0,
      lon: f?.longitude ?? 0,
    );
    final msg = parseChat(e, selfUid: settings.uid)!;
    _addMessage(msg);

    var sent = false;
    for (final c in connections.values) {
      sent |= c.send(e);
    }
    if (meshSa.running.value) {
      // A direct message goes straight to the recipient's device when we hear
      // them on the local network. If that fails, or they do not accept direct
      // traffic, it goes to the shared chat group instead. Someone we only
      // hear through a server is not on the local network at all.
      final recipient = toUid == allChatRooms ? null : contacts[toUid];
      final direct = recipient == null ? null : MeshSa.directAddress(recipient);
      final delivered =
          direct != null && await meshSa.sendDirect(e, host: direct.host, port: direct.port, udp: direct.udp);
      final local = recipient?.source != CotSource.server;
      if (!delivered && local) meshSa.send(e);
      if (delivered || local) sent = true;
    }
    if (meshtastic.isConnected) {
      // Direct messages only go over the radio when that is how we hear the
      // recipient; group messages always do.
      final viaRadio = toUid == allChatRooms || contacts[toUid]?.source == CotSource.meshtastic;
      if (viaRadio) {
        final err = await meshtastic.send(e);
        if (err == null) {
          sent = true;
        } else if (!sent) {
          return 'Not sent over Meshtastic: $err';
        }
      }
    }
    if (beartooth.isConnected) {
      final viaRadio = toUid == allChatRooms || contacts[toUid]?.source == CotSource.beartooth;
      if (viaRadio) {
        final err = await beartooth.sendChat(e);
        if (err == null) {
          sent = true;
        } else if (!sent) {
          return 'Not sent over Beartooth: $err';
        }
      }
    }
    return sent ? null : 'Not sent: no server, network mesh or radio is connected';
  }

  Future<String?> _sendGroup(ChatGroup g, String text, {Map<String, String>? recipients, bool show = true}) =>
      _sendToMembers(
        text: text,
        id: g.id,
        name: g.name,
        parent: userGroupsParent,
        members: g.members,
        recipients: recipients,
        groupOwner: g.owner,
        hierarchyXml: g.hierarchyXml(selfUid: settings.uid, selfCallsign: settings.callsign),
        show: show,
      );

  /// Sends one message to the people in a room. Members reached through a
  /// TAK server get it from the server, addressed by callsign; members heard
  /// on the local network get it straight from this device. [recipients]
  /// narrows who it goes to without changing who the message says is in the
  /// room.
  Future<String?> _sendToMembers({
    required String text,
    required String id,
    required String name,
    required String parent,
    required Map<String, String> members,
    Map<String, String>? recipients,
    bool groupOwner = false,
    String? hierarchyXml,
    String? deleteChild,
    bool show = true,
  }) async {
    if (settings.blockChat) return chatBlockedText;
    final to = recipients ?? members;
    final local = <String, ({String host, int port, bool udp})>{};
    final viaServer = <String>[];
    for (final m in to.entries) {
      final contact = contacts[m.key];
      final direct = contact == null ? null : MeshSa.directAddress(contact);
      if (direct != null && meshSa.running.value) {
        local[m.key] = direct;
      } else if (!(contact?.source.isRadio ?? false)) {
        viaServer.add(contact?.callsign ?? m.value);
      }
    }
    final f = fix;
    final e = buildChat(
      senderUid: settings.uid,
      senderCallsign: settings.callsign,
      text: text,
      toUid: id,
      toCallsign: name,
      lat: f?.latitude ?? 0,
      lon: f?.longitude ?? 0,
      parent: parent,
      groupOwner: groupOwner,
      memberUids: members.keys.toList(),
      destCallsigns: viaServer,
      hierarchyXml: hierarchyXml,
      deleteChild: deleteChild,
    );
    if (show) _addMessage(parseChat(e, selfUid: settings.uid, knownGroup: groups.containsKey)!);
    if (to.isEmpty) return 'Not sent: nobody else is in this room yet';

    var sent = false;
    // Without a named recipient a server would hand the message to everyone.
    if (viaServer.isNotEmpty) {
      for (final c in connections.values) {
        sent |= c.send(e);
      }
    }
    final delivered = await Future.wait(
        [for (final d in local.values) meshSa.sendDirect(e, host: d.host, port: d.port, udp: d.udp)]);
    sent |= delivered.contains(true);
    // One radio transmission reaches every member heard that way. Changes to
    // a group go in full so its members learn who is in it.
    String? radioProblem;
    if (meshtastic.isConnected && to.keys.any((uid) => contacts[uid]?.source == CotSource.meshtastic)) {
      radioProblem = await meshtastic.send(e, full: settings.meshtasticFullChat || !show || deleteChild != null);
      if (radioProblem == null) sent = true;
    }
    if (sent) return null;
    return radioProblem != null
        ? 'Not sent over Meshtastic: $radioProblem'
        : 'Not sent: none of the members can be reached right now';
  }

  /// Creates a group with [members] (UID to callsign) and tells them.
  ChatGroup createGroup(String name, Map<String, String> members) {
    final g = ChatGroup(id: const Uuid().v4(), name: name, owner: true, members: Map.of(members));
    groups[g.id] = g;
    chatNames[g.id] = g.name;
    _saveGroups();
    notifyListeners();
    unawaited(_sendGroup(g, updatedContactsText, show: false));
    return g;
  }

  /// Changes who is in a group we created, and tells everyone affected.
  void setGroupMembers(String id, Map<String, String> members) {
    final g = groups[id];
    if (g == null || !g.owner) return;
    final removed = {
      for (final m in g.members.entries)
        if (!members.containsKey(m.key)) m.key: m.value
    };
    g.members
      ..clear()
      ..addAll(members);
    _saveGroups();
    notifyListeners();
    unawaited(_sendGroup(g, updatedContactsText, show: false));
    if (removed.isNotEmpty) unawaited(_sendGroup(g, kickedFromGroupText, recipients: removed, show: false));
  }

  /// Removes a group from this device. If we created it, everyone else's
  /// copy is deleted too.
  void deleteGroup(String id) {
    final g = groups[id];
    if (g == null) return;
    if (g.owner && g.members.isNotEmpty) {
      unawaited(_sendToMembers(
        text: 'Deleted group: ${g.name}',
        id: userGroupsParent,
        name: 'Groups',
        parent: rootContactGroup,
        members: g.members,
        groupOwner: true,
        hierarchyXml: ChatGroup.emptyHierarchyXml,
        deleteChild: g.id,
        show: false,
      ));
    }
    _dropGroup(id);
  }

  // ---- markers ------------------------------------------------------------

  static const chatBlockedText = 'Sending chat is switched off on this device by its administrator';
  static const sharingBlockedText = 'Sharing this is switched off on this device by its administrator';

  /// Whether the admin lock lets this kind of map item be sent to others.
  bool get canSharePoints => !settings.blockMarkerSharing;
  bool get canShareShapes => !settings.blockShapeSharing;
  bool canShareItem(CotEvent e) => MapShape.fromEvent(e) != null ? canShareShapes : canSharePoints;

  void _broadcast(CotEvent e) {
    for (final c in connections.values) {
      c.send(e);
    }
    meshSa.send(e);
    if (settings.meshtasticMarkers && meshtastic.isConnected) meshtastic.sendCot(e);
    if (settings.beartoothMarkers && beartooth.isConnected) {
      beartooth.sendCot(e);
    }
  }

  /// Sends a marker over the Meshtastic radio (again). Returns a reason when
  /// it could not be sent, or null on success.
  Future<String?> sendMarkerOverRadio(String uid) async {
    final e = markers[uid];
    if (e == null) return 'the marker is gone';
    if (!isSharedMarker(uid)) return 'this point is on your map only; share it first';
    if (!canShareItem(e)) return sharingBlockedText;
    return meshtastic.sendCot(e);
  }

  /// A shape's event positioned where the shape is; anything else as it is.
  static CotEvent _placed(CotEvent e) => MapShape.fromEvent(e)?.anchored(e) ?? e;

  /// Adds a route or shape drawn on the map and shares it. With [uid] it
  /// replaces the one already there, for everyone who has it.
  CotEvent addShape({
    String? uid,
    required ShapeKind kind,
    required String name,
    required List<GeoPoint> points,
    double radiusM = 0,
    int colorArgb = MapShape.defaultColor,
  }) {
    final e = _placed(buildShape(
      uid: uid,
      remarks: uid == null ? null : markers[uid]?.remarks,
      kind: kind,
      name: name,
      points: points,
      radiusM: radiusM,
      colorArgb: colorArgb,
      creatorUid: settings.uid,
      creatorCallsign: settings.callsign,
    ));
    // One that others already have keeps its old form for them when sharing
    // has since been switched off here.
    final keepLocal = !canShareShapes && (uid == null || !isSharedMarker(uid));
    markers[e.uid] = e;
    _ownMarkers.add(e.uid);
    _saveMarkers();
    if (canShareShapes) {
      _broadcast(e);
    } else if (keepLocal && isSharedMarker(e.uid)) {
      settings.unsharedMarkers = [...settings.unsharedMarkers, e.uid];
    }
    notifyListeners();
    return e;
  }

  CotEvent dropMarker({
    required String name,
    required double lat,
    required double lon,
    String affiliation = 'u',
    String? type,
    String? remarks,
    int? colorArgb,
    String? uid,
    bool share = true,
  }) {
    final e = buildMarker(
      uid: uid,
      name: name,
      lat: lat,
      lon: lon,
      affiliation: affiliation,
      type: type,
      remarks: remarks,
      colorArgb: colorArgb,
      creatorUid: settings.uid,
      creatorCallsign: settings.callsign,
    );
    markers[e.uid] = e;
    _ownMarkers.add(e.uid);
    _saveMarkers();
    if (share && canSharePoints) {
      _broadcast(e);
    } else {
      settings.unsharedMarkers = [...settings.unsharedMarkers, e.uid];
    }
    notifyListeners();
    return e;
  }

  /// Whether a point of mine has been sent to others; false for one dropped
  /// for my own map only.
  bool isSharedMarker(String uid) => !settings.unsharedMarkers.contains(uid);

  /// Sends a point that was dropped for my own map only.
  void shareMarker(String uid) {
    final e = markers[uid];
    if (e == null || isSharedMarker(uid) || !canShareItem(e)) return;
    settings.unsharedMarkers = settings.unsharedMarkers.where((u) => u != uid).toList();
    _broadcast(e);
    notifyListeners();
  }

  /// Sends several map items to everyone at once. Ones dropped for my own
  /// map become shared; ones already out are sent again. Returns how many
  /// went and how many the admin lock held back.
  ({int sent, int blocked}) shareItems(Iterable<String> uids) {
    var sent = 0, blocked = 0;
    for (final uid in uids.toList()) {
      final e = markers[uid];
      if (e == null) continue;
      if (!canShareItem(e)) {
        blocked++;
        continue;
      }
      if (!isSharedMarker(uid)) {
        settings.unsharedMarkers = settings.unsharedMarkers.where((u) => u != uid).toList();
      }
      _broadcast(e);
      sent++;
    }
    if (sent > 0) notifyListeners();
    return (sent: sent, blocked: blocked);
  }

  /// Sends several map items to chosen contacts only: through the server
  /// for contacts heard there, straight to the device for contacts on the
  /// local network. Contacts heard only by radio cannot be singled out.
  /// Returns how many items went, how many the admin lock held back, and
  /// the contacts that could not be reached.
  Future<({int sent, int blocked, List<String> unreached})> sendItemsTo(
      Iterable<String> uids, Iterable<String> contactUids) async {
    final to = contactUids.map((u) => contacts[u]).whereType<CotEvent>().toList();
    final viaServer = to.where((c) => c.source == CotSource.server).toList();
    final local = <CotEvent, ({String host, int port, bool udp})>{
      for (final c in to) c: ?MeshSa.directAddress(c),
    };
    final reached = <String>{
      if (connections.values.any((c) => c.isConnected)) ...viaServer.map((c) => c.uid),
    };
    var sent = 0, blocked = 0;
    for (final uid in uids.toList()) {
      final e = markers[uid];
      if (e == null) continue;
      if (!canShareItem(e)) {
        blocked++;
        continue;
      }
      var went = false;
      if (viaServer.isNotEmpty) {
        // The server delivers an event to the callsigns named in it and to nobody else.
        final dest = viaServer.map((c) => '<dest callsign="${CotEvent.escape(c.displayName)}"/>').join();
        final directed = CotEvent(
          uid: e.uid,
          type: e.type,
          how: e.how,
          lat: e.lat,
          lon: e.lon,
          hae: e.hae,
          ce: e.ce,
          le: e.le,
          time: e.time,
          start: e.start,
          stale: e.stale,
          detailXml: '${e.detailXml.replaceAll(RegExp(r'<marti>.*?</marti>|<marti\s*/>', dotAll: true), '')}'
              '<marti>$dest</marti>',
        );
        for (final c in connections.values) {
          went |= c.send(directed);
        }
      }
      for (final entry in local.entries) {
        final a = entry.value;
        if (await meshSa.sendDirect(e, host: a.host, port: a.port, udp: a.udp)) {
          went = true;
          reached.add(entry.key.uid);
        }
      }
      if (went) sent++;
    }
    return (
      sent: sent,
      blocked: blocked,
      unreached: [
        for (final c in to)
          if (!reached.contains(c.uid)) c.displayName,
      ],
    );
  }

  void deleteMarker(String uid, {bool tellOthers = true}) {
    final e = markers.remove(uid);
    if (e == null) return;
    final shared = isSharedMarker(uid);
    if (!shared) settings.unsharedMarkers = settings.unsharedMarkers.where((u) => u != uid).toList();
    _ownMarkers.remove(uid);
    if (_nav?.uid == uid) _nav = null;
    _saveMarkers();
    // Nobody else has a point that was never sent.
    if (tellOthers && shared) _broadcast(buildDelete(targetUid: uid, targetType: e.type));
    notifyListeners();
  }

  bool isOwnMarker(String uid) => _ownMarkers.contains(uid);

  Future<File> _markerFile() async =>
      File(p.join((await getApplicationDocumentsDirectory()).path, 'markers.xml'));

  Future<void> _loadMarkers() async {
    try {
      final f = await _markerFile();
      if (!await f.exists()) return;
      for (final line in await f.readAsLines()) {
        final e = CotEvent.tryParse(line, source: CotSource.local);
        if (e == null) continue;
        markers[e.uid] = _placed(e);
        _ownMarkers.add(e.uid);
      }
    } catch (_) {
      // A damaged file only loses saved markers; start clean.
    }
  }

  void _saveMarkers() {
    final lines = _ownMarkers.map((uid) => markers[uid]?.toXml()).whereType<String>().join('\n');
    () async {
      try {
        await (await _markerFile()).writeAsString(lines);
      } catch (_) {
        // Losing the saved copy is not fatal; markers stay in memory.
      }
    }();
  }

  // ---- navigation ---------------------------------------------------------

  /// The current target, following it if it is something that moves.
  NavTarget? get navTarget {
    final n = _nav;
    if (n == null || n.uid == null) return n;
    final live = contacts[n.uid] ?? markers[n.uid];
    if (live == null) return n;
    final leg = n.leg;
    if (leg != null) {
      final route = MapShape.fromEvent(live);
      if (route == null || leg >= route.points.length) return n;
      final p = route.points[leg];
      return NavTarget(
          uid: n.uid,
          name: '${live.displayName} · ${route.waypointName(leg)} (${leg + 1}/${route.points.length})',
          lat: p.lat,
          lon: p.lon,
          leg: leg);
    }
    return NavTarget(uid: n.uid, name: live.displayName, lat: live.lat, lon: live.lon);
  }

  /// Starts navigating to a contact or map item. A route is followed
  /// waypoint by waypoint, starting from the one nearest to us.
  void navigateToItem(CotEvent e) {
    final shape = MapShape.fromEvent(e);
    if (shape == null || shape.kind != ShapeKind.route) {
      navigateTo(NavTarget(uid: e.uid, name: e.displayName, lat: e.lat, lon: e.lon));
      return;
    }
    var leg = 0;
    final f = fix;
    if (f != null) {
      var best = double.infinity;
      for (var i = 0; i < shape.points.length; i++) {
        final d = distanceM(f.latitude, f.longitude, shape.points[i].lat, shape.points[i].lon);
        if (d < best) {
          best = d;
          leg = i;
        }
      }
    }
    final p = shape.points[leg];
    navigateTo(NavTarget(uid: e.uid, name: e.displayName, lat: p.lat, lon: p.lon, leg: leg));
    _advanceRoute();
  }

  /// How close counts as having reached a route waypoint.
  static const double waypointReachedM = 25;

  /// Moves on to the next waypoint of a followed route once we reach one.
  void _advanceRoute() {
    final n = _nav, f = fix;
    final leg = n?.leg;
    if (n == null || leg == null || f == null) return;
    final e = markers[n.uid];
    final route = e == null ? null : MapShape.fromEvent(e);
    if (route == null || leg >= route.points.length - 1) return;
    final p = route.points[leg];
    if (distanceM(f.latitude, f.longitude, p.lat, p.lon) > waypointReachedM) return;
    final next = route.points[leg + 1];
    _nav = NavTarget(uid: n.uid, name: n.name, lat: next.lat, lon: next.lon, leg: leg + 1);
  }

  void navigateTo(NavTarget? target) {
    _nav = target;
    notifyListeners();
  }

  /// Distance (m) and true bearing from our position to the point.
  (double, double)? rangeAndBearing(double lat, double lon) {
    final f = fix;
    if (f == null) return null;
    return (distanceM(f.latitude, f.longitude, lat, lon), bearingDeg(f.latitude, f.longitude, lat, lon));
  }

  // ---- data packages ------------------------------------------------------

  /// Packages kept on this device, newest first.
  final List<PackageRecord> packages = [];

  /// Something that happened in the background, to tell the user once.
  final ValueNotifier<String?> notice = ValueNotifier(null);

  /// Packages larger than this are not fetched when a contact offers them.
  static const int maxPackageBytes = 100 * 1024 * 1024;

  /// Acknowledgements awaited, by their id: the package and who it went to.
  final Map<String, (String, String)> _pendingAcks = {};
  final Set<String> _seenShares = {};

  Future<Directory> _packageDir() async {
    final dir = Directory(p.join((await getApplicationDocumentsDirectory()).path, 'packages'));
    await dir.create(recursive: true);
    return dir;
  }

  Future<File> packageFile(PackageRecord r) async => File(p.join((await _packageDir()).path, '${r.id}.zip'));

  /// Where a package's files that this app has no use for are kept.
  Future<Directory> packageFilesDir(String id) async => Directory(p.join((await _packageDir()).path, 'files', id));

  Future<void> _loadPackages() async {
    try {
      final f = File(p.join((await _packageDir()).path, 'index.json'));
      if (await f.exists()) packages.addAll(PackageRecord.listFromJson(await f.readAsString()));
    } catch (_) {}
  }

  Future<void> _savePackages() async {
    try {
      await File(p.join((await _packageDir()).path, 'index.json')).writeAsString(PackageRecord.listToJson(packages));
    } catch (_) {}
  }

  /// Puts a map item from a package on the map, to stay until deleted. It is
  /// ours to keep but has not been sent to anyone.
  bool _adoptPackageItem(CotEvent e) {
    if (e.uid == settings.uid || e.isDelete) return false;
    final CotEvent placed;
    if (isShapeType(e.type)) {
      if (MapShape.fromEvent(e) == null) return false;
      placed = _placed(e);
    } else if (e.isAtom || e.type.startsWith('b-m-p')) {
      if (e.lat == 0 && e.lon == 0) return false;
      placed = e;
    } else {
      return false;
    }
    markers[placed.uid] = placed;
    if (_ownMarkers.add(placed.uid) && !settings.unsharedMarkers.contains(placed.uid)) {
      settings.unsharedMarkers = [...settings.unsharedMarkers, placed.uid];
    }
    return true;
  }

  Future<void> _applyPackage(DataPackage pkg, Uint8List zip, PackageImport out, bool allowServers, int depth) async {
    var settingsDone = false;
    for (final item in pkg.active) {
      try {
        switch (item.kind) {
          case PackageItemKind.mapItem:
            final e = item.event;
            if (e != null && _adoptPackageItem(e)) {
              out.mapItems++;
            } else {
              out.problems.add('${item.fileName}: not a map item this app can show');
            }
          case PackageItemKind.mapSource:
            final sources = MapSource.parseAtakXml(utf8.decode(item.bytes, allowMalformed: true));
            addSources(sources);
            out.maps += sources.length;
          case PackageItemKind.mapFile:
            final dest = p.join(await TileStore.mapsDir(), item.fileName);
            await File(dest).writeAsBytes(item.bytes);
            try {
              final sources = await TileStore.describeFile(dest);
              addSources(sources);
              out.maps += sources.length;
            } on FormatException {
              await File(dest).delete().catchError((_) => File(dest));
              rethrow;
            }
          case PackageItemKind.serverSettings:
            if (settingsDone) break;
            settingsDone = true;
            if (!allowServers) {
              out.problems.add('Server settings in this package were not applied. '
                  'If you trust the sender, save the package as a file and import it under TAK servers.');
              break;
            }
            final tmp = File(p.join((await _packageDir()).path, 'import-${DateTime.now().microsecondsSinceEpoch}.zip'));
            await tmp.writeAsBytes(zip);
            try {
              for (final s in await importDataPackage(tmp.path)) {
                saveServer(s);
                out.servers++;
              }
            } finally {
              await tmp.delete().catchError((_) => tmp);
            }
          case PackageItemKind.certificate:
            break; // taken with the server settings that name it
          case PackageItemKind.package:
            if (depth >= 2) {
              out.problems.add('${item.fileName}: packages nested this deep are not opened');
              break;
            }
            await _applyPackage(DataPackage.read(item.bytes, fallbackName: item.fileName), item.bytes, out,
                allowServers, depth + 1);
          case PackageItemKind.kml:
            // Pictures a bare .kml refers to sit beside it in the package.
            final folder = item.path.contains('/') ? item.path.substring(0, item.path.lastIndexOf('/') + 1) : '';
            final beside = {for (final other in pkg.items) other.path.toLowerCase(): other.bytes};
            await _applyKml(
                KmlFile.read(item.bytes,
                    fileName: item.fileName,
                    resolve: (href) {
                      final key = Uri.decodeComponent(href.replaceAll('\\', '/')).toLowerCase();
                      return beside['${folder.toLowerCase()}$key'] ?? beside[key];
                    }),
                item.fileName,
                out);
          case PackageItemKind.file:
            // A picture that a KML file in the package lays over the map is
            // taken with that file.
            final dir = await packageFilesDir(pkg.uid);
            await dir.create(recursive: true);
            await File(p.join(dir.path, item.fileName)).writeAsBytes(item.bytes);
            out.files++;
        }
      } on FormatException catch (e) {
        out.problems.add('${item.fileName}: ${e.message}');
      } on ProvisioningException catch (e) {
        out.problems.add('${item.fileName}: ${e.message}');
      } catch (e) {
        out.problems.add('${item.fileName}: could not be used');
      }
    }
  }

  /// Opens a data package and brings its contents in: map items onto the
  /// map, maps into the map list, server connections into the server list.
  /// Throws [FormatException] when [zip] is not a package. With [keep] the
  /// package is listed afterwards. Server settings are only applied when
  /// [allowServers]; a package that arrives unasked must not be able to
  /// point this device at a server.
  Future<PackageImport> importPackage(
    Uint8List zip, {
    String fallbackName = 'Data package',
    String origin = PackageRecord.imported,
    String from = '',
    bool keep = true,
    bool allowServers = true,
  }) async {
    final pkg = DataPackage.read(zip, fallbackName: fallbackName);
    final out = PackageImport(pkg.name);
    await _applyPackage(pkg, zip, out, allowServers, 0);
    if (out.mapItems > 0) _saveMarkers();
    if (out.overlays > 0) _saveImageOverlays();
    if (keep) {
      final hash = DataPackage.sha256Of(zip);
      packages.removeWhere((r) => r.id == pkg.uid);
      final record = PackageRecord(
        id: pkg.uid,
        name: pkg.name,
        fileName: pkg.fileName,
        size: zip.length,
        sha256: hash,
        origin: origin,
        from: from,
        summary: out.summary,
      );
      await (await packageFile(record)).writeAsBytes(zip);
      packages.insert(0, record);
      out.record = record;
      await _savePackages();
    }
    notifyListeners();
    return out;
  }

  // ---- KML and image overlays ---------------------------------------------

  /// Pictures laid over the map, in the order they were added.
  final List<ImageOverlay> imageOverlays = [];
  String _overlayDir = '';

  /// Where an overlay's picture is on this device.
  String imageOverlayPath(ImageOverlay o) => p.join(_overlayDir, o.file);

  Future<void> _loadImageOverlays() async {
    try {
      final dir = Directory(p.join((await getApplicationDocumentsDirectory()).path, 'overlays'));
      await dir.create(recursive: true);
      _overlayDir = dir.path;
      imageOverlays
        ..clear()
        ..addAll(ImageOverlay.listFromJson(settings.imageOverlays)
            .where((o) => File(p.join(dir.path, o.file)).existsSync()));
    } catch (_) {
      // Overlays are an extra; the map works without them.
    }
  }

  void _saveImageOverlays() => settings.imageOverlays = ImageOverlay.listToJson(imageOverlays);

  void setImageOverlayVisible(String id, bool visible) {
    final o = imageOverlays.where((o) => o.id == id).firstOrNull;
    if (o == null) return;
    o.visible = visible;
    _saveImageOverlays();
    notifyListeners();
  }

  void setImageOverlayOpacity(String id, double opacity) {
    final o = imageOverlays.where((o) => o.id == id).firstOrNull;
    if (o == null) return;
    o.opacity = opacity.clamp(0.1, 1.0);
    _saveImageOverlays();
    notifyListeners();
  }

  Future<void> deleteImageOverlay(String id) async {
    final o = imageOverlays.where((o) => o.id == id).firstOrNull;
    if (o == null) return;
    imageOverlays.remove(o);
    _saveImageOverlays();
    notifyListeners();
    try {
      await File(imageOverlayPath(o)).delete();
    } catch (_) {}
  }

  /// The most placemarks taken from one file, and the most points kept in
  /// one line or area: a phone slows down long before a desktop would.
  static const int maxKmlItems = 2000;
  static const int maxKmlPoints = 300;
  static const int maxOverlayBytes = 40 * 1024 * 1024;

  static String _kmlId(String file, String what) =>
      DataPackage.sha256Of(utf8.encode('$file|$what')).substring(0, 32);

  /// Evenly thins a long line, keeping both ends.
  static List<GeoPoint> _thinned(List<GeoPoint> pts) {
    if (pts.length <= maxKmlPoints) return pts;
    final step = (pts.length - 1) / (maxKmlPoints - 1);
    return [for (var i = 0; i < maxKmlPoints; i++) pts[(i * step).round().clamp(0, pts.length - 1)]];
  }

  /// Puts what a KML file holds on the map: its points, lines and areas as
  /// map items of mine that have not been sent to anyone, and its pictures
  /// as image overlays. Importing the same file again replaces what it
  /// brought the first time.
  Future<void> _applyKml(KmlFile kml, String fileName, PackageImport out) async {
    var index = 0, thinned = 0;
    for (final pm in kml.placemarks.take(maxKmlItems)) {
      index++;
      final uid = 'kml-${_kmlId(fileName, '$index|${pm.name}')}';
      final colour = (pm.colorArgb ?? 0xFFFFFF00).toSigned(32);
      final CotEvent e;
      switch (pm.geometry) {
        case KmlGeometry.point:
          e = buildMarker(
            uid: uid,
            name: pm.name.isEmpty ? 'Point $index' : pm.name,
            lat: pm.points.first.lat,
            lon: pm.points.first.lon,
            type: 'b-m-p-s-m',
            colorArgb: colour,
            remarks: pm.description,
            creatorUid: settings.uid,
            creatorCallsign: settings.callsign,
          );
        case KmlGeometry.line || KmlGeometry.polygon:
          final points = _thinned(pm.points);
          if (points.length < pm.points.length) thinned++;
          final area = pm.geometry == KmlGeometry.polygon;
          e = buildShape(
            uid: uid,
            kind: area ? ShapeKind.polygon : ShapeKind.line,
            name: pm.name.isEmpty ? '${area ? 'Area' : 'Line'} $index' : pm.name,
            points: points,
            colorArgb: colour,
            remarks: pm.description,
            creatorUid: settings.uid,
            creatorCallsign: settings.callsign,
          );
      }
      if (_adoptPackageItem(e)) {
        out.mapItems++;
        out.at ??= (lat: markers[uid]!.lat, lon: markers[uid]!.lon);
      }
    }
    if (kml.placemarks.length > maxKmlItems) {
      out.problems.add('$fileName has ${kml.placemarks.length} items; only the first $maxKmlItems were brought in.');
    }
    if (thinned > 0) {
      out.problems.add('$thinned long line${thinned == 1 ? ' was' : 's were'} simplified to $maxKmlPoints points.');
    }

    for (final o in kml.overlays) {
      final label = o.name.isEmpty ? p.basename(o.href) : o.name;
      if (o.isRemote) {
        out.problems.add('$label: its picture is on the web, not in the file, so it was not brought in.');
        continue;
      }
      final bytes = kml.image(o.href);
      if (bytes == null) {
        out.problems.add('$label: its picture (${o.href}) is not in the file.');
        continue;
      }
      if (bytes.length > maxOverlayBytes) {
        out.problems.add('$label: its picture is too large to lay over the map on a phone.');
        continue;
      }
      final ext = p.extension(o.href).toLowerCase();
      if (!const ['.png', '.jpg', '.jpeg', '.gif', '.bmp', '.webp'].contains(ext)) {
        out.problems.add('$label: ${ext.isEmpty ? 'its picture' : '$ext pictures'} cannot be shown.');
        continue;
      }
      final id = _kmlId(fileName, 'overlay|${o.href}|${o.name}');
      // Named after its contents, so a changed picture is not mistaken for
      // the one already shown.
      final file = '$id-${DataPackage.sha256Of(bytes).substring(0, 8)}$ext';
      await File(p.join(_overlayDir, file)).writeAsBytes(bytes);
      final previous = imageOverlays.where((x) => x.id == id).firstOrNull;
      imageOverlays.removeWhere((x) => x.id == id);
      if (previous != null && previous.file != file) {
        await File(imageOverlayPath(previous)).delete().catchError((_) => File(''));
      }
      imageOverlays.add(ImageOverlay(
        id: id,
        name: label,
        file: file,
        topLeft: o.topLeft,
        bottomLeft: o.bottomLeft,
        bottomRight: o.bottomRight,
        opacity: previous?.opacity ?? o.opacity.clamp(0.1, 1.0),
        from: fileName,
      ));
      out.overlays++;
      out.at ??= imageOverlays.last.centre;
    }
  }

  /// Brings in the file at [path], whatever it is: an offline map (MBTiles,
  /// ATAK-style SQLite or GeoPackage), KML or KMZ, or a data package.
  /// Throws [FormatException] when it is none of those.
  Future<PackageImport> importPath(String path) async {
    final name = p.basename(path);
    final head = await File(path).openRead(0, 16).fold<List<int>>([], (a, b) => a..addAll(b));
    if (!String.fromCharCodes(head).startsWith('SQLite format 3')) {
      return importFile(await File(path).readAsBytes(), name);
    }
    // Offline maps can run to gigabytes, so the file is copied, never read
    // into memory. The copy keeps the map working if the original is moved.
    final dest = p.join(await TileStore.mapsDir(), name);
    final copied = !p.equals(dest, path);
    if (copied) await File(path).copy(dest);
    try {
      final sources = await TileStore.describeFile(dest);
      addSources(sources);
      return PackageImport(p.basenameWithoutExtension(name))..maps = sources.length;
    } catch (_) {
      if (copied) await File(dest).delete().catchError((_) => File(dest));
      rethrow;
    }
  }

  /// Brings in a file the user picked: KML or KMZ onto the map, anything
  /// else as a data package. Throws [FormatException] when it is neither.
  Future<PackageImport> importFile(Uint8List bytes, String fileName) async {
    if (!KmlFile.looksLike(bytes, fileName)) {
      return importPackage(bytes, fallbackName: p.basenameWithoutExtension(fileName));
    }
    final kml = KmlFile.read(bytes, fileName: fileName);
    final out = PackageImport(kml.name);
    await _applyKml(kml, fileName, out);
    if (out.mapItems > 0) _saveMarkers();
    if (out.overlays > 0) _saveImageOverlays();
    notifyListeners();
    return out;
  }

  /// Bundles map items into a new package, kept on this device.
  Future<PackageRecord> createPackage(String name, Iterable<String> uids, {String remarks = ''}) async {
    final events = uids.map((u) => markers[u]).whereType<CotEvent>().toList();
    final pkg = DataPackage.ofEvents(name, events, remarks: remarks);
    final zip = pkg.toZip();
    final out = PackageImport(name)..mapItems = events.length;
    final record = PackageRecord(
      id: pkg.uid,
      name: pkg.name,
      fileName: pkg.fileName,
      size: zip.length,
      sha256: DataPackage.sha256Of(zip),
      origin: PackageRecord.created,
      summary: out.summary,
    );
    await (await packageFile(record)).writeAsBytes(zip);
    packages.insert(0, record);
    await _savePackages();
    notifyListeners();
    return record;
  }

  Future<void> deletePackage(PackageRecord r) async {
    packages.removeWhere((x) => x.id == r.id);
    try {
      final f = await packageFile(r);
      if (await f.exists()) await f.delete();
      final dir = await packageFilesDir(r.id);
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
    await _savePackages();
    notifyListeners();
  }

  /// The contacts a package can be sent to through a server: the ones heard
  /// on that server.
  List<CotEvent> contactsOn(String serverId) {
    final name = connections[serverId]?.config.name;
    return contacts.values.where((c) => c.source == CotSource.server && c.sourceName == name).toList()
      ..sort((a, b) => a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));
  }

  /// Uploads a package to a server and offers it to contacts there. Returns
  /// a reason when it could not be sent, or null on success.
  Future<String?> sendPackage(PackageRecord r, String serverId, List<String> contactUids) async {
    if (!canSharePoints || !canShareShapes) return sharingBlockedText;
    final conn = connections[serverId];
    if (conn == null || !conn.isConnected) return 'That server is not connected';
    if (!conn.config.tls) return 'Sending packages needs an encrypted (TLS) server connection';
    final names = contactUids.map((u) => contacts[u]?.callsign).whereType<String>().toSet().toList();
    if (names.isEmpty) return 'Nobody was chosen';
    final String url;
    final Uint8List zip;
    try {
      zip = await (await packageFile(r)).readAsBytes();
      AppLog.add('package', 'sending ${r.fileName} (${zip.length} bytes) through ${conn.config.name} '
          'to ${names.length} contact${names.length == 1 ? '' : 's'}');
      url = await PackageClient.upload(conn.config, r.fileName, zip, settings.uid);
      AppLog.add('package', 'uploaded; recipients fetch it from $url');
    } catch (e) {
      AppLog.add('package', 'upload failed: ${TakHttp.describe(e)}');
      return TakHttp.describe(e);
    }
    final share = FileShare(
      fileName: r.fileName,
      url: url,
      size: zip.length,
      sha256: DataPackage.sha256Of(zip),
      senderUid: settings.uid,
      senderCallsign: settings.callsign,
      name: r.name,
    );
    for (final callsign in names) {
      // One offer each, so each answer can be told apart.
      final ackUid = const Uuid().v4();
      _pendingAcks[ackUid] = (r.id, callsign);
      conn.send(share.toEvent(
          toCallsigns: [callsign], ackUid: ackUid, lat: fix?.latitude ?? 0, lon: fix?.longitude ?? 0));
      r.sentTo[callsign] = 'sent';
    }
    await _savePackages();
    notifyListeners();
    return null;
  }

  // ---- packages without a server ------------------------------------------

  /// Hands packages straight to devices on the same network.
  final PackageHost packageHost = PackageHost();

  /// Contacts a package can be handed to with no server: ones heard on the
  /// local network that say where they take direct traffic.
  List<CotEvent> get directContacts =>
      contacts.values.where((c) => MeshSa.directAddress(c) != null).toList()
        ..sort((a, b) => a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));

  /// The server a contact is heard through, when it is one a package can be
  /// sent through right now.
  TakConnection? packageServerFor(CotEvent contact) => contact.source != CotSource.server
      ? null
      : connections.values
          .where((c) => c.config.tls && c.isConnected && c.config.name == contact.sourceName)
          .firstOrNull;

  Future<void> _startPackageHost() async {
    if (packageHost.running) return;
    HostIdentity? identity;
    try {
      // Made once and kept: generating it takes a few seconds.
      final docs = (await getApplicationDocumentsDirectory()).path;
      final cert = File(p.join(docs, 'certs', 'direct-host.pem'));
      final key = File(p.join(docs, 'certs', 'direct-host.key'));
      if (await cert.exists() && await key.exists()) {
        identity = HostIdentity(await cert.readAsString(), await key.readAsString());
      } else {
        identity = await HostIdentity.generate();
        await cert.parent.create(recursive: true);
        await cert.writeAsString(identity.certPem);
        await key.writeAsString(identity.keyPem);
      }
    } catch (e) {
      AppLog.add('direct', 'no secure port: $e');
    }
    await packageHost.start(identity: identity);
  }

  /// Offers a package straight to contacts on the local network, with no
  /// server: each is told an address on this device and fetches the file
  /// from it. Returns how many were told, who could not be reached, and a
  /// reason when nothing could be sent at all.
  Future<({int sent, List<String> missed, String? problem})> sendPackageDirect(
      PackageRecord r, List<String> contactUids) async {
    ({int sent, List<String> missed, String? problem}) fail(String why) => (sent: 0, missed: const [], problem: why);
    if (!canSharePoints || !canShareShapes) return fail(sharingBlockedText);
    if (!meshSa.running.value) return fail('Turn on Network mesh to send without a server');
    final Uint8List zip;
    try {
      zip = await (await packageFile(r)).readAsBytes();
      await _startPackageHost();
    } catch (e) {
      AppLog.add('direct', 'could not start: $e');
      return fail('This device could not start handing out the file');
    }
    final hash = DataPackage.sha256Of(zip);
    final missed = <String>[];
    var sent = 0;
    for (final uid in contactUids) {
      final c = contacts[uid];
      final to = c == null ? null : MeshSa.directAddress(c);
      if (c == null || to == null) {
        missed.add(c?.displayName ?? uid);
        continue;
      }
      final callsign = c.callsign ?? c.displayName;
      final own = await PackageHost.addressFacing(to.host);
      if (own == null) return fail('This device has no address on the local network');
      final share = FileShare(
        fileName: r.fileName,
        url: packageHost.urlFor(packageHost.offer(zip, r.fileName), own, settings.callsign),
        size: zip.length,
        sha256: hash,
        senderUid: settings.uid,
        senderCallsign: settings.callsign,
        name: r.name,
        peerHosted: true,
        httpsPort: packageHost.httpsPort,
      );
      final ackUid = const Uuid().v4();
      _pendingAcks[ackUid] = (r.id, callsign);
      final told = await meshSa.sendDirect(
          share.toEvent(toCallsigns: [callsign], ackUid: ackUid, lat: fix?.latitude ?? 0, lon: fix?.longitude ?? 0),
          host: to.host,
          port: to.port,
          udp: to.udp);
      AppLog.add('direct', '${told ? 'offered' : 'could not offer'} ${r.fileName} to $callsign at '
          '${to.host}:${to.port} from $own:${packageHost.httpPort}');
      if (told) {
        r.sentTo[callsign] = 'sent';
        sent++;
      } else {
        _pendingAcks.remove(ackUid);
        missed.add(callsign);
      }
    }
    await _savePackages();
    notifyListeners();
    return (
      sent: sent,
      missed: missed,
      problem: sent == 0 ? 'could not reach ${missed.join(', ')} on the local network' : null,
    );
  }

  /// The packages a server holds for everyone. Throws a [TakApiException]
  /// with a reason fit to show.
  Future<List<ServerPackage>> serverPackages(String serverId) async {
    final config = connections[serverId]?.config;
    if (config == null) throw TakApiException('That server is not connected');
    try {
      return await PackageClient.list(config);
    } on TakApiException {
      rethrow;
    } catch (e) {
      throw TakApiException(TakHttp.describe(e));
    }
  }

  /// Fetches a package from a server and brings its contents in.
  Future<PackageImport> pullPackage(String serverId, ServerPackage package) async {
    final config = connections[serverId]?.config;
    if (config == null) throw TakApiException('That server is not connected');
    final Uint8List bytes;
    try {
      bytes = await PackageClient.fetch(config, package.hash);
    } on TakApiException {
      rethrow;
    } catch (e) {
      throw TakApiException(TakHttp.describe(e));
    }
    if (DataPackage.sha256Of(bytes) != package.hash) throw TakApiException('The package arrived damaged');
    return importPackage(bytes, fallbackName: package.name, origin: PackageRecord.server, from: config.name);
  }

  /// Posts a package on a server for everyone there to fetch. Returns a
  /// reason when it could not be posted, or null on success.
  Future<String?> postPackage(PackageRecord r, String serverId) async {
    if (!canSharePoints || !canShareShapes) return sharingBlockedText;
    final conn = connections[serverId];
    if (conn == null) return 'That server is not connected';
    try {
      final zip = await (await packageFile(r)).readAsBytes();
      await PackageClient.upload(conn.config, r.fileName, zip, settings.uid, public: true);
      return null;
    } catch (e) {
      return TakHttp.describe(e);
    }
  }

  void _onFileAck(CotEvent e) {
    final ack = FileShareAck.fromEvent(e);
    final pending = ack == null ? null : _pendingAcks.remove(ack.ackUid);
    if (ack == null || pending == null) return;
    final (id, callsign) = pending;
    final record = packages.where((r) => r.id == id).firstOrNull;
    if (record == null) return;
    record.sentTo[callsign] = ack.success ? 'received' : 'failed${ack.reason.isEmpty ? '' : ': ${ack.reason}'}';
    AppLog.add('package', '$callsign answered about ${record.fileName}: '
        '${ack.success ? 'received' : 'failed'}${ack.reason.isEmpty ? '' : ' (${ack.reason})'}');
    notice.value = ack.success
        ? '$callsign received "${record.name}"'
        : '$callsign could not get "${record.name}"${ack.reason.isEmpty ? '' : ': ${ack.reason}'}';
    _savePackages();
    notifyListeners();
  }

  void _onFileShare(CotEvent e) {
    final share = FileShare.fromEvent(e);
    if (share == null || share.senderUid == settings.uid) return;
    // A package offered to several of us arrives once per route.
    if (!_seenShares.add('${share.senderUid}|${share.ackUid ?? share.sha256}')) return;
    unawaited(_receivePackage(share, e));
  }

  Future<void> _receivePackage(FileShare share, CotEvent e) async {
    final conn = e.source == CotSource.server
        ? connections.values.where((c) => c.config.name == e.sourceName).firstOrNull
        : null;
    void answer(bool success, String reason) {
      final ack = share.ack(
          selfUid: settings.uid, success: success, reason: reason, lat: fix?.latitude ?? 0, lon: fix?.longitude ?? 0);
      if (ack == null) return;
      conn != null ? conn.send(ack) : meshSa.send(ack);
    }

    if (packages.any((r) => r.sha256 == share.sha256)) {
      answer(true, 'File already exists; transfer not needed');
      return;
    }
    if (share.size > maxPackageBytes) {
      answer(false, 'File too large');
      notice.value = '${share.senderCallsign} offered "${share.name}", which is too large to fetch here';
      return;
    }
    final Uint8List bytes;
    try {
      bytes = await PackageClient.download(share, via: conn?.config, receiverCallsign: settings.callsign);
      if (bytes.length != share.size || DataPackage.sha256Of(bytes) != share.sha256) {
        throw TakApiException('it arrived damaged');
      }
    } catch (err) {
      answer(false, 'Unable to download');
      notice.value = 'Could not fetch "${share.name}" from ${share.senderCallsign}: ${TakHttp.describe(err)}';
      return;
    }
    answer(true, 'File transferred successfully');
    try {
      final pkg = DataPackage.read(bytes, fallbackName: share.name);
      final result = await importPackage(bytes,
          fallbackName: share.name,
          origin: PackageRecord.received,
          from: share.senderCallsign,
          // The sender can ask that the package not be kept once it is in.
          keep: pkg.settings['onReceiveDelete']?.toLowerCase() != 'true',
          allowServers: false);
      notice.value = 'Data package "${result.name}" from ${share.senderCallsign}: ${result.summary}';
    } on FormatException {
      // A lone map item is sometimes sent bare, not in a package.
      final single = CotEvent.tryParse(utf8.decode(bytes, allowMalformed: true), source: CotSource.local);
      if (single != null && _adoptPackageItem(single)) {
        _saveMarkers();
        notifyListeners();
        notice.value = '${share.senderCallsign} sent "${single.displayName}"';
      } else {
        notice.value = '${share.senderCallsign} sent "${share.fileName}", which is not a data package';
      }
    }
  }

  // ---- map sources --------------------------------------------------------

  void addSources(List<MapSource> sources) {
    for (final s in sources) {
      customSources.removeWhere((x) => x.id == s.id);
      customSources.add(s);
    }
    settings.customMapSources = MapSource.listToJson(customSources);
  }

  Future<void> removeSource(MapSource s) async {
    customSources.removeWhere((x) => x.id == s.id);
    if (settings.mapSourceId == s.id) settings.mapSourceId = builtInMapSources.first.id;
    settings.overlayIds = settings.overlayIds.where((id) => id != s.id).toList();
    settings.customMapSources = MapSource.listToJson(customSources);
    if (s.isOffline) {
      await tiles.close(s);
      // One file can hold several maps; it goes when the last of them does.
      if (customSources.any((x) => x.filePath == s.filePath)) return;
      try {
        await File(s.filePath!).delete();
      } catch (_) {}
    } else {
      await tiles.clearCache(s);
    }
  }
}
