import 'dart:convert';
import 'dart:typed_data';

import '../chat_groups.dart';
import '../cot/cot_builders.dart';
import '../cot/cot_event.dart';
import '../proto/wire.dart';
import 'unishox2.dart';

/// Meshtastic `TAKPacket` (ATAK_PLUGIN port 72): the compact form TAK position
/// reports and GeoChat take on LoRa, compatible with the official Meshtastic
/// ATAK plugin.
///
/// The radio firmware Unishox2-compresses the text fields of packets it gets
/// from the phone and decompresses packets from the mesh before handing them
/// over, so we always send uncompressed. Compressed packets can still reach
/// us (the original alongside the firmware's decompressed copy), so decoding
/// handles both.
class TakPacket {
  static const _teams = [
    'Unspecified',
    'White',
    'Yellow',
    'Orange',
    'Magenta',
    'Red',
    'Maroon',
    'Purple',
    'Dark Blue',
    'Blue',
    'Cyan',
    'Teal',
    'Green',
    'Dark Green',
    'Brown',
  ];
  static const _roles = [
    'Unspecified',
    'Team Member',
    'Team Lead',
    'HQ',
    'Sniper',
    'Medic',
    'Forward Observer',
    'RTO',
    'K9',
  ];

  // nanopb buffer sizes in the firmware, minus the terminator.
  static const int maxCallsign = 119;
  static const int maxMessage = 199;

  static int _enumIndex(List<String> names, String? value) {
    if (value == null) return 0;
    final v = value.toLowerCase().replaceAll('_', ' ');
    final i = names.indexWhere((n) => n.toLowerCase() == v);
    return i < 0 ? 0 : i;
  }

  static String _clip(String s, int maxBytes) {
    var out = s;
    while (utf8.encode(out).length > maxBytes && out.isNotEmpty) {
      out = out.substring(0, out.length - 1);
    }
    return out;
  }

  static ProtoWriter _header(CotEvent? e, {required String uid, required String callsign, String? team, String? role, int? battery}) {
    final w = ProtoWriter()
      ..message(
          2,
          ProtoWriter()
            ..string(1, _clip(callsign, maxCallsign))
            ..string(2, _clip(uid, maxCallsign)));
    final t = _enumIndex(_teams, team);
    final r = _enumIndex(_roles, role);
    if (t != 0 || r != 0) {
      w.message(
          3,
          ProtoWriter()
            ..varint(1, r)
            ..varint(2, t));
    }
    if (battery != null && battery > 0) w.message(4, ProtoWriter()..varint(1, battery.clamp(0, 100)));
    return w;
  }

  /// Encodes a position report or chat message. Returns null for event types
  /// the TAKPacket format cannot carry.
  static Uint8List? encode(CotEvent e, {required String selfUid, required String selfCallsign}) {
    if (e.isChat) {
      final msg = parseChat(e, selfUid: selfUid);
      if (msg == null) return null;
      final chat = ProtoWriter()..string(1, _clip(msg.text, maxMessage));
      if (msg.isGroup) {
        chat.string(2, allChatRooms);
      } else {
        chat
          ..string(2, _clip(msg.conversationId, maxCallsign))
          ..string(3, _clip(msg.conversationName, maxCallsign));
      }
      // Chat carries its message id after the sender's uid.
      final w = _header(e, uid: '$selfUid|${msg.id}', callsign: selfCallsign)..message(6, chat);
      return w.toBytes();
    }
    if (e.isAtom && e.isSelfReported) {
      final pli = ProtoWriter()
        ..sfixed32(1, (e.lat * 1e7).round(), force: true)
        ..sfixed32(2, (e.lon * 1e7).round(), force: true)
        ..varint(3, e.hasAltitude ? e.hae.round() & 0xFFFFFFFF : 0)
        ..varint(4, (e.speed ?? 0).round().clamp(0, 0x7FFFFFFF))
        ..varint(5, (e.course ?? 0).round().clamp(0, 360));
      final w = _header(e,
          uid: e.uid, callsign: e.callsign ?? selfCallsign, team: e.team, role: e.role, battery: e.battery)
        ..message(5, pli);
      return w.toBytes();
    }
    return null;
  }

  static String _text(ProtoField f, bool compressed) {
    final raw = f.bytesValue;
    if (raw.isEmpty) return '';
    // Unishox2 output always starts with a set bit; plain ASCII never does.
    if (compressed && raw[0] & 0x80 != 0) {
      final s = Unishox2.decompress(raw);
      if (s.isNotEmpty) return s;
    }
    return utf8.decode(raw, allowMalformed: true);
  }

