import 'package:flutter_test/flutter_test.dart';
import 'package:tandemtak/core/cot/cot_event.dart';
import 'package:tandemtak/core/cot/shapes.dart';
import 'package:tandemtak/core/geo.dart';
import 'package:tandemtak/core/meshtastic/mesh_cot.dart';

void main() {
  const pts = <GeoPoint>[
    (lat: 51.5, lon: -0.12),
    (lat: 51.51, lon: -0.12),
    (lat: 51.51, lon: -0.1),
    (lat: 51.5, lon: -0.1),
  ];

  CotEvent make(ShapeKind kind, {List<GeoPoint> points = pts, double radius = 0, int color = -65536}) => buildShape(
      uid: 'shape-1',
      kind: kind,
      name: 'Alpha',
      points: points,
      radiusM: radius,
      colorArgb: color,
      creatorUid: 'ANDROID-me',
      creatorCallsign: 'ME');

  /// What another device makes of it after it has been on the wire.
  MapShape wire(CotEvent e) => MapShape.fromEvent(CotEvent.tryParse(e.toXml())!)!;

  test('a route keeps its waypoints, order, names and colour', () {
    final e = make(ShapeKind.route, color: -16711681);
    expect((e.type, e.callsign), ('b-m-r', 'Alpha'));
    final s = wire(e);
    expect((s.kind, s.isClosed, s.strokeArgb, s.fillArgb), (ShapeKind.route, false, -16711681, null));
    expect(s.points, pts);
    expect([for (var i = 0; i < 4; i++) s.waypointName(i)], ['Alpha SP', 'Point 2', 'Point 3', 'Alpha EP']);
    expect(s.anchor, pts.first);
    final legs = distanceM(51.5, -0.12, 51.51, -0.12) + distanceM(51.51, -0.12, 51.51, -0.1) + distanceM(51.51, -0.1, 51.5, -0.1);
    expect(s.lengthM, closeTo(legs, 0.01));
  });

  test('a line stays open and an area closes', () {
    final line = wire(make(ShapeKind.line));
    expect((line.kind, line.points.length, line.fillArgb), (ShapeKind.line, 4, null));
    final area = wire(make(ShapeKind.polygon));
    expect((area.kind, area.isClosed, area.points.length, area.strokeArgb), (ShapeKind.polygon, true, 4, -65536));
    expect(area.points, pts);
    expect(area.fillArgb, fillFor(-65536));
    expect(area.fillArgb! >> 24 & 0xFF, 0x40);
    expect(area.anchor.lat, closeTo(51.505, 1e-9));
    expect(area.anchor.lon, closeTo(-0.11, 1e-9));
    // The boundary includes the side back to the start.
    expect(area.lengthM, greaterThan(line.lengthM));
    // ATAK ignores a rectangle corner that carries anything but its point.
    expect(make(ShapeKind.rectangle).detailXml.contains('<link point="51.500000,-0.120000"/>'), isTrue);
    final rect = wire(make(ShapeKind.rectangle));
    expect((rect.kind, rect.points.length), (ShapeKind.rectangle, 4));
  });

  test('a circle keeps its centre and radius', () {
    final e = make(ShapeKind.circle, points: [pts.first], radius: 250);
    expect((e.type, e.lat, e.lon), ('u-d-c-c', 51.5, -0.12));
    final s = wire(e);
    expect((s.kind, s.radiusM, s.points.single), (ShapeKind.circle, 250.0, pts.first));
    expect(s.outline, hasLength(72));
    for (final p in s.outline) {
      expect(distanceM(51.5, -0.12, p.lat, p.lon), closeTo(250, 0.5));
    }
    expect(s.lengthM, closeTo(1570.8, 0.1));
    // The style colours are written alpha, red, green, blue.
    expect(e.detailXml.contains('<LineStyle><color>ffff0000</color>'), isTrue);
    expect(e.detailXml.contains('<PolyStyle><color>40ff0000</color>'), isTrue);
  });

  test('reads a route as ATAK writes it, with no position of its own', () {
    final e = CotEvent.tryParse('<event version="2.0" uid="r-1" type="b-m-r" how="h-e" time="2026-12-02T10:00:00Z" '
        'start="2026-12-02T10:00:00Z" stale="2027-12-02T10:00:00Z"><point lat="0" lon="0" hae="9999999" ce="9999999" le="9999999"/>'
        '<detail><link uid="a" callsign="Route 1 SP" type="b-m-p-w" point="34.1,-118.2,120.5" remarks="" relation="c"/>'
        '<link uid="b" callsign="" type="b-m-p-c" point="34.2,-118.3" remarks="" relation="c"/>'
        '<link uid="c" callsign="TGT" type="b-m-p-w" point="34.3, -118.4" remarks="" relation="c"/>'
        '<link uid="ANDROID-x" type="a-f-G-U-C" parent_callsign="X" relation="p-p"/>'
        '<link_attr color="-16776961" method="Driving" stroke="3"/><strokeColor value="-16776961"/>'
        '<strokeWeight value="4.0"/><contact callsign="Route 1"/></detail></event>')!;
    final s = MapShape.fromEvent(e)!;
    expect(s.points, [(lat: 34.1, lon: -118.2), (lat: 34.2, lon: -118.3), (lat: 34.3, lon: -118.4)]);
    expect((s.strokeArgb, s.strokeWidth, s.waypointName(1), s.waypointName(2)), (-16776961, 4.0, 'Point 2', 'TGT'));
    final placed = s.anchored(e);
    expect((placed.lat, placed.lon, placed.uid, placed.callsign), (34.1, -118.2, 'r-1', 'Route 1'));
    expect(MapShape.fromEvent(placed)!.points, s.points);
  });

  test('reads a closed ATAK drawing and ignores things that are not shapes', () {
    CotEvent ev(String type, String detail, {String at = 'lat="1" lon="2"'}) => CotEvent.tryParse(
        '<event version="2.0" uid="x" type="$type" how="h-e" time="2026-12-02T10:00:00Z" start="2026-12-02T10:00:00Z" '
        'stale="2027-12-02T10:00:00Z"><point $at hae="0" ce="0" le="0"/><detail>$detail</detail></event>')!;
    final poly = MapShape.fromEvent(ev('u-d-f',
        '<link point="1,2"/><link point="1,3"/><link point="2,3"/><link point="1,2"/><fillColor value="1694498815"/>'))!;
    expect((poly.kind, poly.points.length, poly.fillArgb, poly.strokeArgb), (ShapeKind.polygon, 3, 1694498815, -1));
    final circle = MapShape.fromEvent(
        ev('u-d-c-c', '<shape><ellipse major="80.5" minor="80.5" angle="360"/><ellipse major="161" minor="161"/></shape><strokeColor value="-256"/>'))!;
    expect((circle.kind, circle.radiusM, circle.strokeArgb), (ShapeKind.circle, 161.0, -256));
    expect(MapShape.fromEvent(ev('u-d-f', '<link point="1,2"/>')), isNull);
    expect(MapShape.fromEvent(ev('u-d-f', '<link point="nonsense"/><link point="95,2"/>')), isNull);
    expect(MapShape.fromEvent(ev('u-d-c-c', '<shape/>')), isNull);
    expect(MapShape.fromEvent(ev('a-h-G', '<link point="1,2"/><link point="1,3"/>')), isNull);
    expect((isShapeType('b-m-r'), isShapeType('u-d-r'), isShapeType('b-m-p-w'), isShapeType('a-u-G')),
        (true, true, false, false));
  });

  test('a shape sent over the radio keeps its points even when trimmed', () {
    for (final minimal in [false, true]) {
      final e = make(ShapeKind.route);
      final back = MeshCot.decode(MeshCot.compress(MeshCot.compactXml(e, minimal: minimal)))!;
      final s = MapShape.fromEvent(back)!;
      expect(s.points, pts);
      expect(back.attr('link_attr', 'method'), isNotNull);
    }
    final area = MeshCot.decode(MeshCot.compress(MeshCot.compactXml(make(ShapeKind.polygon), minimal: true)))!;
    expect(MapShape.fromEvent(area)!.points, pts);
  });
}
