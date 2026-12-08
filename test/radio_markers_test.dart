import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tandemtak/core/cot/cot_builders.dart';
import 'package:tandemtak/core/cot/cot_event.dart';
import 'package:tandemtak/core/meshtastic/fountain.dart';
import 'package:tandemtak/core/meshtastic/mesh_cot.dart';
import 'package:tandemtak/core/meshtastic/tak_packet_v2.dart';
import 'package:tandemtak/core/proto/wire.dart';

void main() {
  CotEvent marker({String remarks = '', String? type, String name = 'OBJ ALPHA'}) => buildMarker(
      uid: '6f1c2d7e-9a4b-4c1d-8e2f-0a1b2c3d4e5f',
      name: name,
      lat: 51.50735123456789,
      lon: -0.12775987654321,
      affiliation: 'h',
      type: type,
      remarks: remarks,
      creatorUid: 'ANDROID-0123456789abcdef',
      creatorCallsign: 'BRAVO');

  group('java.util.Random', () {
    // Reference values printed by a real JVM.
    test('matches the JVM', () {
      expect(JavaRandom(0).next(32), -1155484576);
      final d = JavaRandom(42);
      expect([d.nextDouble(), d.nextDouble()], [0.7275636800328681, 0.6832234717598454]);
      final i = JavaRandom(42);
      expect([i.nextInt(100), i.nextInt(100), i.nextInt(7), i.nextInt(16), i.nextInt(3)], [30, 63, 6, 0, 0]);
      final r = JavaRandom(65535);
      expect([for (var b = 2; b < 14; b++) r.nextInt(b)], [0, 0, 2, 0, 3, 6, 5, 1, 3, 1, 6, 3]);
      expect(r.nextDouble(), 0.48008337513775834);
    });
  });

  group('map items in one packet', () {
    test('a marker reads back, and a bare one fits', () {
      final e = marker(remarks: 'Two sentries');
      final packet = MeshCot.compress(MeshCot.compactXml(e));
      // Without remarks, and trimmed to the essentials, it goes in one packet.
      final small = MeshCot.compress(MeshCot.compactXml(marker(), minimal: true));
      printOnFailure('full ${packet.length}, minimal ${small.length}');
      expect(small.length, lessThanOrEqualTo(MeshCot.maxSinglePacket));
      expect(MeshCot.decode(small)!.callsign, 'OBJ ALPHA');
      final back = MeshCot.decode(packet, sourceName: '!abcd')!;
      expect((back.uid, back.type, back.callsign, back.remarks, back.how),
          (e.uid, 'a-h-G', 'OBJ ALPHA', 'Two sentries', 'h-g-i-g-o'));
      expect((back.lat, back.lon), (51.507351, -0.12776));
      expect((back.source, back.sourceName), (CotSource.meshtastic, '!abcd'));
      expect(back.stale.difference(e.stale).inSeconds.abs(), lessThan(2));
      // The creator survives; the padding does not.
      expect(back.attr('link', 'parent_callsign'), 'BRAVO');
      expect(back.child('precisionlocation'), isNull);
      expect(back.child('archive'), isNull);
    });

    test('the minimal form drops the creator and a symbol icon, but keeps a spot colour', () {
      final sym = CotEvent.tryParse(MeshCot.compactXml(marker(), minimal: true))!;
      expect((sym.child('link'), sym.child('usericon'), sym.callsign), (null, null, 'OBJ ALPHA'));
      final spot =
          CotEvent.tryParse(MeshCot.compactXml(marker(type: 'b-m-p-s-m'), minimal: true))!;
      expect(spot.colorArgb, -65536);
      expect(spot.iconsetPath, isNotNull);
      expect(MeshCot.compress(MeshCot.compactXml(marker(), minimal: true)).length,
          lessThan(MeshCot.compress(MeshCot.compactXml(marker())).length));
    });

    test('a delete notice fits and keeps what it points at', () {
      final del = buildDelete(targetUid: 'marker-1', targetType: 'a-h-G');
      final packet = MeshCot.compress(MeshCot.compactXml(del, minimal: true));
      expect(packet.length, lessThanOrEqualTo(MeshCot.maxSinglePacket));
      final back = MeshCot.decode(packet)!;
      expect((back.isDelete, back.attr('link', 'uid'), back.child('__forcedelete') != null),
          (true, 'marker-1', true));
    });

    test('reads headerless deflate and plain XML too, and rejects junk', () {
      final xml = marker().toXml();
      expect(MeshCot.decode(ZLibCodec(raw: true).encode(utf8.encode(xml)))!.callsign, 'OBJ ALPHA');
      expect(MeshCot.decode(utf8.encode(xml))!.callsign, 'OBJ ALPHA');
      expect(MeshCot.decode([1, 2, 3, 4, 5]), isNull);
      expect(MeshCot.decode([]), isNull);
      expect(MeshCot.decode(zlib.encode(utf8.encode('hello'))), isNull);
      final truncated = MeshCot.compress(xml);
      expect(MeshCot.decode(truncated.sublist(0, truncated.length ~/ 2)), isNull);
    });

    test('refuses to inflate something enormous', () {
      final bomb = zlib.encode(Uint8List(MeshCot.maxInflated + 1)..fillRange(0, MeshCot.maxInflated + 1, 0x3C));
      expect(MeshCot.inflate(bomb), isNull);
    });
  });

  group('OmniTAK markers', () {
    test('a marker reads back', () {
      final e = marker(remarks: 'Two sentries', type: 'b-m-p-s-m');
      final packet = TakPacketV2.encode(e)!;
      expect(packet.first, 0xFF);
      expect(packet.length, lessThanOrEqualTo(TakPacketV2.maxBytes));
      final back = TakPacketV2.decode(packet, sourceName: '!abcd')!;
      expect((back.uid, back.type, back.callsign, back.remarks), (e.uid, 'b-m-p-s-m', 'OBJ ALPHA', 'Two sentries'));
      expect((back.lat, back.lon), (51.5073512, -0.1277599));
      expect((back.colorArgb, back.iconsetPath), (-65536, e.iconsetPath));
      expect((back.hasAltitude, back.isSelfReported), (false, false));
      expect((back.source, back.sourceName), (CotSource.meshtastic, '!abcd'));
      expect(back.stale.difference(e.stale).inSeconds.abs(), lessThan(5));
    });

    test('field layout', () {
      final fields = {
        for (final f in ProtoReader(TakPacketV2.encode(marker(remarks: 'r'))!.sublist(1)).fields) f.number: f
      };
      expect(fields.keys.toSet(), {3, 6, 7, 14, 16, 23, 24, 35});
      expect((fields[6]!.wireType, fields[6]!.sfixed32), (5, 515073512));
      expect((fields[7]!.wireType, fields[7]!.sfixed32), (5, -1277599));
      expect((fields[14]!.string, fields[23]!.string), ('6f1c2d7e-9a4b-4c1d-8e2f-0a1b2c3d4e5f', 'a-h-G'));
      final m = {for (final f in fields[35]!.message.fields) f.number: f};
      // Kind 5 is a military symbol; readiness is set.
      expect((m[1]!.intValue, m[4]!.boolean, m[8]!.string), (5, true, 'COT_MAPPING_2525B/a-h/a-h-G'));
    });

    test('long remarks are left out, and anything unreadable is refused', () {
      final e = marker(remarks: 'x' * 400);
      final back = TakPacketV2.decode(TakPacketV2.encode(e)!)!;
      expect((back.remarks, back.callsign), ('', 'OBJ ALPHA'));
      expect(TakPacketV2.encode(marker(name: 'n' * 400)), isNull);
      // The dictionary-compressed forms.
      expect(TakPacketV2.decode([0x00, 1, 2, 3]), isNull);
      expect(TakPacketV2.decode([0x01, 1, 2, 3]), isNull);
      expect(TakPacketV2.decode([]), isNull);
      expect(TakPacketV2.decode([0xFF, 0x08, 0x01]), isNull); // no uid
    });

    test('altitude and a missing lifetime', () {
      final e = CotEvent(uid: 'm1', type: 'a-u-G', lat: 1, lon: 2, hae: -12.4, detailXml: '<contact callsign="A"/>');
      final back = TakPacketV2.decode(TakPacketV2.encode(e)!)!;
      expect((back.hae, back.colorArgb, back.iconsetPath), (-12.0, null, null));
      final bare = (ProtoWriter()..string(14, 'm2')).toBytes();
      final b = TakPacketV2.decode([0xFF, ...bare])!;
      expect((b.type, b.callsign), ('a-u-G', 'm2'));
      expect(b.stale.difference(DateTime.now().toUtc()).inHours, inInclusiveRange(23, 24));
    });
  });

  group('fountain code', () {
    Uint8List bytes(int n, [int seed = 1]) {
      final r = Random(seed);
      return Uint8List.fromList([for (var i = 0; i < n; i++) r.nextInt(256)]);
    }

    test('block and seed arithmetic', () {
      expect([1, 214, 215, 428, 429].map(Fountain.blockCount), [1, 1, 2, 2, 3]);
      expect([1, 2, 3, 10, 11, 50, 51].map(Fountain.sendCount), [2, 3, 5, 15, 14, 63, 59]);
      expect(Fountain.seedFor(0xABCDEF, 0), (0xABCDEF * 31337) & 0xFFFF);
      expect(Fountain.seedFor(0xABCDEF, 5), (0xABCDEF * 31337 + 5 * 7919) & 0xFFFF);
    });

    test('block make-up is repeatable, in range, and the first block is a single source block', () {
      const id = 0x123456;
      for (final k in [1, 2, 5, 40]) {
        expect(Fountain.indices(Fountain.seedFor(id, 0), k, id), hasLength(1));
        for (var i = 0; i < 30; i++) {
          final seed = Fountain.seedFor(id, i);
          final idx = Fountain.indices(seed, k, id);
          expect(idx, Fountain.indices(seed, k, id));
          expect(idx, isNotEmpty);
          expect(idx.toSet().length, idx.length);
          expect([...idx]..sort(), idx);
          expect(idx.every((x) => x >= 0 && x < k), isTrue);
        }
      }
    });

    test('packet layout', () {
      final data = bytes(300);
      final b = Fountain.encode(data, 0xA1B2C3, count: 3)[1];
      final wire = b.toBytes();
      expect(wire.length, 225);
      expect(wire.sublist(0, 6), [0x46, 0x54, 0x4E, 0xA1, 0xB2, 0xC3]);
      final seed = Fountain.seedFor(0xA1B2C3, 1);
      expect(wire.sublist(6, 11), [seed >> 8, seed & 0xFF, 2, 300 >> 8, 300 & 0xFF]);
      final back = FountainBlock.parse(wire)!;
      expect((back.transferId, back.seed, back.blockCount, back.totalLength), (0xA1B2C3, seed, 2, 300));
      expect(back.payload, b.payload);
      // The first block of a transfer is its first-chosen source block as is.
      final first = Fountain.encode(data, 0xA1B2C3, count: 1).single;
      final idx = Fountain.indices(first.seed, 2, 0xA1B2C3).single;
      final src = Uint8List(214)..setAll(0, data.sublist(idx * 214, min(300, (idx + 1) * 214)));
      expect(first.payload, src);

      expect(FountainBlock.parse(wire.sublist(0, 200)), isNull);
      expect(FountainBlock.parse(Uint8List.fromList(wire)..[8] = 9), isNull);
      expect(FountainBlock.parse(Uint8List(225)), isNull);
    });

    test('acknowledgement layout', () {
      final hash = Fountain.hash([0, 1, 2, 3]);
      expect(hash, hasLength(8));
      final wire =
          FountainAck(transferId: 0x010203, type: FountainAck.complete, received: 3, needed: 0, hash: hash).toBytes();
      expect(wire.length, 19);
      expect(wire.sublist(0, 11), [0x46, 0x54, 0x4E, 1, 2, 3, 0x02, 0, 3, 0, 0]);
      expect(wire.sublist(11), hash);
      final back = FountainAck.parse(wire)!;
      expect((back.transferId, back.isComplete, back.received, back.needed), (0x010203, true, 3, 0));
      expect(FountainAck.parse(wire.sublist(0, 18)), isNull);
      // A data block is not an acknowledgement, and the other way round.
      expect(FountainAck.parse(Fountain.encode(bytes(10), 1, count: 1).single.toBytes()), isNull);
      expect(FountainBlock.parse(wire), isNull);
    });

    test('rebuilds data of many sizes from the blocks a sender transmits, in any order', () {
      final r = Random(7);
      var firstRound = 0, total = 0;
      for (final n in [1, 213, 214, 215, 300, 641, 642, 643, 1500, 2140, 5000]) {
        for (var trial = 0; trial < 8; trial++) {
          final data = bytes(n, n + trial);
          final id = r.nextInt(0x1000000);
          final k = Fountain.blockCount(n);
          final count = Fountain.sendCount(k);
          final blocks = Fountain.encode(data, id, count: count)..shuffle(r);
          var out = Fountain.decode(blocks);
          total++;
          if (out != null) firstRound++;
          // What the first round cannot settle, more blocks always do.
          for (var extra = count; out == null; extra += count) {
            expect(extra, lessThan(count * 20), reason: 'never decoded $n bytes');
            blocks.addAll(Fountain.encode(data, id, from: extra, count: count));
            out = Fountain.decode(blocks);
          }
          expect(out, data);
        }
      }
      // Most transfers should need nothing beyond the first round.
      expect(firstRound / total, greaterThan(0.6));
    });

    test('too few blocks are not enough', () {
      final data = bytes(1000);
      final blocks = Fountain.encode(data, 99, count: 3);
      expect(Fountain.decode(blocks), isNull);
      expect(Fountain.decode([]), isNull);
    });

    test('receiver completes once, ignores repeats, and survives loss', () {
      final e = marker(remarks: 'x' * 40 + List.generate(300, (i) => String.fromCharCode(33 + (i * 37) % 90)).join());
      final compressed = MeshCot.compress(MeshCot.compactXml(e));
      expect(compressed.length, greaterThan(MeshCot.maxSinglePacket));
      final data = Uint8List.fromList([Fountain.typeCot, ...compressed]);
      const id = 0x00F00D;
      final k = Fountain.blockCount(data.length);
      final n = Fountain.sendCount(k);
      final sent = [
        ...Fountain.encode(data, id, count: n),
        ...Fountain.encode(data, id, from: n, count: n),
      ].map((b) => FountainBlock.parse(b.toBytes())!).toList();

      final rx = FountainReceiver();
      ({Uint8List data, int blocks})? done;
      var completions = 0;
      for (var i = 0; i < sent.length; i++) {
        if (i == 1) continue; // lost on the air
        final got = rx.add(sent[i], 0x1234);
        rx.add(sent[i], 0x1234); // heard twice
        if (got != null) {
          done = got;
          completions++;
        }
      }
      expect(completions, 1);
      expect(done!.data, data);
      expect(done.blocks, greaterThanOrEqualTo(k));
      expect(Fountain.hash(done.data), Fountain.hash(data));
      final back = MeshCot.decode(Uint8List.sublistView(done.data, 1))!;
      expect((back.uid, back.remarks), (e.uid, e.remarks));
      // The sender starting over is not taken for a new transfer.
      expect(rx.add(sent.first, 0x1234), isNull);
    });
  });
}
