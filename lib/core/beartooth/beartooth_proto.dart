import 'dart:convert';
import 'dart:io' show zlib;
import 'dart:typed_data';

import '../chat_groups.dart';
import '../cot/cot_builders.dart';
import '../cot/cot_event.dart';
import '../proto/wire.dart';

/// `Message.MessageType` values.
class BtType {
  static const int ack = 0;
  static const int text = 1;
  static const int geo = 2;
  static const int cot = 3;
  static const int loc = 5;
  static const int settings = 7;
  static const int file = 8;
  static const int resend = 9;
  static const int fileRequest = 10;
  static const int groupInvite = 11;
  static const int ext = 12;
  static const int gatewayInfo = 13;
  static const int voice = 14;
  static const int tlsPing = 15;
  static const int breadcrumbSettings = 16;
  static const int breadcrumbResponse = 17;
}

/// The compact form of a CoT event (`Message.cot`).
class BtCot {
  BtCot({this.callsign = '', this.type = '', List<int>? coords, this.eventUid = ''})
      : coords = Uint8List.fromList(coords ?? const []);

  final String callsign;
  final String type;

  /// Packed coordinates. Their layout is not confirmed; see [BtMessage.unpack].
  final Uint8List coords;
  final String eventUid;
}

/// One Beartooth `Message`. Only the parts this app sends or reads are
/// modelled; voice, files, gateway and radio settings are left alone.
class BtMessage {
  BtMessage({
    this.senderName = '',
    this.messageId = '',
    this.senderUid = '',
    this.targetUid = '',
    this.type = BtType.ack,
    this.text = '',
    List<int>? geo,
    List<int>? loc,
    List<int>? alt,
    List<int>? cotEvent,
    this.cot,
    this.count = 0,
    this.flag = 0,
    this.resendId = '',
  })  : geo = Uint8List.fromList(geo ?? const []),
        loc = Uint8List.fromList(loc ?? const []),
        alt = Uint8List.fromList(alt ?? const []),
        cotEvent = Uint8List.fromList(cotEvent ?? const []);

  final String senderName;
  final String messageId;
  final String senderUid;

  /// What the Beartooth app puts in [targetUid] for a message to everyone.
  static const String everyone = 'btr-broadcast';

  /// Who it is for: a person's id, or [everyone].
  final String targetUid;
  final int type;

  /// The words of a chat message. A position carries "team,role" here, and a
  /// dropped pin two comma-separated values the app leaves as "null".
  final String text;

  /// A dropped pin's latitude then longitude, laid out like [loc].
  final Uint8List geo;

  bool get toEveryone => targetUid.isEmpty || targetUid == everyone;

  /// Latitude then longitude, each a big-endian 64-bit float.
  final Uint8List loc;

  /// Height above the ellipsoid in metres, a big-endian 64-bit float.
  final Uint8List alt;

  /// A CoT event as ATAK's Beartooth plugin sends it: the XML, zlib
  /// compressed, cut into pieces of up to 160 bytes. Each piece is its own
  /// message with [count] running from 1 and a [messageId] ending in "-N",
  /// N being the number of pieces. (Seen 2026-12-07.)
  final Uint8List cotEvent;
  final BtCot? cot;

  /// Fragment number and start/end marker, for payloads split over several
  /// messages.
  final int count;
  final int flag;

  /// Id of the message a RESEND asks for again.
  final String resendId;

  /// Big-endian 64-bit floats, back to back.
  static Uint8List pack(List<double> values) {
    final d = ByteData(values.length * 8);
    for (var i = 0; i < values.length; i++) {
      d.setFloat64(i * 8, values[i], Endian.big);
    }
    return d.buffer.asUint8List();
  }

  /// Reads back-to-back big-endian 64-bit floats, or null if [bytes] is not
  /// a whole number of them.
  static List<double>? unpack(List<int> bytes) {
    if (bytes.isEmpty || bytes.length % 8 != 0) return null;
    final d = ByteData.sublistView(Uint8List.fromList(bytes));
    return [for (var i = 0; i < bytes.length; i += 8) d.getFloat64(i, Endian.big)];
  }

  Uint8List toBytes() {
    final w = ProtoWriter()
      ..string(1, senderName)
      ..string(2, messageId)
      ..string(3, senderUid)
      ..string(4, targetUid)
      ..varint(5, type)
      ..string(6, text)
      ..bytes(7, geo)
      ..bytes(8, cotEvent);
    final c = cot;
    if (c != null) {
      w.message(
          9,
          ProtoWriter()
            ..string(1, c.callsign)
            ..string(2, c.type)
            ..bytes(4, c.coords)
            ..string(5, c.eventUid));
    }
    w
      ..bytes(11, loc)
      ..bytes(12, alt)
      ..varint(16, count)
      ..varint(17, flag);
    if (resendId.isNotEmpty) w.message(18, ProtoWriter()..string(1, resendId));
    return w.toBytes();
  }

