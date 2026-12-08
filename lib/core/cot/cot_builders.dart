import 'package:uuid/uuid.dart';
import 'package:xml/xml.dart';

import '../chat_groups.dart';
import '../settings.dart' show teamColors, teamRoles;
import 'cot_event.dart';

const String allChatRooms = 'All Chat Rooms';

/// App identity reported in `<takv>`.
const String takvPlatform = 'RallyTAK';
const String takvVersion = '0.20.2';

String _e(String s) => CotEvent.escape(s);

/// Our own position report (PLI / self SA), matching what ATAK emits.
CotEvent buildSelfSa({
  required String uid,
  required String callsign,
  required String team,
  required String role,
  required double lat,
  required double lon,
  double? hae,
  double? accuracyM,
  double? altAccuracyM,
  double? speedMps,
  double? courseDeg,
  int? battery,
  required int staleSec,
  String device = '',
  String os = '',
  bool gpsDerived = true,
  // Where peers can reach us directly; the default means "via server only".
  String endpoint = '*:-1:stcp',
}) {
  final now = DateTime.now().toUtc();
  final d = StringBuffer()
    ..write('<takv device="${_e(device)}" platform="$takvPlatform" os="${_e(os)}" version="$takvVersion"/>')
    ..write('<contact callsign="${_e(callsign)}" endpoint="${_e(endpoint)}"/>')
    ..write('<uid Droid="${_e(callsign)}"/>')
    ..write(gpsDerived
        ? '<precisionlocation altsrc="GPS" geopointsrc="GPS"/>'
        : '<precisionlocation altsrc="???" geopointsrc="USER"/>')
    ..write('<__group name="${_e(team)}" role="${_e(role)}"/>');
  if (battery != null) d.write('<status battery="$battery"/>');
  d.write('<track course="${(courseDeg ?? 0).toStringAsFixed(2)}" speed="${(speedMps ?? 0).toStringAsFixed(2)}"/>');
  return CotEvent(
    uid: uid,
    type: 'a-f-G-U-C',
    how: gpsDerived ? 'm-g' : 'h-e',
    lat: lat,
    lon: lon,
    hae: hae ?? CotEvent.unknownValue,
    ce: accuracyM ?? CotEvent.unknownValue,
    le: altAccuracyM ?? CotEvent.unknownValue,
    time: now,
    start: now,
    stale: now.add(Duration(seconds: staleSec)),
    detailXml: d.toString(),
  );
}

/// Keepalive sent to TAK servers on an idle stream.
CotEvent buildPing(String selfUid) {
  final now = DateTime.now().toUtc();
  return CotEvent(
    uid: '$selfUid-ping',
    type: 't-x-c-t',
    how: 'm-g',
    lat: 0,
    lon: 0,
    hae: 0,
    time: now,
    start: now,
    stale: now.add(const Duration(seconds: 10)),
  );
}

/// GeoChat message.
///
/// - Everyone: leave [toUid] as [allChatRooms].
/// - One person: [toUid] is their UID and [toCallsign] their callsign.
/// - A team room, role room or created group: [toUid] is the room id,
///   [toCallsign] its name, [parent] the kind of room, and [memberUids] the
///   members other than the sender. [destCallsigns] are the members a TAK
///   server should deliver to.
CotEvent buildChat({
  required String senderUid,
  required String senderCallsign,
  required String text,
  String toUid = allChatRooms,
  String? toCallsign,
  double lat = 0,
  double lon = 0,
  String? messageId,
  String parent = rootContactGroup,
  bool groupOwner = false,
  List<String>? memberUids,
  List<String>? destCallsigns,
  String? hierarchyXml,
  String? deleteChild,
}) {
  final now = DateTime.now().toUtc();
  final ts = CotEvent.formatTime(now);
  final id = messageId ?? const Uuid().v4();
  final isEveryone = toUid == allChatRooms;
  final isRoom = memberUids != null;
  final chatroom = isEveryone ? allChatRooms : (toCallsign ?? toUid);
  final d = StringBuffer()
    ..write('<__chat parent="${_e(parent)}" groupOwner="$groupOwner" messageId="$id"')
    ..write(' chatroom="${_e(chatroom)}" id="${_e(toUid)}" senderCallsign="${_e(senderCallsign)}"');
  if (deleteChild != null) d.write(' deleteChild="${_e(deleteChild)}"');
  d.write('><chatgrp uid0="${_e(senderUid)}"');
  final others = memberUids ?? [toUid];
  for (var n = 0; n < others.length; n++) {
    d.write(' uid${n + 1}="${_e(others[n])}"');
  }
  d
    ..write(' id="${_e(toUid)}"/>')
    ..write(hierarchyXml ?? '')
    ..write('</__chat>')
    ..write('<link uid="${_e(senderUid)}" type="a-f-G-U-C" relation="p-p"/>')
    // "to" names a single recipient, so rooms do not carry it.
    ..write('<remarks source="BAO.F.ATAK.${_e(senderUid)}"${isRoom ? '' : ' to="${_e(toUid)}"'} time="$ts">')
    ..write('${_e(text)}</remarks>');
  final dests = destCallsigns ?? (isEveryone || isRoom ? const <String>[] : [toCallsign ?? toUid]);
  if (dests.isNotEmpty) {
    d.write('<marti>');
    for (final c in dests) {
      d.write('<dest callsign="${_e(c)}"/>');
    }
    d.write('</marti>');
  }
  return CotEvent(
    uid: 'GeoChat.$senderUid.$toUid.$id',
    type: 'b-t-f',
    how: 'h-g-i-g-o',
    lat: lat,
    lon: lon,
    time: now,
    start: now,
    stale: now.add(const Duration(days: 1)),
    detailXml: d.toString(),
  );
}

