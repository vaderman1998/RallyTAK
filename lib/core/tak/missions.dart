import 'dart:convert';
import 'dart:typed_data';

import 'package:xml/xml.dart';

import '../cot/cot_event.dart';
import '../settings.dart';
import 'tak_http.dart';

String? _str(Object? v) => v is String && v.isNotEmpty ? v : null;
double? _num(Object? v) => v is num ? v.toDouble() : (v is String ? double.tryParse(v) : null);

DateTime? _time(Object? v) {
  if (v is int) return DateTime.fromMillisecondsSinceEpoch(v, isUtc: true);
  if (v is String) return DateTime.tryParse(v)?.toUtc();
  return null;
}

/// A map item that belongs to a mission, as the mission lists it. The full
/// item (a CoT event) is fetched separately.
class MissionItem {
  MissionItem({required this.uid, this.type, this.callsign, this.lat, this.lon, this.creatorUid, this.time});

  final String uid;
  final String? type;
  final String? callsign;
  final double? lat;
  final double? lon;
  final String? creatorUid;
  final DateTime? time;

  String get name => callsign ?? uid;

  static MissionItem? fromJson(Object? j) {
    if (j is! Map) return null;
    final uid = _str(j['data']);
    if (uid == null) return null;
    final d = j['details'];
    final loc = d is Map ? d['location'] : null;
    return MissionItem(
      uid: uid,
      type: d is Map ? _str(d['type']) : null,
      callsign: d is Map ? (_str(d['callsign']) ?? _str(d['title']) ?? _str(d['name'])) : null,
      lat: loc is Map ? _num(loc['lat']) : null,
      lon: loc is Map ? _num(loc['lon']) : null,
      creatorUid: _str(j['creatorUid']),
      time: _time(j['timestamp']),
    );
  }
}

/// A file attached to a mission.
class MissionFile {
  MissionFile({required this.hash, required this.name, this.size, this.mimeType, this.submitter, this.time});

  final String hash;
  final String name;
  final int? size;
  final String? mimeType;
  final String? submitter;
  final DateTime? time;

  static MissionFile? fromJson(Object? j) {
    if (j is! Map) return null;
    final d = j['data'] is Map ? j['data'] as Map : j;
    final hash = _str(d['hash']);
    if (hash == null) return null;
    final size = d['size'];
    return MissionFile(
      hash: hash,
      name: _str(d['name']) ?? _str(d['filename']) ?? hash,
      size: size is int ? size : (size is String ? int.tryParse(size) : null),
      mimeType: _str(d['mimeType']),
      submitter: _str(d['submitter']) ?? _str(d['creatorUid']) ?? _str(j['creatorUid']),
      time: _time(d['submissionTime']) ?? _time(j['timestamp']),
    );
  }
}

/// One entry in a mission's log: a dated note written by a subscriber.
class MissionLogEntry {
  MissionLogEntry({
    required this.id,
    required this.content,
    this.creatorUid,
    this.dtg,
    this.entryUid,
    this.keywords = const [],
    this.contentHashes = const [],
  });

  /// The server's id for the entry, needed to change or delete it.
  final String id;
  final String content;
  final String? creatorUid;

  /// When the entry says it happened (set by its author).
  final DateTime? dtg;
  final String? entryUid;
  final List<String> keywords;
  final List<String> contentHashes;

  static MissionLogEntry? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['id'];
    if (id == null) return null;
    return MissionLogEntry(
      id: '$id',
      content: j['content'] is String ? j['content'] as String : '',
      creatorUid: _str(j['creatorUid']),
      dtg: _time(j['dtg']) ?? _time(j['created']) ?? _time(j['servertime']),
      entryUid: _str(j['entryUid']),
      keywords: (j['keywords'] as List? ?? const []).whereType<String>().toList(),
      contentHashes: (j['contentHashes'] as List? ?? const []).whereType<String>().toList(),
    );
  }

  /// Body for creating ([id] null) or updating a log entry.
  static Map<String, Object?> requestBody({
    String? id,
    required String mission,
    required String content,
    required String creatorUid,
    required DateTime dtg,
    required String entryUid,
    List<String> keywords = const [],
    List<String> contentHashes = const [],
  }) =>
      {
        'id': ?id,
        'content': content,
        'creatorUid': creatorUid,
        'entryUid': entryUid,
        'dtg': dtg.toUtc().toIso8601String(),
        'missionNames': [mission],
        'keywords': keywords,
        'contentHashes': contentHashes,
      };
}