  /// The message as it goes to the radio, for every radio to hear.
  Uint8List toFrame({int frameId = 1}) => BtFrame.broadcast(toBytes(), frameId: frameId);

  static BtMessage decode(List<int> data) {
    var senderName = '', messageId = '', senderUid = '', targetUid = '', text = '', resendId = '';
    var type = 0, count = 0, flag = 0;
    Uint8List? geo, loc, alt, cotEvent;
    BtCot? cot;
    for (final f in ProtoReader(data).fields) {
      switch ((f.number, f.wireType)) {
        case (1, 2):
          senderName = f.string;
        case (2, 2):
          messageId = f.string;
        case (3, 2):
          senderUid = f.string;
        case (4, 2):
          targetUid = f.string;
        case (5, 0):
          type = f.intValue;
        case (6, 2):
          text = f.string;
        case (7, 2):
          geo = f.bytesValue;
        case (8, 2):
          cotEvent = f.bytesValue;
        case (9, 2):
          var callsign = '', cotType = '', eventUid = '';
          Uint8List? coords;
          for (final c in f.message.fields) {
            if (c.wireType != 2) continue;
            if (c.number == 1) callsign = c.string;
            if (c.number == 2) cotType = c.string;
            if (c.number == 4) coords = c.bytesValue;
            if (c.number == 5) eventUid = c.string;
          }
          cot = BtCot(callsign: callsign, type: cotType, coords: coords, eventUid: eventUid);
        case (11, 2):
          loc = f.bytesValue;
        case (12, 2):
          alt = f.bytesValue;
        case (16, 0):
          count = f.int32;
        case (17, 0):
          flag = f.intValue;
        case (18, 2):
          for (final r in f.message.fields) {
            if (r.number == 1 && r.wireType == 2) resendId = r.string;
          }
      }
    }
    return BtMessage(
      senderName: senderName,
      messageId: messageId,
      senderUid: senderUid,
      targetUid: targetUid,
      type: type,
      text: text,
      geo: geo,
      loc: loc,
      alt: alt,
      cotEvent: cotEvent,
      cot: cot,
      count: count,
      flag: flag,
      resendId: resendId,
    );
  }
}

/// The radio speaks the XBee serial protocol to the phone: every message
/// travels inside a frame of `7E`, a two-byte length, the frame's contents and
/// a checksum, with four byte values escaped wherever they occur after the
/// `7E`. (Seen on a Beartooth MkII, 2026-12-07.)
class BtFrame {
  /// A packet heard over the air: sender's radio address, then the message.
  static const int received = 0x90;

  /// A packet for the radio to send.
  static const int transmit = 0x10;

  /// The radio's report on a packet it was asked to send.
  static const int transmitStatus = 0x8B;

  static const int _start = 0x7E;
  static const int _escape = 0x7D;
  static bool _needsEscape(int b) => b == 0x7E || b == 0x7D || b == 0x11 || b == 0x13;

  /// Wraps frame [contents] (starting with the frame type) for the link.
  static Uint8List wrap(List<int> contents) {
    var sum = 0;
    for (final b in contents) {
      sum = (sum + b) & 0xFF;
    }
    final plain = [contents.length >> 8, contents.length & 0xFF, ...contents, 0xFF - sum];
    final out = <int>[_start];
    for (final b in plain) {
      if (_needsEscape(b)) {
        out
          ..add(_escape)
          ..add(b ^ 0x20);
      } else {
        out.add(b);
      }
    }
    return Uint8List.fromList(out);
  }

  /// A request to broadcast [message] to every radio on the network.
  /// [frameId] (1 to 255) comes back in the radio's status report.
  static Uint8List broadcast(List<int> message, {int frameId = 1}) => wrap([
        transmit,
        frameId & 0xFF,
        0, 0, 0, 0, 0, 0, 0xFF, 0xFF, // every radio
        0xFF, 0xFE,
        0, // as many hops as the network allows
        0,
        ...message,
      ]);

  /// The message inside a [received] frame, or null for any other frame.
  static Uint8List? message(Uint8List contents) =>
      contents.length > 12 && contents[0] == received ? Uint8List.sublistView(contents, 12) : null;

