import 'dart:math' as math;

import 'package:uuid/uuid.dart';
import 'package:xml/xml.dart';

import '../geo.dart';
import 'cot_event.dart';

enum ShapeKind { route, line, polygon, rectangle, circle }

/// A latitude and longitude in degrees.
typedef GeoPoint = ({double lat, double lon});

/// True for the CoT types that are drawn as lines or areas, not as a point.
bool isShapeType(String type) => type == 'b-m-r' || type.startsWith('u-d-');

/// A route or drawn shape, read from its CoT event.
class MapShape {
  MapShape({
    required this.kind,
    required this.points,
    this.names = const [],
    this.radiusM = 0,
    this.strokeArgb = defaultColor,
    this.fillArgb,
    this.strokeWidth = 3,
  });

  static const int defaultColor = -1; // opaque white

  final ShapeKind kind;

  /// Waypoints or corners in order; for a circle, just its centre.
  final List<GeoPoint> points;

  /// A route's waypoint names, alongside [points]. Empty for unnamed ones.
  final List<String> names;
  final double radiusM;
  final int strokeArgb;
  final int? fillArgb;
  final double strokeWidth;

  bool get isClosed => kind == ShapeKind.polygon || kind == ShapeKind.rectangle || kind == ShapeKind.circle;

  String get kindLabel => switch (kind) {
        ShapeKind.route => 'Route',
        ShapeKind.line => 'Line',
        ShapeKind.polygon => 'Area',
        ShapeKind.rectangle => 'Rectangle',
        ShapeKind.circle => 'Circle',
      };

  /// Where the shape's label goes and what "navigate to it" means: the start
  /// of a route or line, the middle of an area.
  GeoPoint get anchor {
    if (!isClosed || points.length == 1) return points.first;
    var lat = 0.0, lon = 0.0;
    for (final p in points) {
      lat += p.lat;
      lon += p.lon;
    }
    return (lat: lat / points.length, lon: lon / points.length);
  }

  /// The points to draw: the corners, or for a circle a ring around its
  /// centre.
  List<GeoPoint> get outline => kind == ShapeKind.circle
      ? [for (var i = 0; i < 72; i++) destination(points.first, radiusM, i * 5.0)]
      : points;

  /// Length of the line, or of the boundary for an area.
  double get lengthM {
    if (kind == ShapeKind.circle) return 2 * math.pi * radiusM;
    var total = 0.0;
    for (var i = 1; i < points.length; i++) {
      total += distanceM(points[i - 1].lat, points[i - 1].lon, points[i].lat, points[i].lon);
    }
    if (isClosed && points.length > 2) {
      total += distanceM(points.last.lat, points.last.lon, points.first.lat, points.first.lon);
    }
    return total;
  }

  /// Name of route waypoint [i], counting from the start.
  String waypointName(int i) {
    final given = i < names.length ? names[i] : '';
    if (given.isNotEmpty) return given;
    if (i == 0) return 'Start';
    return i == points.length - 1 ? 'End' : 'Point ${i + 1}';
  }

  /// The point [distance] metres from [from] on true bearing [bearing].
  static GeoPoint destination(GeoPoint from, double distance, double bearing) {
    const r = 6371008.8;
    double rad(double d) => d * math.pi / 180;
    final d = distance / r, b = rad(bearing), lat1 = rad(from.lat), lon1 = rad(from.lon);
    final lat2 = math.asin(math.sin(lat1) * math.cos(d) + math.cos(lat1) * math.sin(d) * math.cos(b));
    final lon2 =
        lon1 + math.atan2(math.sin(b) * math.sin(d) * math.cos(lat1), math.cos(d) - math.sin(lat1) * math.sin(lat2));
    return (lat: lat2 * 180 / math.pi, lon: (lon2 * 180 / math.pi + 540) % 360 - 180);
  }

  static final Expando<MapShape> _parsed = Expando();

  static GeoPoint? _point(String? s) {
    final parts = (s ?? '').split(',');
    if (parts.length < 2) return null;
    final lat = double.tryParse(parts[0].trim()), lon = double.tryParse(parts[1].trim());
    if (lat == null || lon == null || lat.abs() > 90 || lon.abs() > 180) return null;
    return (lat: lat, lon: lon);
  }

