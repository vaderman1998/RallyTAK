import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tandemtak/core/map/image_overlay.dart';
import 'package:tandemtak/core/map/kml.dart';
import 'package:tandemtak/core/tak/data_package.dart';

const _kml = '''<?xml version="1.0" encoding="UTF-8"?>
<kml xmlns="http://www.opengis.net/kml/2.2" xmlns:gx="http://www.google.com/kml/ext/2.2">
<Document>
  <name>Site survey</name>
  <Style id="red"><LineStyle><color>ff0000ff</color><width>2</width></LineStyle></Style>
  <StyleMap id="redMap"><Pair><key>normal</key><styleUrl>#red</styleUrl></Pair></StyleMap>
  <Placemark>
    <name>Gate</name>
    <description><![CDATA[<b>Main</b> entrance<br/>north side]]></description>
    <Point><coordinates>-77.0365,38.8977,12</coordinates></Point>
  </Placemark>
  <Folder>
    <Placemark>
      <name>Fence</name>
      <styleUrl>#redMap</styleUrl>
      <LineString><coordinates>
        -77.04,38.89,0 -77.03,38.89,0
        -77.03,38.90,0
      </coordinates></LineString>
    </Placemark>
    <Placemark>
      <name>Yard</name>
      <Polygon><outerBoundaryIs><LinearRing><coordinates>
        0,0 1,0 1,1 0,1 0,0
      </coordinates></LinearRing></outerBoundaryIs></Polygon>
    </Placemark>
    <Placemark>
      <name>Walk</name>
      <gx:Track><gx:coord>10 20 0</gx:coord><gx:coord>10.1 20.1 0</gx:coord></gx:Track>
    </Placemark>
  </Folder>
  <GroundOverlay>
    <name>Plan</name>
    <color>80ffffff</color>
    <Icon><href>files/plan.png</href></Icon>
    <LatLonBox><north>1</north><south>0</south><east>1</east><west>0</west></LatLonBox>
  </GroundOverlay>
  <GroundOverlay>
    <name>Turned</name>
    <Icon><href>https://example.org/a.png</href></Icon>
    <LatLonBox><north>1</north><south>-1</south><east>1</east><west>-1</west><rotation>90</rotation></LatLonBox>
  </GroundOverlay>
</Document>
</kml>''';

void main() {
  test('reads points, lines, areas and tracks', () {
    final k = KmlFile.read(utf8.encode(_kml), fileName: 'survey.kml');
    expect(k.name, 'Site survey');
    expect(k.placemarks.map((p) => p.name), ['Gate', 'Fence', 'Yard', 'Walk']);

    final gate = k.placemarks[0];
    expect(gate.geometry, KmlGeometry.point);
    expect(gate.points.single, (lat: 38.8977, lon: -77.0365));
    expect(gate.description, 'Main entrance\nnorth side');

    final fence = k.placemarks[1];
    expect(fence.geometry, KmlGeometry.line);
    expect(fence.points.length, 3);
    // aabbggrr ff0000ff is opaque red.
    expect(fence.colorArgb, 0xFFFF0000);

    final yard = k.placemarks[2];
    expect(yard.geometry, KmlGeometry.polygon);
    expect(yard.points.length, 4, reason: 'the closing point is dropped');

    expect(k.placemarks[3].points, [(lat: 20.0, lon: 10.0), (lat: 20.1, lon: 10.1)]);
  });

  test('reads ground overlays, turned ones included', () {
    final k = KmlFile.read(utf8.encode(_kml), fileName: 'survey.kml');
    final plan = k.overlays[0];
    expect(plan.href, 'files/plan.png');
    expect(plan.topLeft, (lat: 1.0, lon: 0.0));
    expect(plan.bottomLeft, (lat: 0.0, lon: 0.0));
    expect(plan.bottomRight, (lat: 0.0, lon: 1.0));
    expect(plan.opacity, closeTo(0.5, 0.01));
    expect(plan.isRemote, isFalse);

    // A quarter turn anticlockwise about the equator: the north-west corner
    // ends up south-west.
    final turned = k.overlays[1];
    expect(turned.isRemote, isTrue);
    expect(turned.topLeft.lat, closeTo(-1, 1e-3));
    expect(turned.topLeft.lon, closeTo(-1, 1e-3));
    expect(turned.bottomRight.lat, closeTo(1, 1e-3));
    expect(turned.bottomRight.lon, closeTo(1, 1e-3));
  });

  test('finds the pictures inside a KMZ', () {
    final archive = Archive()
      ..addFile(ArchiveFile.bytes('doc.kml', utf8.encode(_kml)))
      ..addFile(ArchiveFile.bytes('files/plan.png', [1, 2, 3]));
    final kmz = Uint8List.fromList(ZipEncoder().encodeBytes(archive));
    expect(KmlFile.looksLike(kmz, 'survey.kmz'), isTrue);
    expect(KmlFile.looksLike(kmz, 'package.zip'), isFalse);
    final k = KmlFile.read(kmz, fileName: 'survey.kmz');
    expect(k.image('files/plan.png'), [1, 2, 3]);
    expect(k.image('Files/Plan.PNG'), [1, 2, 3]);
    expect(k.image('missing.png'), isNull);
  });

  test('rejects what is not KML', () {
    expect(() => KmlFile.read(utf8.encode('<html><body/></html>'), fileName: 'a.kml'), throwsFormatException);
    expect(() => KmlFile.read(utf8.encode('not xml'), fileName: 'a.kml'), throwsFormatException);
    expect(KmlFile.looksLike(utf8.encode('<?xml version="1.0"?><kml><Document/></kml>'), 'export'), isTrue);
    expect(KmlFile.looksLike(utf8.encode('<event/>'), 'a.cot'), isFalse);
  });

  test('a package item that is KML is recognised', () {
    expect(PackageItem('maps/area.kmz', Uint8List.fromList([0x50, 0x4B, 3, 4])).kind, PackageItemKind.kml);
    expect(PackageItem('a/b.kml', Uint8List.fromList(utf8.encode('<kml/>'))).kind, PackageItemKind.kml);
  });

  test('image overlays survive being saved', () {
    final o = ImageOverlay(
      id: 'a',
      name: 'Plan',
      file: 'a-1234.png',
      topLeft: (lat: 1, lon: 0),
      bottomLeft: (lat: 0, lon: 0),
      bottomRight: (lat: 0, lon: 1),
      opacity: 0.4,
      visible: false,
      from: 'survey.kmz',
    );
    final back = ImageOverlay.listFromJson(ImageOverlay.listToJson([o])).single;
    expect(back.file, 'a-1234.png');
    expect(back.topLeft, (lat: 1.0, lon: 0.0));
    expect(back.opacity, 0.4);
    expect(back.visible, isFalse);
    expect(back.centre, (lat: 0.5, lon: 0.5));
    expect(ImageOverlay.listFromJson('not json'), isEmpty);
  });
}
