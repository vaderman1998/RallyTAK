import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tandemtak/core/cot/cot_builders.dart';
import 'package:tandemtak/core/cot/cot_event.dart';
import 'package:tandemtak/core/geo.dart';
import 'package:tandemtak/core/map/map_source.dart';
import 'package:tandemtak/core/map/tile_store.dart';
import 'package:tandemtak/core/meshtastic/mesh_proto.dart';
import 'package:tandemtak/core/meshtastic/tak_packet.dart';
import 'package:tandemtak/core/proto/wire.dart';
import 'package:tandemtak/core/settings.dart';
import 'package:tandemtak/core/tak/takproto.dart';

CotEvent selfSa() => buildSelfSa(
      uid: 'ANDROID-abc123',
      callsign: 'VIPER <1> & "Co"',
      team: 'Dark Blue',
      role: 'Team Lead',
      lat: 38.889484,
      lon: -77.035278,
      hae: 12.5,
      accuracyM: 4.2,
      speedMps: 1.5,
      courseDeg: 271.25,
      battery: 87,
      staleSec: 120,
      device: 'Pixel',
      os: '15',
    );

void main() {
  group('CoT XML', () {
    test('self SA survives a round trip, including escaped text', () {
      final e = selfSa();
      final back = CotEvent.tryParse(e.toXml())!;
      expect(back.uid, 'ANDROID-abc123');
      expect(back.type, 'a-f-G-U-C');
      expect(back.how, 'm-g');
      expect(back.lat, closeTo(38.889484, 1e-9));
      expect(back.lon, closeTo(-77.035278, 1e-9));
      expect(back.callsign, 'VIPER <1> & "Co"');
      expect(back.team, 'Dark Blue');
      expect(back.role, 'Team Lead');
      expect(back.battery, 87);
      expect(back.course, closeTo(271.25, 1e-6));
      expect(back.speed, closeTo(1.5, 1e-6));
      expect(back.endpoint, '*:-1:stcp');
      expect(back.isSelfReported, isTrue);
      expect(back.stale.difference(back.time).inSeconds, 120);
    });

    test('parses an event captured from ATAK', () {
      const xml = "<?xml version='1.0' encoding='UTF-8' standalone='yes'?>"
          "<event version='2.0' uid='ANDROID-48:5A:3F:0E:90:05' type='a-f-G-U-C-I' time='2026-12-02T10:00:00.000Z' "
          "start='2026-12-02T10:00:00.000Z' stale='2026-12-02T10:00:27.000Z' how='h-e'>"
          "<point lat='34.1' lon='-118.2' hae='9999999.0' ce='9999999' le='9999999'/>"
          "<detail><contact endpoint='192.168.79.105:4242:tcp' callsign='DRAGONFIRE'/><uid Droid='DRAGONFIRE'/>"
          "<__group role='Team Member' name='Cyan'/><status battery='100'/><track course='331.43' speed='0.0'/>"
          "<precisionlocation geopointsrc='User' altsrc='???'/></detail></event>";
      final e = CotEvent.tryParse(xml)!;
      expect(e.callsign, 'DRAGONFIRE');
      expect(e.team, 'Cyan');
      expect(e.hasAltitude, isFalse);
      expect(e.isStale, isTrue);
      expect(e.isSelfReported, isTrue);
    });

    test('rejects malformed input without throwing', () {
      expect(CotEvent.tryParse('not xml'), isNull);
      expect(CotEvent.tryParse('<event uid="x" type="a-f-G"><detail/></event>'), isNull);
      expect(CotEvent.tryParse('<event uid="x" type="a-f-G"><point lat="abc" lon="1"/></event>'), isNull);
      expect(CotEvent.tryParse('<event uid="x"'), isNull);
    });
  });

  group('GeoChat', () {
    test('group message is addressed to All Chat Rooms with no marti', () {
      final e = buildChat(senderUid: 'A', senderCallsign: 'ALPHA', text: 'hello <team>');
      expect(e.uid, startsWith('GeoChat.A.All Chat Rooms.'));
      expect(e.detailXml, isNot(contains('<marti>')));
      final m = parseChat(CotEvent.tryParse(e.toXml())!, selfUid: 'B')!;
      expect(m.isGroup, isTrue);
      expect(m.text, 'hello <team>');
      expect(m.senderCallsign, 'ALPHA');
      expect(m.mine, isFalse);
    });

    test('direct message routes by callsign and threads under the other party', () {
      final e = buildChat(senderUid: 'A', senderCallsign: 'ALPHA', text: 'psst', toUid: 'B', toCallsign: 'BRAVO');
      expect(e.detailXml, contains('<marti><dest callsign="BRAVO"/></marti>'));
      // As seen by the recipient: the thread is the sender.
      final received = parseChat(CotEvent.tryParse(e.toXml())!, selfUid: 'B')!;
      expect(received.conversationId, 'A');
      expect(received.conversationName, 'ALPHA');
      // As seen by the sender: the thread is the recipient.
      final own = parseChat(e, selfUid: 'A')!;
      expect(own.mine, isTrue);
      expect(own.conversationId, 'B');
      expect(own.conversationName, 'BRAVO');
    });
  });

  group('TAK protocol v1', () {
    test('protobuf round trip keeps typed and untyped detail', () {
      final e = selfSa();
      final back = TakProto.decodeMessage(TakProto.encodeMessage(e))!;
      expect(back.uid, e.uid);
      expect(back.type, e.type);
      expect(back.how, e.how);
      expect(back.lat, e.lat);
      expect(back.lon, e.lon);
      expect(back.hae, e.hae);
      expect(back.callsign, e.callsign);
      expect(back.team, 'Dark Blue');
      expect(back.role, 'Team Lead');
      expect(back.battery, 87);
      expect(back.course, closeTo(271.25, 1e-9));
      expect(back.attr('takv', 'platform'), 'RallyTAK');
      expect(back.attr('uid', 'Droid'), e.callsign); // carried in xmlDetail
      expect(back.stale.millisecondsSinceEpoch, e.stale.millisecondsSinceEpoch);
    });

    test('elements with extra attributes stay in xmlDetail intact', () {
      final e = CotEvent(
        uid: 'u',
        type: 'a-f-G',
        lat: 1,
        lon: 2,
        detailXml: '<contact callsign="X" endpoint="e" phone="555"/><__group name="Red" role="HQ" exrole="boss"/>',
      );
      final back = TakProto.decodeMessage(TakProto.encodeMessage(e))!;
      expect(back.attr('contact', 'phone'), '555');
      expect(back.attr('__group', 'exrole'), 'boss');
      expect(back.callsign, 'X');
    });

    test('mesh datagram: protobuf framing and plain XML both decode', () {
      final e = selfSa();
      final framed = TakProto.encodeMesh(e);
      expect(framed.sublist(0, 3), [0xBF, 0x01, 0xBF]);
      expect(TakProto.decodeDatagram(framed)!.callsign, e.callsign);
      expect(TakProto.decodeDatagram(utf8.encode(e.toXml()))!.callsign, e.callsign);
      expect(TakProto.decodeDatagram([0xBF, 0x02, 0xBF, 1, 2, 3]), isNull);
      expect(TakProto.decodeDatagram([0xBF, 0x01, 0xBF, 0xFF, 0xFF]), isNull);
    });

    test('stream framing carries a varint length', () {
      final e = selfSa();
      final framed = TakProto.encodeStream(e);
      expect(framed[0], 0xBF);
      final (len, used) = readBareVarint(framed, 1)!;
      expect(1 + used + len, framed.length);
      expect(TakProto.decodeMessage(framed.sublist(1 + used))!.uid, e.uid);
    });
  });

  group('Meshtastic', () {
    test('position report round trip through TAKPacket', () {
      final e = selfSa();
      final bytes = TakPacket.encode(e, selfUid: e.uid, selfCallsign: 'ignored')!;
      expect(bytes.length, lessThan(233));
      final back = TakPacket.decode(bytes, fromNode: 0x1234abcd, selfUid: 'someone-else')!;
      expect(back.uid, e.uid);
      expect(back.callsign, e.callsign);
      expect(back.team, 'Dark Blue');
      expect(back.role, 'Team Lead');
      expect(back.battery, 87);
      expect(back.lat, closeTo(e.lat, 1e-6));
      expect(back.lon, closeTo(e.lon, 1e-6));
      expect(back.source, CotSource.meshtastic);
    });

    test('negative coordinates and altitude survive', () {
      final e = buildSelfSa(
          uid: 'U', callsign: 'C', team: 'Red', role: 'Medic', lat: -33.8688, lon: -151.2093, hae: -42, staleSec: 60);
      final back = TakPacket.decode(TakPacket.encode(e, selfUid: 'U', selfCallsign: 'C')!, fromNode: 1, selfUid: 'x')!;
      expect(back.lat, closeTo(-33.8688, 1e-6));
      expect(back.lon, closeTo(-151.2093, 1e-6));
      expect(back.hae, -42);
    });

    test('group chat round trip; DMs for others are dropped', () {
      final chat = buildChat(senderUid: 'A', senderCallsign: 'ALPHA', text: 'contact front');
      final bytes = TakPacket.encode(chat, selfUid: 'A', selfCallsign: 'ALPHA')!;
      final back = parseChat(TakPacket.decode(bytes, fromNode: 7, selfUid: 'B')!, selfUid: 'B')!;
      expect(back.text, 'contact front');
      expect(back.senderUid, 'A');
      expect(back.isGroup, isTrue);

      final dm = buildChat(senderUid: 'A', senderCallsign: 'ALPHA', text: 'hi', toUid: 'B', toCallsign: 'BRAVO');
      final dmBytes = TakPacket.encode(dm, selfUid: 'A', selfCallsign: 'ALPHA')!;
      expect(TakPacket.decode(dmBytes, fromNode: 7, selfUid: 'C'), isNull);
      final mine = parseChat(TakPacket.decode(dmBytes, fromNode: 7, selfUid: 'B')!, selfUid: 'B')!;
      expect(mine.conversationId, 'A');
    });

    test('markers cannot be carried', () {
      final m = buildMarker(name: 'OBJ', lat: 1, lon: 2, creatorUid: 'A', creatorCallsign: 'ALPHA');
      expect(TakPacket.encode(m, selfUid: 'A', selfCallsign: 'ALPHA'), isNull);
    });

    test('garbage does not throw', () {
      expect(TakPacket.decode([0xFF, 0xFF, 0xFF], fromNode: 1, selfUid: 'x'), isNull);
      expect(TakPacket.decode(const [], fromNode: 1, selfUid: 'x'), isNull);
    });

    test('ToRadio packet decodes as a mesh packet on port 72', () {
      final toRadio = ToRadio.packet(portnum: PortNum.atakPlugin, payload: [1, 2, 3], channel: 2);
      // FromRadio.packet and ToRadio.packet are the same message in field 2 vs 1.
      final inner = ProtoReader(toRadio).fields.firstWhere((f) => f.number == 1).message;
      final p = MeshPacket.decode(inner)!;
      expect(p.portnum, 72);
      expect(p.to, meshBroadcast);
      expect(p.channel, 2);
      expect(p.payload, [1, 2, 3]);
      expect(p.id, isNot(0));
    });

    test('stream framer reassembles split frames and skips log noise', () {
      final framer = StreamFramer();
      final a = StreamFramer.frame([1, 2, 3]);
      final b = StreamFramer.frame(List.filled(300, 9));
      final stream = [...utf8.encode('INFO boot\n'), ...a, 0x94, 0x00, ...b];
      final out = <Uint8List>[];
      for (var i = 0; i < stream.length; i += 7) {
        out.addAll(framer.add(stream.sublist(i, i + 7 > stream.length ? stream.length : i + 7)));
      }
      expect(out.length, 2);
      expect(out[0], [1, 2, 3]);
      expect(out[1].length, 300);
    });
  });

  group('map sources', () {
    test('XYZ, TMS, quadkey and server parts', () {
      final xyz = MapSource.fromUrl('t', 'https://{s}.example/{z}/{x}/{y}.png');
      expect(xyz.tileUrl(3, 5, 2), matches(RegExp(r'^https://[abc]\.example/3/5/2\.png$')));
      final tms = MapSource.fromUrl('t', r'https://example/{$z}/{$x}/{$y}.png', tms: true);
      expect(tms.tileUrl(3, 5, 2), 'https://example/3/5/5.png');
      final quad = MapSource.fromUrl('t', 'https://example/{q}.jpg');
      expect(quad.tileUrl(3, 3, 5), 'https://example/213.jpg');
    });

    test('ATAK customMapSource XML', () {
      const xml = '<?xml version="1.0" encoding="UTF-8"?><customMapSource><name>My Topo</name><minZoom>2</minZoom>'
          r'<maxZoom>16</maxZoom><tileType>png</tileType><url>https://{$serverpart}.srv/t?z={$z}&amp;x={$x}&amp;y={$y}</url>'
          '<serverParts>a b</serverParts><invertYCoordinate>true</invertYCoordinate></customMapSource>';
      final s = MapSource.parseAtakXml(xml).single;
      expect(s.name, 'My Topo');
      expect(s.minZoom, 2);
      expect(s.maxZoom, 16);
      expect(s.invertY, isTrue);
      expect(s.tileUrl(2, 1, 0), matches(RegExp(r'^https://[ab]\.srv/t\?z=2&x=1&y=3$')));
      // Survives being saved and reloaded.
      final again = MapSource.listFromJson(MapSource.listToJson([s])).single;
      expect(again.tileUrl(2, 1, 0), s.tileUrl(2, 1, 0));
    });

    test('ATAK WMS and multi-layer XML', () {
      const xml = '<customMultiLayerMapSource><name>Pack</name><layers>'
          '<customWmsMapSource><name>W</name><url>https://wms.srv/ows</url><layers>topo</layers><maxZoom>18</maxZoom>'
          '<tileType>JPG</tileType><version>1.3.0</version><aditionalparameters>&amp;transparent=true</aditionalparameters>'
          '</customWmsMapSource>'
          r'<customMapSource><name>X</name><url>https://x/{$z}/{$x}/{$y}</url><maxZoom>10</maxZoom></customMapSource>'
          '</layers></customMultiLayerMapSource>';
      final list = MapSource.parseAtakXml(xml);
      expect(list.map((s) => s.name), ['Pack / W', 'Pack / X']);
      final url = list.first.tileUrl(0, 0, 0);
      expect(url, startsWith('https://wms.srv/ows?service=WMS&request=GetMap&layers=topo'));
      expect(url, contains('crs=EPSG:3857'));
      expect(url, contains('format=image%2Fjpeg'));
      expect(url, contains('&transparent=true'));
      expect(url, contains('bbox=-20037508.342789244,-20037508.342789244,20037508.342789244,20037508.342789244'));
    });

    test('bad map source files give a readable error', () {
      expect(() => MapSource.parseAtakXml('nope'), throwsFormatException);
      expect(() => MapSource.parseAtakXml('<other/>'), throwsFormatException);
      expect(() => MapSource.parseAtakXml('<customMapSource><name>n</name></customMapSource>'), throwsFormatException);
    });

    test('tile maths', () {
      expect(TileStore.lonToX(0, 1), 1);
      expect(TileStore.latToY(0, 1), 1);
      expect(TileStore.lonToX(-180, 4), 0);
      expect(TileStore.latToY(85.06, 4), 0);
      expect(TileStore.latToY(-89, 4), 15);
      // London at z10
      expect(TileStore.lonToX(-0.1276, 10), 511);
      expect(TileStore.latToY(51.5072, 10), 340);
      expect(TileStore.countTiles(-180, -85, 180, 85, 0, 2), 1 + 4 + 16);
    });
  });

  group('geo', () {
    test('range and bearing', () {
      // One degree of latitude is about 111.2 km, due north.
      expect(distanceM(0, 0, 1, 0), closeTo(111195, 50));
      expect(bearingDeg(0, 0, 1, 0), closeTo(0, 1e-6));
      expect(bearingDeg(0, 0, 0, 1), closeTo(90, 1e-6));
      expect(bearingDeg(0, 0, -1, 0), closeTo(180, 1e-6));
      expect(bearingDeg(0, 0, 0, -1), closeTo(270, 1e-6));
    });

    test('coordinate formats and parsing', () {
      expect(formatCoord(38.889484, -77.035278, CoordFormat.dd), '38.88948, -77.03528');
      expect(formatCoord(38.889484, -77.035278, CoordFormat.mgrs), matches(RegExp(r'^18S UJ \d{5} \d{5}$')));
      expect(formatCoord(38.889484, -77.035278, CoordFormat.dms), contains('N'));
      final (lat, lon) = parseCoord('38.889484, -77.035278')!;
      expect(lat, closeTo(38.889484, 1e-9));
      expect(lon, closeTo(-77.035278, 1e-9));
      final mgrs = formatCoord(38.889484, -77.035278, CoordFormat.mgrs);
      final (mLat, mLon) = parseCoord(mgrs)!;
      expect(mLat, closeTo(38.889484, 1e-4));
      expect(mLon, closeTo(-77.035278, 1e-4));
      expect(parseCoord('95, 10'), isNull);
      expect(parseCoord('garbage'), isNull);
    });

    test('distance units', () {
      expect(formatDistance(850, UnitSystem.metric), '850 m');
      expect(formatDistance(1500, UnitSystem.metric), '1.50 km');
      expect(formatDistance(1609.344, UnitSystem.imperial), '1.00 mi');
      expect(formatDistance(1852, UnitSystem.nautical), '1.00 NM');
    });
  });
}
