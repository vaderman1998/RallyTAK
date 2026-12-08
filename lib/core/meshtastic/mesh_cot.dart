import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:xml/xml.dart';

import '../cot/cot_event.dart';

/// Map items (anything that is not a position report or chat) as the
/// Meshtastic ATAK plugin carries them: the CoT XML itself, zlib-compressed.
class MeshCot {
  /// Largest compressed event the plugin will put in a single packet.
  static const int maxSinglePacket = 231;

  /// Refuse to inflate anything beyond this; no map item is this large.
  static const int maxInflated = 256 * 1024;

  /// Detail children that cost airtime and that a receiver can do without.
  static const Set<String> _dropAlways = {
    'precisionlocation',
    'status',
    'archive',
    'takv',
    '__meshtastic',
    // Delivery instructions for a TAK server.
    'marti',
    '__serverdestination',
  };

  /// The event as XML with everything a receiver does not need left out.
  /// [minimal] also drops who created it and, for military symbols (whose
  /// icon follows from the type), the icon.
  static String compactXml(CotEvent e, {bool minimal = false}) {
    String time(DateTime t) => '${t.toUtc().toIso8601String().substring(0, 19)}Z';
    String coord(double v) => double.parse(v.toStringAsFixed(6)).toString();
    String num(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);
    final detail = StringBuffer();
    for (final XmlElement c in e.detail?.childElements ?? const <XmlElement>[]) {
      final name = c.name.local;
      if (_dropAlways.contains(name)) continue;
      if (minimal && !e.isDelete) {
        // The link that names the creator; a shape's other links are its points.
        if (name == 'link' && c.getAttribute('relation') == 'p-p') continue;
        if (name == 'usericon' && e.isAtom) continue;
      }
      if (name == 'remarks' && c.innerText.isEmpty) continue;
      detail.write(c.toXmlString());
    }
    return '<event version="2.0" uid="${CotEvent.escape(e.uid)}" type="${CotEvent.escape(e.type)}"'
        ' time="${time(e.time)}" start="${time(e.start)}" stale="${time(e.stale)}" how="${CotEvent.escape(e.how)}">'
        '<point lat="${coord(e.lat)}" lon="${coord(e.lon)}" hae="${num(e.hae)}" ce="${num(e.ce)}" le="${num(e.le)}"/>'
        '<detail>$detail</detail></event>';
  }

  static Uint8List compress(String xml) => Uint8List.fromList(ZLibCodec(level: 9).encode(utf8.encode(xml)));

  /// Undoes [compress]. Also takes headerless deflate and plain XML, which
  /// other senders may use. Returns null when it is none of those.
  static String? inflate(List<int> data) {
    final bytes = _inflate(data, raw: false) ??
        (data.isNotEmpty && data.first == 0x3C ? data : null) ??
        _inflate(data, raw: true);
    if (bytes == null) return null;
    final text = utf8.decode(bytes, allowMalformed: true);
    return text.trimLeft().startsWith('<') ? text : null;
  }

  static List<int>? _inflate(List<int> data, {required bool raw}) {
    final out = _CappedSink(maxInflated);
    try {
      ZLibDecoder(raw: raw).startChunkedConversion(out)
        ..add(data)
        ..close();
    } catch (_) {
      return null;
    }
    final bytes = out.bytes.takeBytes();
    return bytes.isEmpty ? null : bytes;
  }

  /// Reads a received payload as a CoT event, or null when it is not one.
  static CotEvent? decode(List<int> data, {String? sourceName}) {
    final xml = inflate(data);
    return xml == null ? null : CotEvent.tryParse(xml, source: CotSource.meshtastic, sourceName: sourceName);
  }
}

class _CappedSink implements Sink<List<int>> {
  _CappedSink(this.limit);
  final int limit;
  final BytesBuilder bytes = BytesBuilder(copy: false);

  @override
  void add(List<int> chunk) {
    if (bytes.length + chunk.length > limit) throw const FormatException('too large');
    bytes.add(chunk);
  }

  @override
  void close() {}
}