  /// The sending radio's address in a [received] frame, as hex.
  static String radioAddress(Uint8List contents) =>
      contents.sublist(1, 9).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

/// Cuts the radio's byte stream back into frames. Bluetooth delivers it in
/// arbitrary pieces.
class BtFramer {
  /// The radio's packets are a few hundred bytes at most; a longer "length"
  /// means the stream has been misread.
  static const int maxFrame = 2048;

  /// A frame left half-arrived for this long is given up on.
  static const Duration stall = Duration(seconds: 10);

  final List<int> _buf = [];
  DateTime _last = DateTime.fromMillisecondsSinceEpoch(0);

  /// Frames dropped for a bad checksum or length.
  int damaged = 0;

  /// Adds [chunk] and returns the contents of the frames it completed, each
  /// starting with its frame type.
  List<Uint8List> add(List<int> chunk, {DateTime? now}) {
    final t = now ?? DateTime.now();
    if (_buf.isNotEmpty && t.difference(_last) > stall) _buf.clear();
    _last = t;
    _buf.addAll(chunk);
    final out = <Uint8List>[];
    while (true) {
      final start = _buf.indexOf(BtFrame._start);
      if (start < 0) {
        _buf.clear();
        break;
      }
      if (start > 0) _buf.removeRange(0, start);
      // Undo the escaping as far as the bytes go.
      final plain = <int>[];
      var i = 1;
      int? need;
      var restart = -1;
      while (i < _buf.length) {
        var b = _buf[i];
        if (b == BtFrame._start) {
          // Never inside a frame: this one was cut short.
          restart = i;
          break;
        }
        if (b == BtFrame._escape) {
          if (i + 1 >= _buf.length) break;
          b = _buf[++i] ^ 0x20;
        }
        i++;
        plain.add(b);
        if (plain.length == 2) {
          final length = (plain[0] << 8) | plain[1];
          if (length == 0 || length > maxFrame) {
            restart = i;
            break;
          }
          need = length + 3;
        }
        if (need != null && plain.length == need) break;
      }
      if (restart >= 0) {
        damaged++;
        _buf.removeRange(0, restart);
        continue;
      }
      if (need == null || plain.length < need) break;
      var sum = 0;
      for (var k = 2; k < plain.length; k++) {
        sum = (sum + plain[k]) & 0xFF;
      }
      if (sum == 0xFF) {
        out.add(Uint8List.fromList(plain.sublist(2, plain.length - 1)));
      } else {
        damaged++;
      }
      _buf.removeRange(0, i);
    }
    return out;
  }

  void reset() => _buf.clear();
}

/// Turns Beartooth messages into CoT events and back.
class BeartoothCodec {
  /// The id a sender goes by as a TAK contact.
  static String? uidOf(BtMessage m) {
    if (m.senderUid.isNotEmpty) return m.senderUid;
    return m.senderName.isEmpty ? null : 'BEARTOOTH-${m.senderName}';
  }

  static bool _valid(double lat, double lon) =>
      lat.isFinite && lon.isFinite && lat.abs() <= 90 && lon.abs() <= 180 && !(lat == 0 && lon == 0);

  /// A position report as a map contact.
  static CotEvent? positionEvent(BtMessage m) {
    final uid = uidOf(m);
    final at = BtMessage.unpack(m.loc);
    if (uid == null || at == null || at.length < 2 || !_valid(at[0], at[1])) return null;
    final h = BtMessage.unpack(m.alt);
    final (team, role) = _teamRole(m.text);
    return _contact(uid, m.senderName.isEmpty ? uid : m.senderName, at[0], at[1],
        h != null && h[0].isFinite ? h[0] : null,
        team: team, role: role);
  }

  /// "Blue,Team Member" as a position carries it.
  static (String, String) _teamRole(String text) {
    final cut = text.indexOf(',');
    final team = (cut < 0 ? text : text.substring(0, cut)).trim();
    final role = cut < 0 ? '' : text.substring(cut + 1).trim();
    bool real(String v) => v.isNotEmpty && v != 'null';
    return (real(team) ? team : 'Cyan', real(role) ? role : 'Team Member');
  }

