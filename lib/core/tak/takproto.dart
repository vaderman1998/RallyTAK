import 'dart:convert';
import 'dart:typed_data';

import 'package:xml/xml.dart';

import '../cot/cot_event.dart';
import '../proto/wire.dart';

/// TAK Protocol version 1: CoT events carried as protobuf `TakMessage`s.
///
/// Field numbers follow the published takproto definitions
/// (takmessage/cotevent/detail/contact/group/precisionlocation/status/takv/track).
class TakProto {
  static const int magic = 0xBF;
  static const int version = 1;

  // Attributes each typed detail message can represent. An element is only
  // lifted out of xmlDetail when it carries nothing beyond these, because the
  // protocol requires whole elements to be converted or left alone.
  static const _typed = <String, Set<String>>{
    'contact': {'endpoint', 'callsign'},
    '__group': {'name', 'role'},
    'precisionlocation': {'geopointsrc', 'altsrc'},
    'status': {'battery'},
    'takv': {'device', 'platform', 'os', 'version'},
    'track': {'speed', 'course'},
  };

  /// Encodes [e] as a bare `TakMessage`.
  static Uint8List encodeMessage(CotEvent e) {
    final ev = ProtoWriter()
      ..string(1, e.type)
      ..string(5, e.uid)
      ..varint(6, e.time.millisecondsSinceEpoch)
      ..varint(7, e.start.millisecondsSinceEpoch)
      ..varint(8, e.stale.millisecondsSinceEpoch)
      ..string(9, e.how)
      ..double_(10, e.lat)
      ..double_(11, e.lon)
      ..double_(12, e.hae)
      ..double_(13, e.ce)
      ..double_(14, e.le);

    final detail = e.detail;
    if (detail != null) {
      final d = ProtoWriter();
      final rest = StringBuffer();
      final seen = <String>{};
      for (final node in detail.children) {
        if (node is! XmlElement) {
          continue;
        }
        final name = node.name.local;
        final allowed = _typed[name];
        final convertible = allowed != null &&
            !seen.contains(name) &&
            node.children.whereType<XmlElement>().isEmpty &&
            node.attributes.every((a) => allowed.contains(a.name.local)) &&
            _typedValuesParse(name, node);
        if (!convertible) {
          rest.write(node.toXmlString());
          continue;
        }
        seen.add(name);
        String? a(String k) => node.getAttribute(k);
        switch (name) {
          case 'contact':
            d.message(2, ProtoWriter()..string(1, a('endpoint'))..string(2, a('callsign')));
          case '__group':
            d.message(3, ProtoWriter()..string(1, a('name'))..string(2, a('role')));
          case 'precisionlocation':
            d.message(4, ProtoWriter()..string(1, a('geopointsrc'))..string(2, a('altsrc')));
          case 'status':
            d.message(5, ProtoWriter()..varint(1, int.parse(a('battery')!)));
          case 'takv':
            d.message(
                6,
                ProtoWriter()
                  ..string(1, a('device'))
                  ..string(2, a('platform'))
                  ..string(3, a('os'))
                  ..string(4, a('version')));
          case 'track':
            d.message(
                7,
                ProtoWriter()
                  ..double_(1, double.parse(a('speed')!))
                  ..double_(2, double.parse(a('course')!)));
        }
      }
      final w = ProtoWriter()..string(1, rest.toString());
      final typed = d.toBytes();
      final head = w.toBytes();
      final merged = Uint8List(head.length + typed.length)
        ..setAll(0, head)
        ..setAll(head.length, typed);
      // Field 15 = detail (length-delimited, pre-encoded).
      ev.bytes(15, merged, force: true);
    }
    return (ProtoWriter()..message(2, ev)).toBytes();
  }

  static bool _typedValuesParse(String name, XmlElement node) {
    switch (name) {
      case 'status':
        final b = int.tryParse(node.getAttribute('battery') ?? '');
        return b != null && b >= 0;
      case 'track':
        return double.tryParse(node.getAttribute('speed') ?? '') != null &&
            double.tryParse(node.getAttribute('course') ?? '') != null;
      default:
        return true;
    }
  }

  /// Datagram framing used on the local mesh: `0xBF <version> 0xBF <TakMessage>`.
  static Uint8List encodeMesh(CotEvent e) {
    final body = encodeMessage(e);
    return Uint8List(body.length + 3)
      ..[0] = magic
      ..[1] = version
      ..[2] = magic
      ..setAll(3, body);
  }

