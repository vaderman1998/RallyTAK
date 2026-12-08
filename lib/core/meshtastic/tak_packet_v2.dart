import 'dart:typed_data';

import '../cot/cot_event.dart';
import '../proto/wire.dart';

/// Markers as OmniTAK carries them over Meshtastic: one packet holding a
/// flag byte and an uncompressed `TAKPacketV2` protobuf. The flag values that
/// mean "compressed with the shared dictionary" are not handled.
class TakPacketV2 {
  static const int flagUncompressed = 0xFF;

  /// The size OmniTAK keeps its packets under.
  static const int maxBytes = 225;

  // Marker kinds.
  static const int _kindSpot = 1, _kindWaypoint = 2, _kindCheckpoint = 3;
  static const int _kindSymbol = 5, _kindSpotMap = 6, _kindCustomIcon = 7;

  static int _kind(String type, String? iconset) {
    final icon = iconset?.toUpperCase() ?? '';
    if (icon.contains('2525')) return _kindSymbol;
    if (icon.contains('SPOTMAP')) return _kindSpotMap;
    if (icon.contains('.PNG')) return _kindCustomIcon;
    if (type.startsWith('b-m-p-w')) return _kindWaypoint;
    if (type.startsWith('b-m-p-c')) return _kindCheckpoint;
    return _kindSpot;
  }

  /// Encodes a marker. Remarks are left out when they would not fit; returns
  /// null when it is too big even then.
  static Uint8List? encode(CotEvent e, {bool withRemarks = true}) {
    final marker = ProtoWriter()..varint(1, _kind(e.type, e.iconsetPath));
    final argb = e.colorArgb;
    if (argb != null) marker.fixed32(3, argb, force: true);
    marker
      ..boolean(4, true)
      ..string(8, e.iconsetPath);
    final remarks = e.remarks ?? '';
    final stale = e.stale.difference(DateTime.now().toUtc()).inSeconds.clamp(60, 0xFFFFFFFF);
    final body = ProtoWriter()
      ..string(3, e.callsign)
      ..sfixed32(6, (e.lat * 1e7).round(), force: true)
      ..sfixed32(7, (e.lon * 1e7).round(), force: true)
      ..sint32(8, e.hasAltitude ? e.hae.round() : 0)
      ..string(14, e.uid)
      ..varint(16, stale)
      ..string(23, e.type)
      ..string(24, withRemarks ? remarks : '')
      ..message(35, marker);
    final bytes = body.toBytes();
    if (bytes.length + 1 > maxBytes) {
      return withRemarks && remarks.isNotEmpty ? encode(e, withRemarks: false) : null;
    }
    return Uint8List.fromList([flagUncompressed, ...bytes]);
  }

  /// Reads a marker packet, or returns null when it is not one we can read.
  static CotEvent? decode(List<int> data, {String? sourceName}) {
    if (data.length < 2 || data[0] != flagUncompressed) return null;
    var callsign = '', uid = '', type = '';
    String? remarks, iconset;
    int? argb;
    var latI = 0, lonI = 0, alt = 0, staleSec = 0;
    for (final f in ProtoReader(data.sublist(1)).fields) {
      switch ((f.number, f.wireType)) {
        case (3, 2):
          callsign = f.string;
        case (6, 5):
          latI = f.sfixed32;
        case (7, 5):
          lonI = f.sfixed32;
        case (8, 0):
          alt = f.sint32;
        case (14, 2):
          uid = f.string;
        case (16, 0):
          staleSec = f.intValue;
        case (23, 2):
          type = f.string;
        case (24, 2):
          remarks = f.string;
        case (35, 2):
          for (final m in f.message.fields) {
            if (m.number == 3 && m.wireType == 5) argb = m.sfixed32;
            if (m.number == 8 && m.wireType == 2) iconset = m.string;
          }
      }
    }
    final lat = latI / 1e7, lon = lonI / 1e7;
    if (uid.isEmpty || lat.abs() > 90 || lon.abs() > 180) return null;
    final d = StringBuffer('<contact callsign="${CotEvent.escape(callsign.isEmpty ? uid : callsign)}"/>');
    if (iconset != null && iconset.isNotEmpty) d.write('<usericon iconsetpath="${CotEvent.escape(iconset)}"/>');
    if (argb != null) d.write('<color argb="$argb"/>');
    d.write('<remarks>${CotEvent.escape(remarks ?? '')}</remarks>');
    final now = DateTime.now().toUtc();
    return CotEvent(
      uid: uid,
      type: type.isEmpty ? 'a-u-G' : type,
      how: 'h-g-i-g-o',
      lat: lat,
      lon: lon,
      hae: alt == 0 ? CotEvent.unknownValue : alt.toDouble(),
      time: now,
      start: now,
      // Without a lifetime the marker is kept for a day.
      stale: now.add(Duration(seconds: staleSec > 0 ? staleSec : 86400)),
      detailXml: d.toString(),
      source: CotSource.meshtastic,
      sourceName: sourceName,
    );
  }
}
