import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tandemtak/core/cot/cot_builders.dart';
import 'package:tandemtak/core/cot/cot_event.dart';
import 'package:tandemtak/core/meshtastic/mesh_proto.dart';
import 'package:tandemtak/core/proto/wire.dart';
import 'package:tandemtak/core/tak/mesh_sa.dart';
import 'package:tandemtak/core/tak/takproto.dart';

CotEvent _contact(String endpoint, {CotSource source = CotSource.meshSa, String? from = '192.168.1.20'}) => CotEvent(
      uid: 'ANDROID-peer',
      type: 'a-f-G-U-C',
      lat: 1,
      lon: 2,
      detailXml: '<contact callsign="PEER" endpoint="$endpoint"/>',
      source: source,
      sourceName: from,
    );

CotEvent _chat(String text) => buildChat(
      senderUid: 'ANDROID-peer',
      senderCallsign: 'PEER',
      text: text,
      toUid: 'ANDROID-me',
      toCallsign: 'ME',
    );

void main() {
  radioSetupTests();
  group('direct address', () {
    test('uses the address the report came from and the advertised port', () {
      final a = MeshSa.directAddress(_contact('10.0.0.9:4242:tcp'))!;
      expect(a.host, '192.168.1.20');
      expect(a.port, 4242);
      expect(a.udp, isFalse);
    });

    test('falls back to the advertised address', () {
      final a = MeshSa.directAddress(_contact('10.0.0.9:8087:udp', from: null))!;
      expect(a.host, '10.0.0.9');
      expect(a.port, 8087);
      expect(a.udp, isTrue);
    });

    test('rejects server-only and malformed endpoints', () {
      expect(MeshSa.directAddress(_contact('*:-1:stcp')), isNull);
      expect(MeshSa.directAddress(_contact('')), isNull);
      expect(MeshSa.directAddress(_contact('10.0.0.9:4242')), isNull);
      expect(MeshSa.directAddress(_contact('10.0.0.9:0:tcp')), isNull);
      expect(MeshSa.directAddress(_contact('10.0.0.9:4242:tcp', source: CotSource.server)), isNull);
    });
  });

  group('direct receive', () {
    test('reads XML events written back to back', () {
      final data = utf8.encode(_chat('one').toXml() + _chat('two').toXml());
      final got = MeshSa.decodeDirect(data, sourceName: '192.168.1.20');
      expect(got.map((e) => e.remarks), ['one', 'two']);
      expect(got.first.source, CotSource.meshSa);
      expect(got.first.sourceName, '192.168.1.20');
    });

    test('reads a protobuf-framed message', () {
      final got = MeshSa.decodeDirect(TakProto.encodeMesh(_chat('hello')));
      expect(got.single.remarks, 'hello');
    });

    test('ignores junk', () {
      expect(MeshSa.decodeDirect([]), isEmpty);
      expect(MeshSa.decodeDirect(utf8.encode('GET / HTTP/1.1\r\n\r\n')), isEmpty);
    });
  });

  test('self report carries the advertised endpoint', () {
    final sa = buildSelfSa(
      uid: 'ANDROID-me',
      callsign: 'ME',
      team: 'Cyan',
      role: 'Team Member',
      lat: 1,
      lon: 2,
      staleSec: 60,
      endpoint: '192.168.1.5:4242:tcp',
    );
    expect(sa.endpoint, '192.168.1.5:4242:tcp');
    final back = TakProto.decodeDatagram(TakProto.encodeMesh(sa))!;
    expect(back.endpoint, '192.168.1.5:4242:tcp');
  });

  group('radio commands', () {
    // Returns (destination node, port number, admin field, admin value).
    (int, int, int, int) unpack(RadioCommand c) {
      final toRadio = ProtoReader(ToRadio.admin(c, myNodeNum: 0x1234abcd)).fields.single;
      expect(toRadio.number, 1);
      var to = 0, port = 0, field = 0, value = 0;
      for (final f in toRadio.message.fields) {
        if (f.number == 1) fail('"from" must be left unset so the radio treats the command as local');
        if (f.number == 2) to = f.intValue;
        if (f.number == 4) {
          for (final d in f.message.fields) {
            if (d.number == 1) port = d.intValue;
            if (d.number == 2) {
              final admin = ProtoReader(d.bytesValue).fields.single;
              field = admin.number;
              value = admin.intValue;
            }
          }
        }
      }
      return (to, port, field, value);
    }

    test('are addressed to the connected radio on the admin port', () {
      expect(unpack(RadioCommand.reboot), (0x1234abcd, 6, 97, ToRadio.adminDelaySec));
      expect(unpack(RadioCommand.shutdown), (0x1234abcd, 6, 98, ToRadio.adminDelaySec));
      expect(unpack(RadioCommand.factoryReset), (0x1234abcd, 6, 99, 1));
      expect(unpack(RadioCommand.resetNodeDb), (0x1234abcd, 6, 100, 1));
    });
  });
}

// ---- radio setup -----------------------------------------------------------

Uint8List _bytes(ProtoWriter w) => w.toBytes();