  /// A dropped pin as a marker. The same pin sent again moves the marker.
  static CotEvent? pinEvent(BtMessage m) {
    final at = BtMessage.unpack(m.geo);
    if (at == null || at.length < 2 || !_valid(at[0], at[1]) || m.messageId.isEmpty) return null;
    final h = BtMessage.unpack(m.alt);
    final sender = uidOf(m);
    final who = m.senderName.isEmpty ? (sender ?? 'Beartooth') : m.senderName;
    final parts = m.text.split(',');
    bool real(String v) => v.trim().isNotEmpty && v.trim() != 'null';
    final name = real(parts.first) ? parts.first.trim() : 'Pin from $who';
    final remarks = parts.length > 1 && real(parts[1]) ? parts.sublist(1).join(',').trim() : '';
    final now = DateTime.now().toUtc();
    final d = StringBuffer('<contact callsign="${CotEvent.escape(name)}"/>');
    if (remarks.isNotEmpty) d.write('<remarks>${CotEvent.escape(remarks)}</remarks>');
    if (sender != null) {
      d.write('<link uid="${CotEvent.escape(sender)}" type="a-f-G-U-C"'
          ' parent_callsign="${CotEvent.escape(m.senderName)}" relation="p-p"/>');
    }
    return CotEvent(
      uid: 'BEARTOOTH-${m.messageId}',
      type: 'b-m-p-s-m',
      how: 'h-g-i-g-o',
      lat: at[0],
      lon: at[1],
      hae: h != null && h[0].isFinite ? h[0] : CotEvent.unknownValue,
      time: now,
      start: now,
      stale: now.add(const Duration(days: 1)),
      detailXml: d.toString(),
      source: CotSource.beartooth,
      sourceName: m.senderName,
    );
  }

  static CotEvent _contact(String uid, String name, double lat, double lon, double? hae,
      {String team = 'Cyan', String role = 'Team Member'}) {
    final now = DateTime.now().toUtc();
    final callsign = CotEvent.escape(name);
    return CotEvent(
      uid: uid,
      type: 'a-f-G-U-C',
      how: 'm-g',
      lat: lat,
      lon: lon,
      hae: hae ?? CotEvent.unknownValue,
      time: now,
      start: now,
      // Radio reports are infrequent; keep them current for a while.
      stale: now.add(const Duration(minutes: 10)),
      detailXml: '<contact callsign="$callsign" endpoint="*:-1:stcp"/><uid Droid="$callsign"/>'
          '<__group name="${CotEvent.escape(team)}" role="${CotEvent.escape(role)}"/>'
          '<precisionlocation altsrc="GPS" geopointsrc="GPS"/>',
      source: CotSource.beartooth,
      sourceName: name,
    );
  }

  /// A text message as chat, or null when it is for somebody else.
  static CotEvent? chatEvent(BtMessage m, {required String selfUid}) {
    final uid = uidOf(m);
    if (uid == null || m.text.isEmpty) return null;
    final everyone = m.toEveryone || m.targetUid.toLowerCase().contains('all chat');
    if (!everyone && m.targetUid != selfUid) return null;
    final e = buildChat(
      senderUid: uid,
      senderCallsign: m.senderName.isEmpty ? uid : m.senderName,
      text: m.text,
      messageId: m.messageId.isEmpty ? null : m.messageId,
      toUid: everyone ? allChatRooms : selfUid,
      parent: rootContactGroup,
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
      source: CotSource.beartooth,
      sourceName: m.senderName,
    );
  }

  /// How many pieces a message id of the form "...-N" announces, or 0.
  static int piecesOf(String messageId) {
    final cut = messageId.lastIndexOf('-');
    return cut < 0 ? 0 : (int.tryParse(messageId.substring(cut + 1)) ?? 0);
  }

  /// A whole event from its reassembled bytes: compressed XML, or plain.
  static CotEvent? wholeEvent(List<int> bytes, {String? sourceName}) {
    var raw = bytes;
    try {
      raw = zlib.decode(bytes);
    } catch (_) {}
    if (raw.isEmpty) return null;
    return CotEvent.tryParse(utf8.decode(raw, allowMalformed: true),
        source: CotSource.beartooth, sourceName: sourceName);
  }

  /// The most one radio packet carries, as seen from the Beartooth plugin.
  static const int maxMessage = 249;

  /// [e] as the pieces that carry a whole CoT event. [id] names the set.
  static List<BtMessage> eventPieces(CotEvent e, {required String uid, required String id}) {
    final data = zlib.encode(utf8.encode(e.toXml()));
    BtMessage piece(String messageId, int count, List<int> part) => BtMessage(
        messageId: messageId, senderUid: uid, targetUid: BtMessage.everyone, type: BtType.cot, cotEvent: part, count: count);
    // Room left once the ids are in; a longer id of ours leaves less than ATAK's 160.
    final room = maxMessage - piece('$id-999', 999, const []).toBytes().length - 3;
    final size = room.clamp(32, 160);
    final n = (data.length / size).ceil();
    return [
      for (var i = 0; i < n; i++)
        piece('$id-$n', i + 1, data.sublist(i * size, (i + 1) * size > data.length ? data.length : (i + 1) * size)),
    ];
  }