/// One entry in a mission's history.
class MissionChange {
  MissionChange({required this.type, this.what, this.creatorUid, this.time});

  /// `ADD_CONTENT`, `REMOVE_CONTENT`, `CREATE_MISSION`, ...
  final String type;

  /// Name of the item or file concerned, when the server said.
  final String? what;
  final String? creatorUid;
  final DateTime? time;

  String get summary => switch (type) {
        'ADD_CONTENT' => 'Added ${what ?? 'an item'}',
        'REMOVE_CONTENT' => 'Removed ${what ?? 'an item'}',
        'CREATE_MISSION' => 'Mission created',
        'DELETE_MISSION' => 'Mission deleted',
        'CREATE_DATA_FEED' => 'Data feed added',
        'DELETE_DATA_FEED' => 'Data feed removed',
        _ => type,
      };

  static MissionChange? fromJson(Object? j) {
    if (j is! Map) return null;
    final type = _str(j['type']);
    if (type == null) return null;
    final details = j['details'];
    final resource = j['contentResource'];
    return MissionChange(
      type: type,
      what: (details is Map ? (_str(details['callsign']) ?? _str(details['title'])) : null) ??
          (resource is Map ? (_str(resource['name']) ?? _str(resource['filename'])) : null) ??
          _str(j['contentUid']),
      creatorUid: _str(j['creatorUid']),
      time: _time(j['timestamp']) ?? _time(j['serverTime']),
    );
  }
}

/// A Data Sync mission on a TAK Server.
class Mission {
  Mission({
    required this.name,
    this.guid,
    this.description = '',
    this.creatorUid,
    this.createTime,
    this.passwordProtected = false,
    this.tool = 'public',
    this.keywords = const [],
    this.items = const [],
    this.files = const [],
    this.logs = const [],
    this.token,
  });

  final String name;
  final String? guid;
  final String description;
  final String? creatorUid;
  final DateTime? createTime;
  final bool passwordProtected;
  final String tool;
  final List<String> keywords;
  final List<MissionItem> items;
  final List<MissionFile> files;

  /// Log entries, newest first. Only present when asked for.
  final List<MissionLogEntry> logs;

  /// Only present in the answer to creating a mission.
  final String? token;

  static Mission? fromJson(Object? j) {
    if (j is! Map) return null;
    final name = _str(j['name']);
    if (name == null) return null;
    return Mission(
      name: name,
      guid: _str(j['guid']),
      description: _str(j['description']) ?? '',
      creatorUid: _str(j['creatorUid']),
      createTime: _time(j['createTime']),
      passwordProtected: j['passwordProtected'] == true,
      tool: _str(j['tool']) ?? 'public',
      keywords: (j['keywords'] as List? ?? const []).whereType<String>().toList(),
      items: (j['uids'] as List? ?? const []).map(MissionItem.fromJson).whereType<MissionItem>().toList(),
      files: (j['contents'] as List? ?? const []).map(MissionFile.fromJson).whereType<MissionFile>().toList(),
      logs: (j['logs'] as List? ?? const []).map(MissionLogEntry.fromJson).whereType<MissionLogEntry>().toList()
        ..sort((a, b) => (b.dtg ?? DateTime(0)).compareTo(a.dtg ?? DateTime(0))),
      token: _str(j['token']),
    );
  }

  /// Parses an answer whose `data` is a list of missions (or one mission).
  static List<Mission> listFromResponse(Object? j) {
    final data = j is Map ? j['data'] : j;
    final list = data is List ? data : [data];
    return list.map(Mission.fromJson).whereType<Mission>().toList();
  }
}

/// Our subscription to a mission: the token the server issued for it and
/// what it lets us do. Kept between runs.
class MissionSubscription {
  MissionSubscription({required this.name, this.token, this.role = 'MISSION_SUBSCRIBER', List<String>? permissions})
      : permissions = permissions ?? const [];