/// A user-placed point. [affiliation] is one of f/h/n/u; pass a full [type]
/// to override (for example `b-m-p-s-m` for a spot marker).
CotEvent buildMarker({
  String? uid,
  required String name,
  required double lat,
  required double lon,
  String affiliation = 'u',
  String? type,
  String? remarks,
  int? colorArgb,
  required String creatorUid,
  required String creatorCallsign,
  // Placed points stay on the map until deleted, as in ATAK (one year).
  Duration stale = const Duration(days: 365),
}) {
  final now = DateTime.now().toUtc();
  final t = type ?? 'a-$affiliation-G';
  final d = StringBuffer()
    ..write('<contact callsign="${_e(name)}"/>')
    ..write('<precisionlocation altsrc="???" geopointsrc="USER"/>')
    ..write('<status readiness="true"/>')
    ..write('<archive/>')
    ..write('<link uid="${_e(creatorUid)}" production_time="${CotEvent.formatTime(now)}" type="a-f-G-U-C"')
    ..write(' parent_callsign="${_e(creatorCallsign)}" relation="p-p"/>');
  if (t == 'b-m-p-s-m') {
    final argb = colorArgb ?? -65536;
    d
      ..write('<usericon iconsetpath="COT_MAPPING_SPOTMAP/b-m-p-s-m/$argb"/>')
      ..write('<color argb="$argb"/>');
  } else {
    d.write('<usericon iconsetpath="COT_MAPPING_2525B/a-$affiliation/$t"/>');
    if (colorArgb != null) d.write('<color argb="$colorArgb"/>');
  }
  d.write('<remarks>${_e(remarks ?? '')}</remarks>');
  return CotEvent(
    uid: uid ?? const Uuid().v4(),
    type: t,
    how: 'h-g-i-g-o',
    lat: lat,
    lon: lon,
    time: now,
    start: now,
    stale: now.add(stale),
    detailXml: d.toString(),
  );
}

/// Tells other clients to remove [targetUid] from their maps.
CotEvent buildDelete({required String targetUid, required String targetType}) {
  final now = DateTime.now().toUtc();
  return CotEvent(
    uid: targetUid,
    type: 't-x-d-d',
    how: 'm-g',
    lat: 0,
    lon: 0,
    time: now,
    start: now,
    stale: now.add(const Duration(seconds: 20)),
    detailXml: '<link uid="${_e(targetUid)}" relation="p-p" type="${_e(targetType)}"/><__forcedelete/>',
  );
}

/// What kind of conversation a chat message belongs to.
enum ChatKind { everyone, direct, team, role, group }

/// A parsed GeoChat message.
class ChatMessage {
  ChatMessage({
    required this.id,
    required this.conversationId,
    required this.conversationName,
    required this.senderUid,
    required this.senderCallsign,
    required this.text,
    required this.time,
    required this.mine,
    this.via = CotSource.server,
    this.kind = ChatKind.direct,
    this.groupOwner = false,
    this.deleteChild,
    this.hierarchyMembers,
    this.listedUids = const [],
  });

  final String id;

  /// [allChatRooms] for everyone, the room id for a team room, role room or
  /// created group, otherwise the other party's UID.
  final String conversationId;
  final String conversationName;
  final String senderUid;
  final String senderCallsign;
  final String text;
  final DateTime time;
  final bool mine;
  final CotSource via;
  final ChatKind kind;

  /// The sender created the group, so their member list is the whole truth.
  final bool groupOwner;

  /// Id of a created group the sender has deleted.
  final String? deleteChild;

  /// Everyone the message says is in the group (UID to callsign, including
  /// the sender and possibly us), when it carried a member list.
  final Map<String, String>? hierarchyMembers;

  /// UIDs the message was addressed to, plus the sender.
  final List<String> listedUids;

  bool get isGroup => conversationId == allChatRooms;

  /// The fields worth keeping between runs. Group bookkeeping is not: it has
  /// been applied by the time a message is stored.
  Map<String, dynamic> toJson() => {
        'id': id,
        'conv': conversationId,
        'name': conversationName,
        'from': senderUid,
        'callsign': senderCallsign,
        'text': text,
        'time': time.millisecondsSinceEpoch,
        'mine': mine,
        'via': via.name,
        'kind': kind.name,
      };