  /// A shared map item. The compact form gives a name, a type and a place;
  /// a whole event is used when it turns out to be CoT XML.
  static CotEvent? cotEvent(BtMessage m) {
    if (m.cotEvent.isNotEmpty && m.cotEvent.first == 0x3C) {
      final e = CotEvent.tryParse(utf8.decode(m.cotEvent, allowMalformed: true),
          source: CotSource.beartooth, sourceName: m.senderName);
      if (e != null) return e;
    }
    final c = m.cot;
    if (c == null) return null;
    final at = BtMessage.unpack(c.coords);
    if (at == null || at.length < 2 || !_valid(at[0], at[1])) return null;
    final hae = at.length > 2 && at[2].isFinite ? at[2] : null;
    final sender = uidOf(m);
    final uid = c.eventUid.isNotEmpty ? c.eventUid : (m.messageId.isEmpty ? null : 'BEARTOOTH-${m.messageId}');
    if (uid == null) return null;
    final name = c.callsign.isEmpty ? uid : c.callsign;
    // Somebody's own position, sent as CoT.
    if (uid == sender) return _contact(uid, name, at[0], at[1], hae);
    final type = c.type.isEmpty ? 'a-u-G' : c.type;
    if (!(type.startsWith('a-') || type.startsWith('b-m-p'))) return null;
    final now = DateTime.now().toUtc();
    final d = StringBuffer('<contact callsign="${CotEvent.escape(name)}"/>');
    if (sender != null) {
      d.write('<link uid="${CotEvent.escape(sender)}" type="a-f-G-U-C"'
          ' parent_callsign="${CotEvent.escape(m.senderName)}" relation="p-p"/>');
    }
    return CotEvent(
      uid: uid,
      type: type,
      how: 'h-g-i-g-o',
      lat: at[0],
      lon: at[1],
      hae: hae ?? CotEvent.unknownValue,
      ce: at.length > 3 && at[3].isFinite ? at[3] : CotEvent.unknownValue,
      le: at.length > 4 && at[4].isFinite ? at[4] : CotEvent.unknownValue,
      time: now,
      start: now,
      stale: now.add(const Duration(days: 1)),
      detailXml: d.toString(),
      source: CotSource.beartooth,
      sourceName: m.senderName,
    );
  }

  static BtMessage position({
    required String uid,
    required String callsign,
    required String messageId,
    required double lat,
    required double lon,
    double? hae,
    String team = 'Cyan',
    String role = 'Team Member',
  }) =>
      BtMessage(
        senderName: callsign,
        senderUid: uid,
        messageId: messageId,
        targetUid: BtMessage.everyone,
        type: BtType.loc,
        text: '$team,$role',
        loc: BtMessage.pack([lat, lon]),
        alt: hae == null ? null : BtMessage.pack([hae]),
      );

  /// A chat message. [toUid] empty sends it to everyone.
  static BtMessage chat({
    required String uid,
    required String callsign,
    required String messageId,
    required String text,
    String toUid = '',
  }) =>
      BtMessage(
          senderName: callsign,
          senderUid: uid,
          messageId: messageId,
          targetUid: toUid.isEmpty ? BtMessage.everyone : toUid,
          type: BtType.text,
          text: text);

  /// A point on the map as the Beartooth app's dropped pin: a name and a
  /// place. Its id follows the point's, so sending it again moves the pin.
  static BtMessage pin(CotEvent e, {required String uid, required String callsign}) {
    final id = e.uid.replaceAll('-', '');
    return BtMessage(
      senderName: callsign,
      senderUid: uid,
      messageId: id.length > 40 ? id.substring(id.length - 32) : id,
      targetUid: BtMessage.everyone,
      type: BtType.geo,
      text: '${e.displayName.replaceAll(',', ' ')},null',
      geo: BtMessage.pack([e.lat, e.lon]),
      alt: e.hasAltitude ? BtMessage.pack([e.hae]) : null,
    );
  }

  /// A point on the map in the compact form: its name, type and place.
  static BtMessage marker(CotEvent e, {required String uid, required String callsign, required String messageId}) =>
      BtMessage(
        senderName: callsign,
        senderUid: uid,
        messageId: messageId,
        targetUid: BtMessage.everyone,
        type: BtType.cot,
        cot: BtCot(
          callsign: e.displayName,
          type: e.type,
          coords: BtMessage.pack([e.lat, e.lon, e.hasAltitude ? e.hae : 0]),
          eventUid: e.uid,
        ),
      );

  static BtMessage ack({required String uid, required String callsign, required String messageId, required String to}) =>
      BtMessage(senderName: callsign, senderUid: uid, messageId: messageId, targetUid: to, type: BtType.ack);
}