  final String name;
  final String? token;

  /// `MISSION_OWNER`, `MISSION_SUBSCRIBER` or `MISSION_READONLY_SUBSCRIBER`.
  final String role;
  final List<String> permissions;

  bool get isOwner => role == 'MISSION_OWNER';

  /// The server lists permissions; older ones only name the role.
  bool get canWrite =>
      permissions.isEmpty ? role != 'MISSION_READONLY_SUBSCRIBER' : permissions.contains('MISSION_WRITE');

  String get roleLabel => switch (role) {
        'MISSION_OWNER' => 'Owner',
        'MISSION_READONLY_SUBSCRIBER' => 'Read only',
        _ => 'Subscriber',
      };

  Map<String, dynamic> toJson() => {'name': name, 'token': token, 'role': role, 'permissions': permissions};

  factory MissionSubscription.fromJson(Map<String, dynamic> j) => MissionSubscription(
        name: j['name'] as String,
        token: j['token'] as String?,
        role: j['role'] as String? ?? 'MISSION_SUBSCRIBER',
        permissions: (j['permissions'] as List? ?? const []).whereType<String>().toList(),
      );

  /// Reads the answer to a subscribe request (or a created mission's
  /// `ownerRole`/`token`).
  static MissionSubscription fromResponse(String name, Object? j, {String? fallbackToken}) {
    final data = j is Map && j['data'] is Map ? j['data'] as Map : (j is Map ? j : const {});
    final role = data['role'] ?? data['ownerRole'];
    return MissionSubscription(
      name: name,
      token: _str(data['token']) ?? fallbackToken,
      role: role is Map ? (_str(role['type']) ?? 'MISSION_SUBSCRIBER') : 'MISSION_SUBSCRIBER',
      permissions: role is Map ? (role['permissions'] as List? ?? const []).whereType<String>().toList() : null,
    );
  }

  /// Stored form: server id to its subscriptions.
  static Map<String, Map<String, MissionSubscription>> storeFromJson(String raw) {
    final out = <String, Map<String, MissionSubscription>>{};
    try {
      (jsonDecode(raw) as Map).forEach((server, list) {
        out['$server'] = {
          for (final s in (list as List).map((e) => MissionSubscription.fromJson(e as Map<String, dynamic>))) s.name: s
        };
      });
    } catch (_) {
      // Nothing stored, or unreadable: start with no subscriptions.
    }
    return out;
  }

  static String storeToJson(Map<String, Map<String, MissionSubscription>> store) => jsonEncode({
        for (final e in store.entries)
          if (e.value.isNotEmpty) e.key: e.value.values.map((s) => s.toJson()).toList()
      });
}

/// What a mission notice on the streaming connection says.
class MissionNotice {
  MissionNotice({required this.mission, required this.cotType, this.token, this.role});

  final String mission;

  /// `t-x-m-c` content changed, `t-x-m-n` created, `t-x-m-d` deleted,
  /// `t-x-m-i` we were invited, `t-x-m-r` our role changed, and others.
  final String cotType;
  final String? token;
  final String? role;

  bool get isDelete => cotType == 't-x-m-d';
  bool get isInvite => cotType == 't-x-m-i';
  bool get isCreate => cotType == 't-x-m-n';

  static MissionNotice? fromEvent(CotEvent e) {
    if (!e.type.startsWith('t-x-m-')) return null;
    final m = e.child('mission');
    final name = m?.getAttribute('name');
    if (m == null || name == null || name.isEmpty) return null;
    return MissionNotice(
      mission: name,
      cotType: e.type,
      token: _str(m.getAttribute('token')),
      role: _str(m.getElement('role')?.getAttribute('type')),
    );
  }
}

/// The Data Sync (mission) part of a TAK Server's HTTPS API.
class MissionClient {
  static const _base = '/Marti/api/missions';

  static String _path(String mission, [String rest = '']) => '$_base/${Uri.encodeComponent(mission)}$rest';