  /// Reads the shape an event describes, or null when it is not a shape or
  /// has too little to draw.
  static MapShape? fromEvent(CotEvent e) {
    if (!isShapeType(e.type)) return null;
    return _parsed[e] ??= _read(e);
  }

  static MapShape? _read(CotEvent e) {
    final detail = e.detail;
    if (detail == null) return null;
    int? colour(String element) => int.tryParse(detail.getElement(element)?.getAttribute('value') ?? '');
    final stroke = colour('strokeColor') ?? colour('color') ?? e.colorArgb ?? defaultColor;
    final width = double.tryParse(detail.getElement('strokeWeight')?.getAttribute('value') ?? '') ?? 3;
    final fill = colour('fillColor');

    if (e.type.startsWith('u-d-c')) {
      // One ellipse per ring; the outermost is the circle's extent.
      var radius = 0.0;
      for (final ellipse in detail.getElement('shape')?.childElements ?? const <XmlElement>[]) {
        if (ellipse.name.local != 'ellipse') continue;
        for (final axis in const ['major', 'minor']) {
          radius = math.max(radius, double.tryParse(ellipse.getAttribute(axis) ?? '') ?? 0);
        }
      }
      if (radius <= 0 || (e.lat == 0 && e.lon == 0)) return null;
      return MapShape(
        kind: ShapeKind.circle,
        points: [(lat: e.lat, lon: e.lon)],
        radiusM: radius,
        strokeArgb: stroke,
        fillArgb: fill,
        strokeWidth: width,
      );
    }

    final points = <GeoPoint>[];
    final names = <String>[];
    for (final link in detail.childElements) {
      if (link.name.local != 'link') continue;
      final p = _point(link.getAttribute('point'));
      if (p == null) continue;
      points.add(p);
      names.add(link.getAttribute('callsign') ?? '');
    }
    if (points.length < 2) return null;
    if (e.type == 'b-m-r') {
      return MapShape(
          kind: ShapeKind.route, points: points, names: names, strokeArgb: stroke, strokeWidth: width);
    }
    // A closed shape ends where it began.
    final closed = points.length > 3 && points.first == points.last;
    if (closed) points.removeLast();
    final ShapeKind kind;
    if (e.type == 'u-d-r' && points.length >= 3) {
      kind = ShapeKind.rectangle;
    } else {
      kind = closed ? ShapeKind.polygon : ShapeKind.line;
    }
    return MapShape(
      kind: kind,
      points: points,
      strokeArgb: stroke,
      fillArgb: kind == ShapeKind.line ? null : fill,
      strokeWidth: width,
    );
  }

  /// [e] with its own position set to the shape's [anchor]. Routes arrive
  /// with no position of their own, and everything that lists, ranges or
  /// navigates to items goes by that.
  CotEvent anchored(CotEvent e) {
    final a = anchor;
    if (e.lat == a.lat && e.lon == a.lon) return e;
    return CotEvent(
      uid: e.uid,
      type: e.type,
      how: e.how,
      lat: a.lat,
      lon: a.lon,
      hae: e.hae,
      ce: e.ce,
      le: e.le,
      time: e.time,
      start: e.start,
      stale: e.stale,
      detailXml: e.detailXml,
      source: e.source,
      sourceName: e.sourceName,
    );
  }
}

String _e(String s) => CotEvent.escape(s);
String _pt(GeoPoint p) => '${p.lat.toStringAsFixed(6)},${p.lon.toStringAsFixed(6)}';

/// A fill for [strokeArgb]: the same colour, mostly transparent.
int fillFor(int strokeArgb) => ((strokeArgb & 0x00FFFFFF) | 0x40000000).toSigned(32);