  /// Stream framing used after negotiation: `0xBF <varint length> <TakMessage>`.
  static Uint8List encodeStream(CotEvent e) {
    final body = encodeMessage(e);
    final len = ProtoWriter.encodeVarint(body.length);
    return Uint8List(1 + len.length + body.length)
      ..[0] = magic
      ..setAll(1, len)
      ..setAll(1 + len.length, body);
  }

  /// Decodes a mesh datagram that may be either protobuf-framed or plain XML.
  static CotEvent? decodeDatagram(List<int> data, {CotSource source = CotSource.meshSa, String? sourceName}) {
    if (data.length > 3 && data[0] == magic && data[2] == magic) {
      if (data[1] != version) return null;
      return decodeMessage(data.sublist(3), source: source, sourceName: sourceName);
    }
    return CotEvent.tryParse(utf8.decode(data, allowMalformed: true), source: source, sourceName: sourceName);
  }

  /// Decodes a bare `TakMessage`. Returns null when it carries no CoT event
  /// (for example a control-only message).
  static CotEvent? decodeMessage(List<int> data, {CotSource source = CotSource.server, String? sourceName}) {
    ProtoReader? ev;
    for (final f in ProtoReader(data).fields) {
      if (f.number == 2 && f.wireType == 2) ev = f.message;
    }
    if (ev == null) return null;

    var type = '';
    var uid = '';
    var how = 'm-g';
    int? send, start, stale;
    double lat = 0, lon = 0, hae = 0, ce = 0, le = 0;
    var xmlDetail = '';
    final typed = <String, String>{};

    String attrs(Map<String, String?> m) => m.entries
        .where((e) => e.value != null && e.value!.isNotEmpty)
        .map((e) => ' ${e.key}="${CotEvent.escape(e.value!)}"')
        .join();

    for (final f in ev.fields) {
      switch (f.number) {
        case 1:
          type = f.string;
        case 5:
          uid = f.string;
        case 6:
          send = f.intValue;
        case 7:
          start = f.intValue;
        case 8:
          stale = f.intValue;
        case 9:
          how = f.string;
        case 10:
          lat = f.double_;
        case 11:
          lon = f.double_;
        case 12:
          hae = f.double_;
        case 13:
          ce = f.double_;
        case 14:
          le = f.double_;
        case 15:
          for (final d in f.message.fields) {
            if (d.wireType != 2) continue;
            final m = <int, ProtoField>{for (final x in d.message.fields) x.number: x};
            switch (d.number) {
              case 1:
                xmlDetail = d.string;
              case 2:
                typed['contact'] = '<contact${attrs({'endpoint': m[1]?.string, 'callsign': m[2]?.string})}/>';
              case 3:
                typed['__group'] = '<__group${attrs({'name': m[1]?.string, 'role': m[2]?.string})}/>';
              case 4:
                typed['precisionlocation'] =
                    '<precisionlocation${attrs({'geopointsrc': m[1]?.string, 'altsrc': m[2]?.string})}/>';
              case 5:
                typed['status'] = '<status battery="${m[1]?.intValue ?? 0}"/>';
              case 6:
                typed['takv'] = '<takv${attrs({
                      'device': m[1]?.string,
                      'platform': m[2]?.string,
                      'os': m[3]?.string,
                      'version': m[4]?.string
                    })}/>';
              case 7:
                typed['track'] = '<track speed="${m[1]?.double_ ?? 0.0}" course="${m[2]?.double_ ?? 0.0}"/>';
            }
          }
      }
    }
    if (uid.isEmpty || type.isEmpty) return null;

    // xmlDetail wins over a typed message for the same element.
    if (xmlDetail.isNotEmpty && typed.isNotEmpty) {
      try {
        final present = XmlDocument.parse('<detail>$xmlDetail</detail>')
            .rootElement
            .childElements
            .map((x) => x.name.local)
            .toSet();
        typed.removeWhere((k, _) => present.contains(k));
      } catch (_) {
        xmlDetail = '';
      }
    }

    DateTime ms(int? v) =>
        v == null || v == 0 ? DateTime.now().toUtc() : DateTime.fromMillisecondsSinceEpoch(v, isUtc: true);
    final time = ms(send);
    return CotEvent(
      uid: uid,
      type: type,
      how: how,
      lat: lat,
      lon: lon,
      hae: hae,
      ce: ce,
      le: le,
      time: time,
      start: start == null ? time : ms(start),
      stale: stale == null ? time.add(const Duration(minutes: 3)) : ms(stale),
      detailXml: xmlDetail + typed.values.join(),
      source: source,
      sourceName: sourceName,
    );
  }
}