  static String _reason(TakResponse r, String doing) => switch (r.status) {
        401 || 403 => 'The server did not allow this ($doing). You may not have permission, or the password is wrong.',
        404 => 'The server could not find that ($doing)',
        409 => 'That already exists on the server',
        _ => 'The server answered with error ${r.status} ($doing)',
      };

  /// Sends a mission call. The mission's token goes in the header newer
  /// servers read; if that is refused, the header older servers read is
  /// tried once.
  static Future<TakResponse> _call(
    ServerConfig c,
    String method,
    String path, {
    Map<String, dynamic>? query,
    String? token,
    Object? jsonBody,
    List<int>? body,
    String? contentType,
    required String doing,
    Duration? within,
  }) async {
    final uri = TakHttp.uri(c, path, query);
    final bytes = body ?? (jsonBody == null ? null : utf8.encode(jsonEncode(jsonBody)));
    Future<TakResponse> go(Map<String, String> headers) =>
        TakHttp.send(c, method, uri, body: bytes, contentType: contentType, headers: headers, within: within);
    var res = await go({if (token != null) 'MissionAuthorization': 'Bearer $token'});
    if (token != null && (res.status == 401 || res.status == 403)) {
      res = await go({'Authorization': 'Bearer $token'});
    }
    if (res.status < 200 || res.status >= 300) throw TakApiException(_reason(res, doing), status: res.status);
    return res;
  }

  /// Missions this device's account may see, including protected ones.
  static Future<List<Mission>> list(ServerConfig c) async {
    final res = await _call(c, 'GET', _base,
        query: {'passwordProtected': 'true', 'defaultRole': 'true'}, doing: 'listing missions');
    return Mission.listFromResponse(res.json)..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  static Future<Mission> get(ServerConfig c, String name, {String? token}) async {
    final res =
        await _call(c, 'GET', _path(name), query: {'logs': 'true'}, token: token, doing: 'reading the mission');
    final list = Mission.listFromResponse(res.json);
    if (list.isEmpty) throw TakApiException('The server did not send the mission');
    return list.first;
  }

  static Future<MissionSubscription> subscribe(ServerConfig c, String name, String clientUid,
      {String? password}) async {
    final res = await _call(c, 'PUT', _path(name, '/subscription'),
        query: {'uid': clientUid, if (password != null && password.isNotEmpty) 'password': password},
        doing: 'subscribing');
    return MissionSubscription.fromResponse(name, res.json);
  }

  static Future<void> unsubscribe(ServerConfig c, String name, String clientUid, {String? token}) =>
      // Without disconnectOnly=false the server keeps the subscription and
      // only stops sending to this connection.
      _call(c, 'DELETE', _path(name, '/subscription'),
          query: {'uid': clientUid, 'disconnectOnly': 'false'}, token: token, doing: 'unsubscribing');

  /// The current version of every map item in the mission.
  static Future<List<CotEvent>> cot(ServerConfig c, String name, {String? token, String? sourceName}) async {
    final res = await _call(c, 'GET', _path(name, '/cot'), token: token, doing: 'reading the mission\'s map items');
    return parseEvents(res.text, sourceName: sourceName);
  }

  /// Parses an XML document holding any number of `<event>` elements.
  static List<CotEvent> parseEvents(String xml, {String? sourceName}) {
    if (xml.trim().isEmpty) return [];
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(xml);
    } catch (_) {
      return [];
    }
    final root = doc.rootElement;
    final events = root.name.local == 'event' ? [root] : root.descendantElements.where((e) => e.name.local == 'event');
    return [
      for (final e in events) ?CotEvent.tryParse(e.toXmlString(), source: CotSource.server, sourceName: sourceName)
    ];
  }

  static Future<List<MissionChange>> changes(ServerConfig c, String name, {String? token}) async {
    final res = await _call(c, 'GET', _path(name, '/changes'),
        query: {'squashed': 'false'}, token: token, doing: 'reading the mission\'s history');
    final j = res.json;
    final data = j is Map ? j['data'] : j;
    return (data is List ? data : const []).map(MissionChange.fromJson).whereType<MissionChange>().toList();
  }

