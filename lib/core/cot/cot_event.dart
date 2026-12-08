import 'package:xml/xml.dart';

/// Where an event entered the app. Used to avoid echoing traffic back onto
/// the link it came from and to badge contacts in the UI.
enum CotSource {
  local,
  server,
  meshSa,
  meshtastic,
  beartooth;

  /// Heard over a radio, which is slower and scarcer than a network link.
  bool get isRadio => this == meshtastic || this == beartooth;
}

/// A Cursor-on-Target event. The `<detail>` element is kept as raw inner XML
/// so unknown children survive a round trip; the commonly used children are
/// also surfaced as parsed fields.
class CotEvent {
  CotEvent({
    required this.uid,
    required this.type,
    required this.lat,
    required this.lon,
    this.how = 'm-g',
    this.hae = unknownValue,
    this.ce = unknownValue,
    this.le = unknownValue,
    DateTime? time,
    DateTime? start,
    DateTime? stale,
    this.detailXml = '',
    this.source = CotSource.local,
    this.sourceName,
  })  : time = time ?? DateTime.now().toUtc(),
        start = start ?? time ?? DateTime.now().toUtc(),
        stale = stale ?? (time ?? DateTime.now().toUtc()).add(const Duration(minutes: 3)),
        receivedAt = DateTime.now().toUtc();

  /// ATAK's "no value" sentinel for hae/ce/le.
  static const double unknownValue = 9999999.0;

  final String uid;
  final String type;
  final String how;
  final double lat;
  final double lon;
  final double hae;
  final double ce;
  final double le;
  final DateTime time;
  final DateTime start;
  final DateTime stale;

  /// Inner XML of `<detail>` (without the wrapping element).
  final String detailXml;

  final CotSource source;
  final String? sourceName;
  final DateTime receivedAt;

  XmlElement? _detail;

  /// Parsed `<detail>` element, or null when there is none / it is malformed.
  XmlElement? get detail {
    if (_detail != null || detailXml.isEmpty) return _detail;
    try {
      _detail = XmlDocument.parse('<detail>$detailXml</detail>').rootElement;
    } catch (_) {
      _detail = null;
    }
    return _detail;
  }

  XmlElement? child(String name) => detail?.getElement(name);
  String? attr(String element, String attribute) => child(element)?.getAttribute(attribute);

  String? get callsign => attr('contact', 'callsign');
  String? get endpoint => attr('contact', 'endpoint');
  String? get team => attr('__group', 'name');
  String? get role => attr('__group', 'role');
  int? get battery => int.tryParse(attr('status', 'battery') ?? '');
  double? get course => double.tryParse(attr('track', 'course') ?? '');
  double? get speed => double.tryParse(attr('track', 'speed') ?? '');
  String? get remarks => child('remarks')?.innerText;
  String? get iconsetPath => attr('usericon', 'iconsetpath');
  int? get colorArgb => int.tryParse(attr('color', 'argb') ?? '');

  bool get hasAltitude => hae.abs() < unknownValue - 1 && !hae.isNaN;

  bool get isStale => DateTime.now().toUtc().isAfter(stale);

  /// `a-` atoms: things with a position and affiliation.
  bool get isAtom => type.startsWith('a-');
  bool get isChat => type == 'b-t-f';
  bool get isPing => type == 't-x-c-t';
  bool get isPong => type == 't-x-c-t-r';
  bool get isDelete => type == 't-x-d-d';
  bool get isTakControl => type.startsWith('t-x-takp');

  /// A person/device reporting itself: has a `<contact>` with an endpoint or
  /// a `__group`, as opposed to a marker somebody dropped.
  bool get isSelfReported => isAtom && (team != null || endpoint != null || child('takv') != null);

  /// Affiliation letter: f(riend) h(ostile) n(eutral) u(nknown) etc.
  String get affiliation => type.length >= 3 && isAtom ? type[2] : 'u';

  String get displayName => callsign ?? uid;

  static String formatTime(DateTime t) {
    final u = t.toUtc();
    String p(int v, [int w = 2]) => v.toString().padLeft(w, '0');
    return '${p(u.year, 4)}-${p(u.month)}-${p(u.day)}T${p(u.hour)}:${p(u.minute)}:${p(u.second)}.${p(u.millisecond, 3)}Z';
  }

  static String escape(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');

  /// Single-line XML as sent on the wire.
  String toXml() {
    final b = StringBuffer()
      ..write('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>')
      ..write('<event version="2.0" uid="${escape(uid)}" type="${escape(type)}"')
      ..write(' time="${formatTime(time)}" start="${formatTime(start)}" stale="${formatTime(stale)}"')
      ..write(' how="${escape(how)}">')
      ..write('<point lat="$lat" lon="$lon" hae="$hae" ce="$ce" le="$le"/>')
      ..write(detailXml.isEmpty ? '<detail/>' : '<detail>$detailXml</detail>')
      ..write('</event>');
    return b.toString();
  }

  /// Parses one `<event>` document. Returns null when it is not a usable CoT
  /// event (malformed XML, or missing uid/type/point).
  static CotEvent? tryParse(String xml, {CotSource source = CotSource.server, String? sourceName}) {
    try {
      final start = xml.indexOf('<event');
      if (start < 0) return null;
      final root = XmlDocument.parse(xml.substring(start)).rootElement;
      if (root.name.local != 'event') return null;
      final uid = root.getAttribute('uid');
      final type = root.getAttribute('type');
      final point = root.getElement('point');
      if (uid == null || type == null || point == null) return null;
      final lat = double.tryParse(point.getAttribute('lat') ?? '');
      final lon = double.tryParse(point.getAttribute('lon') ?? '');
      if (lat == null || lon == null) return null;
      final time = _parseTime(root.getAttribute('time')) ?? DateTime.now().toUtc();
      final detail = root.getElement('detail');
      return CotEvent(
        uid: uid,
        type: type,
        how: root.getAttribute('how') ?? 'm-g',
        lat: lat,
        lon: lon,
        hae: double.tryParse(point.getAttribute('hae') ?? '') ?? unknownValue,
        ce: double.tryParse(point.getAttribute('ce') ?? '') ?? unknownValue,
        le: double.tryParse(point.getAttribute('le') ?? '') ?? unknownValue,
        time: time,
        start: _parseTime(root.getAttribute('start')) ?? time,
        stale: _parseTime(root.getAttribute('stale')) ?? time.add(const Duration(minutes: 3)),
        detailXml: detail == null ? '' : detail.children.map((c) => c.toXmlString()).join(),
        source: source,
        sourceName: sourceName,
      );
    } catch (_) {
      return null;
    }
  }

  static DateTime? _parseTime(String? s) {
    if (s == null || s.isEmpty) return null;
    return DateTime.tryParse(s)?.toUtc();
  }
}