/// A route, line, area or circle drawn by the user, as ATAK shares them.
/// [points] are the waypoints or corners; a circle takes its centre and
/// [radiusM].
CotEvent buildShape({
  String? uid,
  required ShapeKind kind,
  required String name,
  required List<GeoPoint> points,
  double radiusM = 0,
  int colorArgb = MapShape.defaultColor,
  String? remarks,
  required String creatorUid,
  required String creatorCallsign,
  Duration stale = const Duration(days: 365),
}) {
  final now = DateTime.now().toUtc();
  final id = uid ?? const Uuid().v4();
  final fill = fillFor(colorArgb);
  final d = StringBuffer();
  final String type;
  var at = points.first;
  switch (kind) {
    case ShapeKind.route:
      type = 'b-m-r';
      for (var i = 0; i < points.length; i++) {
        // The ends are named waypoints; what lies between only shapes the line.
        final end = i == 0 || i == points.length - 1;
        final callsign = i == 0 ? '$name SP' : (i == points.length - 1 ? '$name EP' : '');
        d.write('<link uid="$id-$i" callsign="${_e(callsign)}" type="${end ? 'b-m-p-w' : 'b-m-p-c'}"'
            ' point="${_pt(points[i])}" remarks="" relation="c"/>');
      }
      d
        ..write('<link_attr planningmethod="Infil" color="$colorArgb" method="Walking" prefix="CP" type="On Foot"'
            ' stroke="3" style="0" direction="Infil" routetype="Primary" order="Ascending Check Points"/>')
        ..write('<__routeinfo><__navcues/></__routeinfo>')
        ..write('<strokeColor value="$colorArgb"/><strokeWeight value="3.0"/><strokeStyle value="solid"/>')
        ..write('<labels_on value="false"/>');
    case ShapeKind.circle:
      type = 'u-d-c-c';
      final r = radiusM.toStringAsFixed(1);
      // Despite the KML names, ATAK writes these colours as AARRGGBB.
      String kml(int argb) => (argb & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0');
      d
        ..write('<shape><ellipse major="$r" minor="$r" angle="360"/>')
        ..write('<link uid="$id.Style" type="b-x-KmlStyle" relation="p-c"><Style>')
        ..write('<LineStyle><color>${kml(colorArgb)}</color><width>3.0</width></LineStyle>')
        ..write('<PolyStyle><color>${kml(fill)}</color></PolyStyle></Style></link></shape>')
        ..write('<__shapeExtras editable="true" cpvis="true"/>')
        ..write('<strokeColor value="$colorArgb"/><strokeWeight value="3.0"/><strokeStyle value="solid"/>')
        ..write('<fillColor value="$fill"/><labels_on value="true"/>');
    case ShapeKind.line || ShapeKind.polygon || ShapeKind.rectangle:
      type = kind == ShapeKind.rectangle ? 'u-d-r' : 'u-d-f';
      final closed = kind != ShapeKind.line;
      for (final p in [...points, if (closed && kind != ShapeKind.rectangle) points.first]) {
        // Only the point: ATAK skips a rectangle corner that says anything more.
        d.write('<link point="${_pt(p)}"/>');
      }
      d
        ..write('<__shapeExtras editable="true" cpvis="true"/>')
        ..write('<strokeColor value="$colorArgb"/><strokeWeight value="3.0"/><strokeStyle value="solid"/>');
      if (closed) d.write('<fillColor value="$fill"/>');
      if (kind == ShapeKind.rectangle) d.write('<tog enabled="0"/>');
      d.write('<labels_on value="true"/>');
      if (closed) at = MapShape(kind: kind, points: points).anchor;
  }
  d
    ..write('<contact callsign="${_e(name)}"/>')
    ..write('<remarks>${_e(remarks ?? '')}</remarks>')
    ..write('<archive/>')
    ..write('<link uid="${_e(creatorUid)}" production_time="${CotEvent.formatTime(now)}" type="a-f-G-U-C"')
    ..write(' parent_callsign="${_e(creatorCallsign)}" relation="p-p"/>');
  return CotEvent(
    uid: id,
    type: type,
    how: 'h-e',
    lat: at.lat,
    lon: at.lon,
    time: now,
    start: now,
    stale: now.add(stale),
    detailXml: d.toString(),
  );
}