  /// Attaches already-uploaded files (by hash) or known map items (by UID).
  static Future<void> addContents(ServerConfig c, String name, String creatorUid,
          {List<String> hashes = const [], List<String> uids = const [], String? token}) =>
      _call(c, 'PUT', _path(name, '/contents'),
          query: {'creatorUid': creatorUid},
          token: token,
          jsonBody: {if (hashes.isNotEmpty) 'hashes': hashes, if (uids.isNotEmpty) 'uids': uids},
          doing: 'adding to the mission');

  static Future<void> removeContent(ServerConfig c, String name, String creatorUid,
          {String? uid, String? hash, String? token}) =>
      _call(c, 'DELETE', _path(name, '/contents'),
          query: {'uid': ?uid, 'hash': ?hash, 'creatorUid': creatorUid},
          token: token,
          doing: 'removing from the mission');

  static const _logs = '$_base/logs/entries';

  /// Adds a log entry, or changes one when [id] is given.
  static Future<void> saveLog(
    ServerConfig c,
    String mission,
    String creatorUid, {
    String? id,
    required String content,
    required DateTime dtg,
    required String entryUid,
    List<String> keywords = const [],
    List<String> contentHashes = const [],
    String? token,
  }) =>
      _call(c, id == null ? 'POST' : 'PUT', _logs,
          token: token,
          jsonBody: MissionLogEntry.requestBody(
            id: id,
            mission: mission,
            content: content,
            creatorUid: creatorUid,
            dtg: dtg,
            entryUid: entryUid,
            keywords: keywords,
            contentHashes: contentHashes,
          ),
          doing: id == null ? 'adding the log entry' : 'changing the log entry');

  static Future<void> deleteLog(ServerConfig c, String id, {String? token}) =>
      _call(c, 'DELETE', '$_logs/${Uri.encodeComponent(id)}', token: token, doing: 'deleting the log entry');

  /// Creates a mission. The creator becomes its owner.
  static Future<MissionSubscription> create(ServerConfig c, String name, String creatorUid,
      {String description = '', String? password}) async {
    final query = {
      'creatorUid': creatorUid,
      'description': description,
      'tool': 'public',
      if (password != null && password.isNotEmpty) 'password': password,
    };
    TakResponse res;
    try {
      res = await _call(c, 'PUT', _path(name), query: query, doing: 'creating the mission');
    } on TakApiException catch (e) {
      // Newer servers create with POST and refuse PUT.
      if (e.status != 405) rethrow;
      res = await _call(c, 'POST', _path(name), query: query, doing: 'creating the mission');
    }
    final created = Mission.listFromResponse(res.json).firstOrNull;
    final j = res.json;
    final data = j is Map ? j['data'] : null;
    final first = data is List && data.isNotEmpty ? data.first : data;
    final sub = MissionSubscription.fromResponse(name, first, fallbackToken: created?.token);
    return MissionSubscription(name: name, token: sub.token, role: 'MISSION_OWNER', permissions: sub.permissions);
  }

  static Future<void> delete(ServerConfig c, String name, String creatorUid, {String? token}) =>
      _call(c, 'DELETE', _path(name), query: {'creatorUid': creatorUid}, token: token, doing: 'deleting the mission');

  /// Stores a file on the server and returns its hash, ready to attach.
  static Future<String> upload(ServerConfig c, String fileName, Uint8List bytes, String creatorUid,
      {String? mimeType}) async {
    final res = await _call(c, 'POST', '/Marti/sync/upload',
        query: {'name': fileName, 'creatorUid': creatorUid},
        body: bytes,
        contentType: mimeType ?? 'application/octet-stream',
        doing: 'uploading the file',
        within: const Duration(minutes: 5));
    Object? j = res.json;
    if (j is String) {
      try {
        j = jsonDecode(j);
      } catch (_) {}
    }
    final hash = j is Map ? (_str(j['Hash']) ?? _str(j['hash'])) : null;
    if (hash == null) throw TakApiException('The server stored the file but did not say where');
    return hash;
  }

  static Future<Uint8List> download(ServerConfig c, String hash) async {
    final res = await _call(c, 'GET', '/Marti/sync/content',
        query: {'hash': hash}, doing: 'downloading the file', within: const Duration(minutes: 5));
    return res.bytes;
  }
}