  /// Returns null for an entry that cannot be read.
  static ChatMessage? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['id'], conv = j['conv'], from = j['from'], text = j['text'], time = j['time'];
    if (id is! String || conv is! String || from is! String || text is! String || time is! int) return null;
    return ChatMessage(
      id: id,
      conversationId: conv,
      conversationName: j['name'] as String? ?? conv,
      senderUid: from,
      senderCallsign: j['callsign'] as String? ?? from,
      text: text,
      time: DateTime.fromMillisecondsSinceEpoch(time, isUtc: true),
      mine: j['mine'] == true,
      via: CotSource.values.asNameMap()[j['via']] ?? CotSource.server,
      kind: ChatKind.values.asNameMap()[j['kind']] ?? ChatKind.direct,
    );
  }
}

bool _isGroupRoom(String? room) {
  if (room == null) return true;
  final r = room.toLowerCase();
  return r.contains('all chat') || r == 'broadcast' || r == 'all streaming' || r == 'streaming';
}

bool isTeamRoom(String id) => teamColors.containsKey(id);
bool isRoleRoom(String id) => id != 'Team Member' && teamRoles.contains(id);

Map<String, String>? _hierarchyMembers(XmlElement? hierarchy, String groupId) {
  if (hierarchy == null) return null;
  for (final g in hierarchy.descendantElements) {
    if (g.name.local != 'group' || g.getAttribute('uid') != groupId) continue;
    return {
      for (final c in g.descendantElements)
        if (c.name.local == 'contact' && c.getAttribute('uid') != null)
          c.getAttribute('uid')!: c.getAttribute('name') ?? c.getAttribute('uid')!
    };
  }
  return null;
}

/// Extracts a chat message from a `b-t-f` event, or null if it is not one we
/// can show: no text, or a conversation between other people. [knownGroup]
/// says whether an id is a created group we already have.
ChatMessage? parseChat(CotEvent e, {required String selfUid, bool Function(String id)? knownGroup}) {
  if (!e.isChat) return null;
  final chat = e.child('__chat') ?? e.child('_chat');
  final grp = chat?.getElement('chatgrp');
  final text = e.remarks;
  if (text == null || text.isEmpty) return null;

  final uidParts = e.uid.split('.');
  final senderUid = grp?.getAttribute('uid0') ??
      e.attr('link', 'uid') ??
      (uidParts.length >= 2 && uidParts.first == 'GeoChat' ? uidParts[1] : e.uid);
  final senderCallsign = chat?.getAttribute('senderCallsign') ?? senderUid;
  final room = chat?.getAttribute('chatroom') ?? chat?.getAttribute('id');
  final id = chat?.getAttribute('id') ?? grp?.getAttribute('id');
  final mine = senderUid == selfUid;
  final parent = chat?.getAttribute('parent');
  final deleteChild = chat?.getAttribute('deleteChild');
  final hierarchy = chat?.getElement('hierarchy');
  final listed = <String>[
    for (final a in grp?.attributes ?? const <XmlAttribute>[])
      if (a.name.local.startsWith('uid')) a.value
  ];

  String convId;
  String convName;
  var kind = ChatKind.direct;
  Map<String, String>? members;
  if (deleteChild != null) {
    // Addressed to the parent of the deleted group; the id that matters is
    // the group's.
    convId = deleteChild;
    convName = room ?? deleteChild;
    kind = ChatKind.group;
  } else if (_isGroupRoom(room) || (id != null && _isGroupRoom(id))) {
    convId = allChatRooms;
    convName = allChatRooms;
    kind = ChatKind.everyone;
  } else if (id != null && id != selfUid && (parent == teamGroupsParent || isTeamRoom(id))) {
    convId = id;
    convName = room ?? id;
    kind = ChatKind.team;
  } else if (id != null && id != selfUid && isRoleRoom(id)) {
    convId = id;
    convName = room ?? id;
    kind = ChatKind.role;
  } else if (id != null &&
      id != selfUid &&
      (hierarchy != null ||
          (parent != null && parent != rootContactGroup) ||
          listed.length > 2 ||
          (knownGroup?.call(id) ?? false))) {
    convId = id;
    convName = room ?? id;
    kind = ChatKind.group;
    members = _hierarchyMembers(hierarchy, id);
  } else if (mine) {
    convId = id ?? grp?.getAttribute('uid1') ?? room!;
    convName = room!;
  } else if (id == null || id == selfUid) {
    // A direct message to us: the conversation is with the sender.
    convId = senderUid;
    convName = senderCallsign;
  } else if (listed.contains(selfUid)) {
    // Addressed to us under some other id: a group that carried no details.
    convId = id;
    convName = room ?? id;
    kind = ChatKind.group;
  } else {
    return null; // somebody else's direct message
  }

  final msgId = chat?.getAttribute('messageId') ?? (uidParts.length >= 4 ? uidParts.last : e.uid);
  return ChatMessage(
    id: msgId,
    conversationId: convId,
    conversationName: convName,
    senderUid: senderUid,
    senderCallsign: senderCallsign,
    text: text,
    time: e.time,
    mine: mine,
    via: e.source,
    kind: kind,
    groupOwner: chat?.getAttribute('groupOwner') == 'true',
    deleteChild: deleteChild,
    hierarchyMembers: members,
    listedUids: listed,
  );
}