  /// Decodes a TAKPacket from mesh node [fromNode] into a CoT event.
  /// [roomFor] says what kind of room a chat destination is, or null when it
  /// is not a room we are in; chat for other rooms and people is dropped.
  static CotEvent? decode(List<int> data,
      {required int fromNode, required String selfUid, ChatKind? Function(String id)? roomFor}) {
    var compressed = false;
    final fields = ProtoReader(data).fields.toList();
    for (final f in fields) {
      if (f.number == 1) compressed = f.boolean;
    }

    var callsign = '';
    var uid = '';
    String? team, role;
    int? battery;
    ProtoReader? pli;
    ProtoReader? chat;
    for (final f in fields) {
      if (f.wireType != 2) continue;
      switch (f.number) {
        case 2:
          for (final c in f.message.fields) {
            if (c.wireType != 2) continue;
            if (c.number == 1) callsign = _text(c, compressed);
            if (c.number == 2) uid = _text(c, compressed);
          }
        case 3:
          for (final g in f.message.fields) {
            if (g.number == 1 && g.intValue > 0 && g.intValue < _roles.length) role = _roles[g.intValue];
            if (g.number == 2 && g.intValue > 0 && g.intValue < _teams.length) team = _teams[g.intValue];
          }
        case 4:
          for (final s in f.message.fields) {
            if (s.number == 1) battery = s.intValue;
          }
        case 5:
          pli = f.message;
        case 6:
          chat = f.message;
      }
    }
    String? messageId;
    final bar = uid.indexOf('|');
    if (bar >= 0) {
      if (bar < uid.length - 1) messageId = uid.substring(bar + 1);
      uid = uid.substring(0, bar);
    }
    final hex = fromNode.toRadixString(16).padLeft(8, '0').toUpperCase();
    if (uid.isEmpty) uid = 'MESHTASTIC-$hex';
    if (callsign.isEmpty) callsign = uid;
    final source = '!${hex.toLowerCase()}';

    if (pli != null) {
      int? latI, lonI;
      var alt = 0, speed = 0, course = 0;
      for (final p in pli.fields) {
        switch (p.number) {
          case 1:
            latI = p.sfixed32;
          case 2:
            lonI = p.sfixed32;
          case 3:
            alt = p.int32;
          case 4:
            speed = p.intValue;
          case 5:
            course = p.intValue;
        }
      }
      if (latI == null || lonI == null) return null;
      final now = DateTime.now().toUtc();
      final d = StringBuffer()
        ..write('<contact callsign="${CotEvent.escape(callsign)}" endpoint="*:-1:stcp"/>')
        ..write('<uid Droid="${CotEvent.escape(callsign)}"/>')
        ..write('<__group name="${team ?? 'Cyan'}" role="${role ?? 'Team Member'}"/>')
        ..write('<precisionlocation altsrc="GPS" geopointsrc="GPS"/>')
        ..write('<track course="$course" speed="$speed"/>');
      if (battery != null) d.write('<status battery="$battery"/>');
      return CotEvent(
        uid: uid,
        type: 'a-f-G-U-C',
        how: 'm-g',
        lat: latI / 1e7,
        lon: lonI / 1e7,
        hae: alt == 0 ? CotEvent.unknownValue : alt.toDouble(),
        time: now,
        start: now,
        // LoRa reports are infrequent; keep them current for a while.
        stale: now.add(const Duration(minutes: 10)),
        detailXml: d.toString(),
        source: CotSource.meshtastic,
        sourceName: source,
      );
    }

    if (chat != null) {
      var message = '';
      String? to, toCallsign;
      for (final c in chat.fields) {
        if (c.wireType != 2) continue;
        if (c.number == 1) message = _text(c, compressed);
        if (c.number == 2) to = _text(c, compressed);
        if (c.number == 3) toCallsign = _text(c, compressed);
      }
      if (message.isEmpty) return null;
      final isGroup = to == null || to.isEmpty || to.toLowerCase().contains('all chat');
      final kind = isGroup || to == selfUid ? null : roomFor?.call(to);
      // Messages for other people and other rooms are not ours to show.
      if (!isGroup && to != selfUid && kind == null) return null;
      // ATAK's delivered/read receipts travel as chat text.
      if (message.startsWith('ACK:D:') || message.startsWith('ACK:R:')) return null;
      final e = buildChat(
        senderUid: uid,
        senderCallsign: callsign,
        text: message,
        messageId: messageId,
        toUid: isGroup ? allChatRooms : to,
        toCallsign: isGroup ? null : (toCallsign == null || toCallsign.isEmpty ? to : toCallsign),
        parent: switch (kind) {
          ChatKind.team => teamGroupsParent,
          ChatKind.group => userGroupsParent,
          _ => rootContactGroup,
        },
        memberUids: kind == null ? null : [selfUid],
      );
      return CotEvent(
        uid: e.uid,
        type: e.type,
        how: e.how,
        lat: 0,
        lon: 0,
        time: e.time,
        start: e.start,
        stale: e.stale,
        detailXml: e.detailXml,
        source: CotSource.meshtastic,
        sourceName: source,
      );
    }
    return null;
  }
}