void radioSetupTests() {
  group('radio setup', () {
    // A LoRa config with fields this app does not model (hop_limit 8,
    // tx_power 10, frequency_offset 6 as a float, an unknown field 200).
    final lora = LoraConfig(_bytes(ProtoWriter()
      ..varint(1, 1)
      ..varint(2, 4)
      ..float(6, 1.5)
      ..varint(8, 5)
      ..varint(10, 27)
      ..string(200, 'future')));

    test('changing region keeps every other LoRa field', () {
      expect(lora.region, 0);
      final next = lora.copyWith(region: 3);
      expect(next.region, 3);
      expect(next.modemPreset, 4);
      expect(next.usePreset, isTrue);
      final fields = {for (final f in ProtoReader(next.raw).fields) f.number: f};
      expect(fields[6]!.float, 1.5);
      expect(fields[8]!.intValue, 5);
      expect(fields[10]!.intValue, 27);
      expect(fields[200]!.string, 'future');
    });

    test('choosing a preset turns presets on', () {
      final custom = LoraConfig(_bytes(ProtoWriter()..varint(7, 1)..varint(3, 125)));
      final next = custom.copyWith(modemPreset: 6);
      expect((next.usePreset, next.modemPreset, next.region), (true, 6, 1));
      // Preset 0 (the default) is the absence of the field.
      expect(lora.copyWith(modemPreset: 0).modemPreset, 0);
    });

    test('the radio reports its LoRa config and channels', () {
      final settings = ProtoWriter()
        ..bytes(2, [1])
        ..string(3, 'Team')
        ..varint(5, 1);
      final channel = ProtoWriter()
        ..varint(1, 2)
        ..message(2, settings)
        ..varint(3, ChannelRole.secondary);
      final c = FromRadio.decode(_bytes(ProtoWriter()..message(10, channel))).channel!;
      expect((c.index, c.role, c.name), (2, ChannelRole.secondary, 'Team'));
      expect(c.psk, [1]);
      expect(c.keyLabel, 'Default key (public)');

      final cfg = ProtoWriter()..bytes(6, lora.copyWith(region: 1).raw);
      expect(FromRadio.decode(_bytes(ProtoWriter()..message(5, cfg))).lora!.region, 1);
    });

    test('editing a channel keeps its other settings', () {
      final c = MeshChannel.fromSettings(
          1, ChannelRole.secondary, _bytes(ProtoWriter()..bytes(2, [1])..string(3, 'Old')..varint(5, 1)));
      final key = Uint8List.fromList(List.generate(32, (i) => i));
      final back = MeshChannel.decode(ProtoReader(c.copyWith(name: 'New', psk: key).encode()));
      expect((back.index, back.role, back.name), (1, ChannelRole.secondary, 'New'));
      expect(back.psk, key);
      expect(ProtoReader(back.rawSettings).fields.where((f) => f.number == 5).single.intValue, 1);
      // A removed channel is just its slot number, with no settings.
      expect(ProtoReader(MeshChannel(index: 3).encode()).fields.map((f) => f.number), [1]);
    });

    test('set messages use the right admin fields', () {
      final cfg = ProtoReader(ToRadio.setLora(lora)).fields.single;
      expect(cfg.number, 34);
      expect(cfg.message.fields.single.number, 6);
      expect(cfg.message.fields.single.bytesValue, lora.raw);
      expect(ProtoReader(ToRadio.setChannel(MeshChannel(index: 1))).fields.single.number, 33);
      expect(ProtoReader(ToRadio.beginEdit()).fields.single.number, 64);
      expect(ProtoReader(ToRadio.commitEdit()).fields.single.number, 65);
    });

    test('share link round trip', () {
      final key = Uint8List.fromList(List.generate(32, (i) => 255 - i));
      final channels = [
        MeshChannel(index: 2, role: ChannelRole.secondary, name: 'Team', psk: key),
        MeshChannel(index: 0, role: ChannelRole.primary, psk: MeshChannel.defaultPsk),
        MeshChannel(index: 1),
      ];
      final url = SharedChannels.build(channels, lora.copyWith(region: 1));
      expect(url, startsWith('https://meshtastic.org/e/#'));
      expect(url.contains('='), isFalse);
      final back = SharedChannels.parse(url)!;
      expect(back.add, isFalse);
      expect(back.lora!.modemPreset, 4);
      final got = [for (final s in back.settings) MeshChannel.fromSettings(0, 0, s)];
      expect(got.map((c) => c.name), ['', 'Team']);
      expect(got[1].psk, key);
      expect(SharedChannels.parse(url.replaceFirst('/e/#', '/e/?add=true#'))!.add, isTrue);
    });

    test('the default channel link everyone starts with', () {
      // ChannelSet{settings{psk: 0x01}, lora_config{use_preset, region US}}.
      final s = SharedChannels.parse('https://meshtastic.org/e/#CgMSAQESBAgBOAE')!;
      final c = MeshChannel.fromSettings(0, ChannelRole.primary, s.settings.single);
      expect(c.name, '');
      expect(c.psk, [1]);
      expect((s.lora!.usePreset, s.lora!.region), (true, 1));
    });

    test('rejects things that are not channel links', () {
      expect(SharedChannels.parse(''), isNull);
      expect(SharedChannels.parse('https://example.com/'), isNull);
      expect(SharedChannels.parse('https://meshtastic.org/e/#!!!'), isNull);
    });
  });
}
