import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tandemtak/core/beartooth/beartooth_proto.dart';
import 'package:tandemtak/core/beartooth/beartooth_service.dart';
import 'package:tandemtak/core/cot/cot_builders.dart';
import 'package:tandemtak/core/cot/cot_event.dart';
import 'package:tandemtak/core/proto/wire.dart';

void main() {
  group('messages', () {
    test('a position is two big-endian doubles, and height a third', () {
      final m = BeartoothCodec.position(
          uid: 'ANDROID-me', callsign: 'ME', messageId: 'id-1', lat: 51.5, lon: -0.125, hae: 42);
      // 51.5 = 0x4049C00000000000, -0.125 = 0xBFC0000000000000, 42 = 0x4045000000000000
      expect(m.loc, [0x40, 0x49, 0xC0, 0, 0, 0, 0, 0, 0xBF, 0xC0, 0, 0, 0, 0, 0, 0]);
      expect(m.alt, [0x40, 0x45, 0, 0, 0, 0, 0, 0]);
      final fields = {for (final f in ProtoReader(m.toBytes()).fields) f.number: f};
      expect(fields.keys.toSet(), {1, 2, 3, 4, 5, 6, 11, 12});
      expect((fields[4]!.string, fields[6]!.string), ('btr-broadcast', 'Cyan,Team Member'));
      expect((fields[1]!.string, fields[2]!.string, fields[3]!.string, fields[5]!.intValue),
          ('ME', 'id-1', 'ANDROID-me', BtType.loc));
      expect(fields[11]!.bytesValue, hasLength(16));
    });

    test('every part this app uses survives a round trip', () {
      final m = BtMessage(
        senderName: 'ALPHA',
        messageId: 'm1',
        senderUid: 'u1',
        targetUid: 'u2',
        type: BtType.cot,
        text: 'hello',
        geo: BtMessage.pack([7, 8]),
        loc: BtMessage.pack([1, 2]),
        alt: BtMessage.pack([3]),
        cotEvent: [1, 2, 3],
        cot: BtCot(callsign: 'OBJ', type: 'a-h-G', coords: BtMessage.pack([4, 5, 6]), eventUid: 'e1'),
        count: 3,
        flag: 1,
        resendId: 'm0',
      );
      final b = BtMessage.decode(m.toBytes());
      expect((b.senderName, b.messageId, b.senderUid, b.targetUid, b.type, b.text), ('ALPHA', 'm1', 'u1', 'u2', 3, 'hello'));
      expect(BtMessage.unpack(b.loc), [1.0, 2.0]);
      expect(BtMessage.unpack(b.geo), [7.0, 8.0]);
      expect(BtMessage.unpack(b.alt), [3.0]);
      expect(b.cotEvent, [1, 2, 3]);
      expect((b.cot!.callsign, b.cot!.type, b.cot!.eventUid), ('OBJ', 'a-h-G', 'e1'));
      expect(BtMessage.unpack(b.cot!.coords), [4.0, 5.0, 6.0]);
      expect((b.count, b.flag, b.resendId), (3, 1, 'm0'));
      // An acknowledgement is type zero, which is simply left out.
      final ack = BeartoothCodec.ack(uid: 'u2', callsign: 'B', messageId: 'm1', to: 'u1');
      expect(ProtoReader(ack.toBytes()).fields.map((f) => f.number), [1, 2, 3, 4]);
      expect(BtMessage.decode(ack.toBytes()).type, BtType.ack);
      expect(BtMessage.unpack([1, 2, 3]), isNull);
    });
  });

  group('framing', () {
    // A packet as the radio hands it over: type, the sender's radio address,
    // its short address, options, then the message.
    Uint8List heard(String text) => BtFrame.wrap([
          0x90, 0x00, 0x13, 0xA2, 0x00, 0x42, 0x4C, 0x2B, 0x89, 0xFF, 0xFE, 0xC2, //
          ...BtMessage(senderUid: 'u1', type: BtType.text, text: text).toBytes(),
        ]);
    String? textOf(Uint8List contents) {
      final m = BtFrame.message(contents);
      return m == null ? null : BtMessage.decode(m).text;
    }

    test('a frame is 7E, length, contents and checksum, with four bytes escaped', () {
      // Digi's own worked example for this framing.
      expect(BtFrame.wrap([0x23, 0x11]), [0x7E, 0x00, 0x02, 0x23, 0x7D, 0x31, 0xCB]);
      // As captured from a Beartooth MkII: the 0x13 in the address is escaped.
      expect(heard('hi').sublist(0, 9), [0x7E, 0x00, 0x16, 0x90, 0x00, 0x7D, 0x33, 0xA2, 0x00]);
      final out = BtFrame.broadcast([0x7E, 0x7D, 0x11, 0x13, 0x01], frameId: 5);
      expect(out.where((b) => b == 0x7E), hasLength(1));
      final back = BtFramer().add(out).single;
      expect(back.sublist(0, 14), [0x10, 5, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFE, 0, 0]);
      expect(back.sublist(14), [0x7E, 0x7D, 0x11, 0x13, 0x01]);
      expect(BtFrame.message(back), isNull);
    });

    test('messages come back however the bytes are cut up', () {
      final long = '~}' * 150; // every byte needs escaping, and a two-byte length
      final stream = [...heard('one'), ...heard(long), ...heard('three')];
      for (final size in [1, 2, 7, 20, 244, stream.length]) {
        final framer = BtFramer();
        final got = <String?>[];
        for (var i = 0; i < stream.length; i += size) {
          final chunk = stream.sublist(i, i + size > stream.length ? stream.length : i + size);
          got.addAll(framer.add(chunk).map(textOf));
        }
        expect(got, ['one', long, 'three'], reason: 'chunks of $size');
        expect(framer.damaged, 0);
      }
    });

    test('damaged and stalled frames are dropped, and reading carries on', () {
      final framer = BtFramer();
      // Noise, then a frame cut short by the next one starting.
      final cut = heard('lost');
      expect(framer.add([1, 2, 3, ...cut.sublist(0, 10), ...heard('ok')]).map(textOf), ['ok']);
      // A wrong checksum.
      final bad = heard('bad');
      bad[bad.length - 1] ^= 0x01;
      expect(framer.add([...bad, ...heard('fine')]).map(textOf), ['fine']);
      expect(framer.damaged, 2);
      // Half a frame, then silence, then a fresh one.
      final t = DateTime(2026, 12, 7, 10);
      expect(framer.add(cut.sublist(0, 4), now: t), isEmpty);
      expect(framer.add(heard('next'), now: t.add(const Duration(seconds: 30))).map(textOf), ['next']);
    });
  });

  group('into the app', () {
    late List<CotEvent> events;
    late BeartoothService service;

    setUp(() {
      events = [];
      service = BeartoothService(selfUid: 'ANDROID-me', selfCallsign: () => 'ME', onEvent: events.add);
    });

    test('a position becomes a contact', () {
      service.onMessage(BeartoothCodec.position(
          uid: 'bt-7', callsign: 'BRAVO', messageId: 'p1', lat: 34.25, lon: -118.5, hae: 310));
      final e = events.single;
      expect((e.uid, e.callsign, e.lat, e.lon, e.hae, e.source), ('bt-7', 'BRAVO', 34.25, -118.5, 310.0, CotSource.beartooth));
      expect((e.isSelfReported, e.source.isRadio), (true, true));
      expect(service.peers['bt-7']!.name, 'BRAVO');
      // No fix, a half-written position, and our own echo.
      service.onMessage(BeartoothCodec.position(uid: 'bt-8', callsign: 'C', messageId: 'p2', lat: 0, lon: 0));
      service.onMessage(BtMessage(senderUid: 'bt-8', type: BtType.loc, loc: [1, 2, 3]));
      service.onMessage(BeartoothCodec.position(uid: 'ANDROID-me', callsign: 'ME', messageId: 'p3', lat: 1, lon: 1));
      expect(events, hasLength(1));
      // A sender with only a name still gets an id.
      service.onMessage(BtMessage(
          senderName: 'DELTA', type: BtType.loc, text: 'Blue,Team Lead', loc: BtMessage.pack([10, 20])));
      expect((events.last.uid, events.last.team, events.last.role), ('BEARTOOTH-DELTA', 'Blue', 'Team Lead'));
      expect((e.team, e.role), ('Cyan', 'Team Member'));
    });

    test('text becomes chat for everyone or for us, once', () {
      final all = BeartoothCodec.chat(uid: 'bt-7', callsign: 'BRAVO', messageId: 'c1', text: 'On the ridge');
      service.onMessage(all);
      service.onMessage(all); // repeated by the network
      final msg = parseChat(events.single, selfUid: 'ANDROID-me')!;
      expect((msg.text, msg.senderUid, msg.senderCallsign, msg.id, msg.conversationId, msg.mine),
          ('On the ridge', 'bt-7', 'BRAVO', 'c1', allChatRooms, false));
      service.onMessage(
          BeartoothCodec.chat(uid: 'bt-7', callsign: 'BRAVO', messageId: 'c2', text: 'Just you', toUid: 'ANDROID-me'));
      final direct = parseChat(events.last, selfUid: 'ANDROID-me')!;
      expect((direct.text, direct.conversationId, direct.kind), ('Just you', 'bt-7', ChatKind.direct));
      service.onMessage(
          BeartoothCodec.chat(uid: 'bt-7', callsign: 'BRAVO', messageId: 'c3', text: 'Not you', toUid: 'bt-9'));
      expect(events, hasLength(2));
    });

    test('a shared point becomes a marker, whatever its coordinates carry', () {
      final marker = CotEvent(
          uid: 'm-1', type: 'a-h-G', lat: 51.5, lon: -0.12, hae: 30, detailXml: '<contact callsign="OBJ ALPHA"/>');
      service.onMessage(BeartoothCodec.marker(marker, uid: 'bt-7', callsign: 'BRAVO', messageId: 'k1'));
      final e = events.single;
      expect((e.uid, e.type, e.callsign, e.lat, e.lon, e.hae), ('m-1', 'a-h-G', 'OBJ ALPHA', 51.5, -0.12, 30.0));
      expect((e.isSelfReported, e.attr('link', 'uid')), (false, 'bt-7'));
      // Latitude and longitude alone, and with error estimates as well.
      for (final (coords, id) in [
        ([10.0, 20.0], 'two'),
        ([10.0, 20.0, 5.0, 8.0, 9.0], 'five'),
      ]) {
        service.onMessage(BtMessage(
            senderUid: 'bt-7',
            messageId: id,
            type: BtType.cot,
            cot: BtCot(callsign: id, type: 'b-m-p-s-m', coords: BtMessage.pack(coords), eventUid: id)));
        expect((events.last.uid, events.last.lat, events.last.lon), (id, 10.0, 20.0));
      }
      expect(events.last.ce, 8.0);
      // A whole event, when it is XML.
      final xml = marker.toXml().codeUnits;
      service.onMessage(BtMessage(senderUid: 'bt-7', messageId: 'k4', type: BtType.cot, cotEvent: xml));
      expect((events.last.uid, events.last.source), ('m-1', CotSource.beartooth));
      // A pin dropped in the Beartooth app, and the same pin moved.
      for (final lat in [29.5, 29.6]) {
        service.onMessage(BtMessage(
            senderName: 'BRAVO',
            senderUid: 'bt-7',
            messageId: 'abc123',
            targetUid: BtMessage.everyone,
            type: BtType.geo,
            text: 'null,null',
            geo: BtMessage.pack([lat, -81.5]),
            alt: BtMessage.pack([12])));
        expect((events.last.uid, events.last.type, events.last.callsign, events.last.lat, events.last.hae),
            ('BEARTOOTH-abc123', 'b-m-p-s-m', 'Pin from BRAVO', lat, 12.0));
      }
      // One of ours goes out the same way, named.
      final pin = BeartoothCodec.pin(marker, uid: 'ANDROID-me', callsign: 'ME');
      expect((pin.type, pin.text, pin.targetUid, pin.messageId), (BtType.geo, 'OBJ ALPHA,null', 'btr-broadcast', 'm1'));
      expect(BtMessage.unpack(pin.geo), [51.5, -0.12]);
      service.onMessage(BtMessage.decode(BeartoothCodec.pin(marker, uid: 'bt-7', callsign: 'BRAVO').toBytes()));
      expect((events.last.uid, events.last.callsign), ('BEARTOOTH-m1', 'OBJ ALPHA'));
      // Kinds this app does not use are counted, not shown.
      final before = events.length;
      service.onMessage(BtMessage(senderUid: 'bt-7', messageId: 'v1', type: BtType.voice));
      service.onMessage(BtMessage(senderUid: 'bt-7', messageId: 'k5', type: BtType.cot, cotEvent: [8, 1]));
      expect((events.length, service.ignored), (before, 2));
    });
  });

  test('only chat to everyone or one person, and only points, can be sent', () async {
    final service = BeartoothService(selfUid: 'ANDROID-me', selfCallsign: () => 'ME', onEvent: (_) {});
    final chat = buildChat(senderUid: 'ANDROID-me', senderCallsign: 'ME', text: 'hi');
    expect(await service.sendChat(chat), 'radio not connected');
    final room = buildChat(
        senderUid: 'ANDROID-me', senderCallsign: 'ME', text: 'hi', toUid: 'Cyan', toCallsign: 'Cyan', memberUids: ['x']);
    expect(await service.sendChat(room), contains('rooms and groups'));
    final route = CotEvent(uid: 'r', type: 'b-m-r', lat: 1, lon: 1);
    expect(await service.sendCot(route), 'radio not connected');
  });

  test('a map item crosses whole, in pieces that each fit a radio packet', () {
    final events = <CotEvent>[];
    final service = BeartoothService(selfUid: 'ANDROID-me', selfCallsign: () => 'ME', onEvent: events.add);
    final marker = CotEvent(
        uid: '910c81ec-2ed5-4375-9a04-89ae89277e32',
        type: 'a-h-G',
        lat: 51.5,
        lon: -0.12,
        hae: 30,
        detailXml: '<contact callsign="TGT.7.180304"/><remarks>${List.generate(40, (i) => 'word$i').join(' ')}</remarks>'
            '<usericon iconsetpath="COT_MAPPING_2525C/a-h/a-h-G"/><color argb="-1"/>');
    final pieces = BeartoothCodec.eventPieces(marker,
        uid: 'ANDROID-74472980-c70f-4978-aa91-c32e0ca0da45', id: '06fb9cda-9731-4f14-99a3-f60d5493818c');
    expect(pieces.length, greaterThan(1));
    expect(pieces.first.cotEvent.sublist(0, 1), [0x78]); // zlib
    for (final (i, p) in pieces.indexed) {
      expect((p.messageId, p.count, p.type, p.targetUid),
          ('06fb9cda-9731-4f14-99a3-f60d5493818c-${pieces.length}', i + 1, BtType.cot, 'btr-broadcast'));
      expect(p.toBytes().length, lessThanOrEqualTo(BeartoothCodec.maxMessage));
    }
    expect(BeartoothCodec.piecesOf(pieces.first.messageId), pieces.length);
    // Out of order, with one piece repeated; nothing shows until the last is in.
    final shuffled = [...pieces.reversed, pieces.first].map((p) => BtMessage.decode(p.toBytes())).toList();
    for (final p in shuffled.take(pieces.length - 1)) {
      service.onMessage(p);
    }
    expect(events, isEmpty);
    service.onMessage(shuffled[pieces.length - 1]);
    service.onMessage(shuffled.last);
    final e = events.single;
    expect((e.uid, e.type, e.callsign, e.lat, e.lon, e.source),
        (marker.uid, 'a-h-G', 'TGT.7.180304', 51.5, -0.12, CotSource.beartooth));
    expect(e.detailXml, contains('word39'));
  });
}
