import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../proto/wire.dart';

/// Meshtastic application port numbers used by this app.
class PortNum {
  static const int textMessage = 1;
  static const int position = 3;
  static const int nodeInfo = 4;
  static const int admin = 6;
  static const int atakPlugin = 72;
  static const int atakPluginV2 = 78;
  static const int atakForwarder = 257;
}

const int meshBroadcast = 0xFFFFFFFF;

/// Things the connected radio can be told to do. Each maps to one field of
/// Meshtastic's `AdminMessage`.
enum RadioCommand {
  /// `reboot_seconds` (97).
  reboot(97),

  /// `shutdown_seconds` (98).
  shutdown(98),

  /// `nodedb_reset` (100): forget every other radio heard so far.
  resetNodeDb(100),

  /// `factory_reset_config` (99): settings back to defaults; Bluetooth
  /// pairing is kept.
  factoryReset(99);

  const RadioCommand(this.field);
  final int field;
}

/// A decoded (unencrypted) packet from the mesh.
class MeshPacket {
  MeshPacket({
    required this.from,
    required this.to,
    required this.channel,
    required this.id,
    required this.portnum,
    required this.payload,
    this.rxSnr,
    this.rxTime,
  });

  final int from;
  final int to;
  final int channel;
  final int id;
  final int portnum;
  final Uint8List payload;
  final double? rxSnr;
  final int? rxTime;

  static MeshPacket? decode(ProtoReader r) {
    var from = 0, to = 0, channel = 0, id = 0, portnum = 0;
    Uint8List? payload;
    double? snr;
    int? rxTime;
    for (final f in r.fields) {
      switch (f.number) {
        case 1:
          from = f.intValue;
        case 2:
          to = f.intValue;
        case 3:
          channel = f.intValue;
        case 4:
          if (f.wireType != 2) break;
          for (final d in f.message.fields) {
            if (d.number == 1) portnum = d.intValue;
            if (d.number == 2 && d.wireType == 2) payload = d.bytesValue;
          }
        case 6:
          id = f.intValue;
        case 7:
          rxTime = f.intValue;
        case 8:
          if (f.wireType == 5) snr = f.float;
      }
    }
    // Packets on channels we hold no key for arrive still encrypted (no
    // decoded payload) and cannot be used.
    if (payload == null) return null;
    return MeshPacket(
        from: from, to: to, channel: channel, id: id, portnum: portnum, payload: payload, rxSnr: snr, rxTime: rxTime);
  }
}

class MeshPosition {
  MeshPosition({required this.lat, required this.lon, this.altitude, this.time, this.speed, this.track});

  final double lat;
  final double lon;
  final int? altitude;
  final int? time;
  final int? speed;
  final int? track;

  static MeshPosition? decode(ProtoReader r) {
    int? latI, lonI, alt, time, speed, track;
    for (final f in r.fields) {
      switch (f.number) {
        case 1:
          latI = f.sfixed32;
        case 2:
          lonI = f.sfixed32;
        case 3:
          alt = f.int32;
        case 4:
          time = f.intValue;
        case 15:
          speed = f.intValue;
        case 16:
          track = f.intValue;
      }
    }
    if (latI == null || lonI == null || (latI == 0 && lonI == 0)) return null;
    return MeshPosition(lat: latI / 1e7, lon: lonI / 1e7, altitude: alt, time: time, speed: speed, track: track);
  }
}

class MeshUser {
  MeshUser({this.id = '', this.longName = '', this.shortName = ''});

  final String id;
  final String longName;
  final String shortName;

  static MeshUser decode(ProtoReader r) {
    var id = '', longName = '', shortName = '';
    for (final f in r.fields) {
      if (f.wireType != 2) continue;
      switch (f.number) {
        case 1:
          id = f.string;
        case 2:
          longName = f.string;
        case 3:
          shortName = f.string;
      }
    }
    return MeshUser(id: id, longName: longName, shortName: shortName);
  }
}

/// What we know about one radio on the mesh.
class MeshNode {
  MeshNode(this.num);

  final int num;
  MeshUser? user;
  MeshPosition? position;
  double? snr;
  int? battery;
  DateTime? lastHeard;

  String get hexId => num.toRadixString(16).padLeft(8, '0');
  String get name {
    final u = user;
    if (u != null && u.longName.isNotEmpty) return u.longName;
    if (u != null && u.shortName.isNotEmpty) return u.shortName;
    return '!$hexId';
  }

  void mergeNodeInfo(ProtoReader r) {
    for (final f in r.fields) {
      switch (f.number) {
        case 2:
          if (f.wireType == 2) user = MeshUser.decode(f.message);
        case 3:
          if (f.wireType == 2) position = MeshPosition.decode(f.message) ?? position;
        case 4:
          if (f.wireType == 5) snr = f.float;
        case 5:
          if (f.intValue > 0) lastHeard = DateTime.fromMillisecondsSinceEpoch(f.intValue * 1000, isUtc: true);
        case 6:
          if (f.wireType != 2) break;
          for (final m in f.message.fields) {
            if (m.number == 1) battery = m.intValue;
          }
      }
    }
  }
}

/// The radio's LoRa settings. Kept as the bytes the radio sent, because the
/// radio replaces its whole LoRa config with whatever it is given: fields this
/// app does not know about must be sent back untouched.
class LoraConfig {
  LoraConfig(this.raw);

  final Uint8List raw;

  int _varint(int number) {
    var v = 0;
    for (final f in ProtoReader(raw).fields) {
      if (f.number == number && f.wireType == 0) v = f.intValue;
    }
    return v;
  }

  /// `RegionCode`; 0 means unset, and the radio will not transmit.
  int get region => _varint(7);
  int get modemPreset => _varint(2);
  bool get usePreset => _varint(1) != 0;

  /// A copy with the region and/or modem preset changed. Choosing a preset
  /// also switches the radio to using presets.
  LoraConfig copyWith({int? region, int? modemPreset}) {
    final replace = <int, int>{
      7: ?region,
      if (modemPreset != null) ...{1: 1, 2: modemPreset},
    };
    final w = ProtoWriter();
    for (final f in ProtoReader(raw).fields) {
      if (!replace.containsKey(f.number)) w.field(f);
    }
    replace.forEach(w.varint);
    return LoraConfig(w.toBytes());
  }
}

/// LoRa regions (`Config.LoRaConfig.RegionCode`), most used first.
const Map<int, String> loraRegions = {
  1: 'United States (US)',
  3: 'Europe 868 MHz (EU_868)',
  2: 'Europe 433 MHz (EU_433)',
  6: 'Australia / New Zealand 915 MHz (ANZ)',
  22: 'Australia / New Zealand 433 MHz (ANZ_433)',
  11: 'New Zealand 865 MHz (NZ_865)',
  5: 'Japan (JP)',
  7: 'Korea (KR)',
  8: 'Taiwan (TW)',
  4: 'China (CN)',
  10: 'India (IN)',
  9: 'Russia (RU)',
  12: 'Thailand (TH)',
  14: 'Ukraine 433 MHz (UA_433)',
  15: 'Ukraine 868 MHz (UA_868)',
  16: 'Malaysia 433 MHz (MY_433)',
  17: 'Malaysia 919 MHz (MY_919)',
  18: 'Singapore 923 MHz (SG_923)',
  19: 'Philippines 433 MHz (PH_433)',
  20: 'Philippines 868 MHz (PH_868)',
  21: 'Philippines 915 MHz (PH_915)',
  23: 'Kazakhstan 433 MHz (KZ_433)',
  24: 'Kazakhstan 863 MHz (KZ_863)',
  25: 'Nepal 865 MHz (NP_865)',
  26: 'Brazil 902 MHz (BR_902)',
  13: '2.4 GHz worldwide (LORA_24)',
};

String loraRegionName(int code) => code == 0 ? 'Not set' : (loraRegions[code] ?? 'Region $code');

/// Modem presets (`Config.LoRaConfig.ModemPreset`) offered for selection,
/// longest range first.
const Map<int, String> modemPresets = {
  0: 'Long range, fast (default)',
  7: 'Long range, moderate',
  9: 'Long range, turbo',
  4: 'Medium range, fast',
  3: 'Medium range, slow',
  6: 'Short range, fast',
  5: 'Short range, slow',
  8: 'Short range, turbo',
};

String modemPresetName(int code) => modemPresets[code] ?? (code == 1 ? 'Long range, slow' : 'Preset $code');

class ChannelRole {
  static const int disabled = 0;
  static const int primary = 1;
  static const int secondary = 2;
}

/// One of the radio's channel slots.
class MeshChannel {
  MeshChannel({required this.index, this.role = ChannelRole.disabled, this.name = '', Uint8List? psk, Uint8List? rawSettings})
      : psk = psk ?? Uint8List(0),
        rawSettings = rawSettings ?? Uint8List(0);

  /// Slots a radio has.
  static const int maxChannels = 8;

  /// Longest channel name, in UTF-8 bytes.
  static const int maxNameBytes = 11;

  /// The well-known key every radio ships with.
  static final Uint8List defaultPsk = Uint8List.fromList([1]);

  final int index;
  final int role;
  final String name;

  /// Empty: no encryption. One byte: a well-known key (1 is the default).
  /// 16 or 32 bytes: an AES key.
  final Uint8List psk;

  /// `ChannelSettings` as the radio sent it, so settings this app does not
  /// edit are sent back unchanged.
  final Uint8List rawSettings;

  bool get isActive => role != ChannelRole.disabled;
  bool get isPrimary => role == ChannelRole.primary;

  String get keyLabel => switch (psk.length) {
        0 => 'No encryption',
        1 => psk[0] == 0 ? 'No encryption' : (psk[0] == 1 ? 'Default key (public)' : 'Well-known key (public)'),
        16 => 'Private key (AES-128)',
        32 => 'Private key (AES-256)',
        _ => 'Unusual key',
      };

  static bool validPskLength(int n) => n == 0 || n == 1 || n == 16 || n == 32;

  static MeshChannel fromSettings(int index, int role, List<int> settings) {
    var name = '';
    var psk = Uint8List(0);
    for (final f in ProtoReader(settings).fields) {
      if (f.wireType != 2) continue;
      if (f.number == 2) psk = Uint8List.fromList(f.bytesValue);
      if (f.number == 3) name = f.string;
    }
    return MeshChannel(index: index, role: role, name: name, psk: psk, rawSettings: Uint8List.fromList(settings));
  }

  static MeshChannel decode(ProtoReader r) {
    var index = 0, role = 0;
    List<int> settings = const [];
    for (final f in r.fields) {
      if (f.number == 1) index = f.int32;
      if (f.number == 2 && f.wireType == 2) settings = f.bytesValue;
      if (f.number == 3) role = f.intValue;
    }
    return fromSettings(index, role, settings);
  }

  MeshChannel copyWith({int? index, int? role, String? name, Uint8List? psk}) => MeshChannel(
      index: index ?? this.index,
      role: role ?? this.role,
      name: name ?? this.name,
      psk: psk ?? this.psk,
      rawSettings: rawSettings);

  /// `ChannelSettings` with the current name and key.
  Uint8List encodeSettings() {
    final w = ProtoWriter();
    for (final f in ProtoReader(rawSettings).fields) {
      if (f.number != 2 && f.number != 3) w.field(f);
    }
    w
      ..bytes(2, psk)
      ..string(3, name);
    return w.toBytes();
  }

  /// `Channel`.
  Uint8List encode() {
    final w = ProtoWriter()..varint(1, index);
    if (isActive) w.bytes(2, encodeSettings(), force: true);
    w.varint(3, role);
    return w.toBytes();
  }
}

/// A set of channels as shared between Meshtastic users in a link
/// (`https://meshtastic.org/e/#...`, a base64url `ChannelSet`).
class SharedChannels {
  SharedChannels({required this.settings, this.lora, this.add = false});

  /// `ChannelSettings` for each channel, primary first.
  final List<Uint8List> settings;
  final LoraConfig? lora;

  /// The link asks to add these channels rather than replace the existing ones.
  final bool add;

  static const String _prefix = 'https://meshtastic.org/e/';

  /// Parses a share link, or bare base64. Returns null when it is not one.
  static SharedChannels? parse(String text) {
    final t = text.trim();
    final hash = t.indexOf('#');
    var b64 = (hash >= 0 ? t.substring(hash + 1) : t).replaceAll('-', '+').replaceAll('_', '/').replaceAll('=', '');
    if (b64.isEmpty || !RegExp(r'^[A-Za-z0-9+/]+$').hasMatch(b64)) return null;
    b64 = b64.padRight((b64.length + 3) ~/ 4 * 4, '=');
    final Uint8List data;
    try {
      data = base64.decode(b64);
    } catch (_) {
      return null;
    }
    final settings = <Uint8List>[];
    LoraConfig? lora;
    for (final f in ProtoReader(data).fields) {
      if (f.wireType != 2) continue;
      if (f.number == 1) settings.add(Uint8List.fromList(f.bytesValue));
      if (f.number == 2) lora = LoraConfig(Uint8List.fromList(f.bytesValue));
    }
    if (settings.isEmpty || settings.length > MeshChannel.maxChannels) return null;
    for (final s in settings) {
      final c = MeshChannel.fromSettings(0, ChannelRole.secondary, s);
      if (!MeshChannel.validPskLength(c.psk.length)) return null;
    }
    return SharedChannels(settings: settings, lora: lora, add: hash >= 0 && t.substring(0, hash).contains('add=true'));
  }

  /// Builds the link for [channels] (active ones, primary first).
  static String build(Iterable<MeshChannel> channels, LoraConfig? lora) {
    final active = channels.where((c) => c.isActive).toList()
      ..sort((a, b) => a.isPrimary == b.isPrimary ? a.index.compareTo(b.index) : (a.isPrimary ? -1 : 1));
    final w = ProtoWriter();
    for (final c in active) {
      w.bytes(1, c.encodeSettings(), force: true);
    }
    if (lora != null) w.bytes(2, lora.raw, force: true);
    return '$_prefix#${base64Url.encode(w.toBytes()).replaceAll('=', '')}';
  }
}

/// One message from the radio to the client.
/// `Config.DeviceConfig.Role` values this app cares about.
class DeviceRole {
  static const int client = 0;
  static const int tak = 7;
  static const int takTracker = 10;

  /// In these roles the radio's firmware rewrites TAK packets on their way
  /// out (compressing their text), and only a radio in the same kind of role
  /// undoes it. Clients behind radios in other roles cannot read the result.
  static bool rewritesTak(int? role) => role == tak || role == takTracker;
}

class FromRadio {
  MeshPacket? packet;
  int? myNodeNum;
  ProtoReader? nodeInfo;
  int? nodeInfoNum;
  int? configCompleteId;
  LoraConfig? lora;
  MeshChannel? channel;

  /// `Config.device.role`, when this message carries the device settings.
  int? deviceRole;

  static FromRadio decode(List<int> data) {
    final out = FromRadio();
    for (final f in ProtoReader(data).fields) {
      switch (f.number) {
        case 2:
          if (f.wireType == 2) out.packet = MeshPacket.decode(f.message);
        case 3:
          if (f.wireType != 2) break;
          for (final m in f.message.fields) {
            if (m.number == 1) out.myNodeNum = m.intValue;
          }
        case 4:
          if (f.wireType != 2) break;
          out.nodeInfo = f.message;
          for (final m in f.message.fields) {
            if (m.number == 1) out.nodeInfoNum = m.intValue;
          }
        case 5:
          if (f.wireType != 2) break;
          for (final m in f.message.fields) {
            if (m.number == 6 && m.wireType == 2) out.lora = LoraConfig(Uint8List.fromList(m.bytesValue));
            if (m.number == 1 && m.wireType == 2) {
              // An unset role is the default, Client.
              var role = DeviceRole.client;
              for (final d in m.message.fields) {
                if (d.number == 1) role = d.intValue;
              }
              out.deviceRole = role;
            }
          }
        case 7:
          out.configCompleteId = f.intValue;
        case 10:
          if (f.wireType == 2) out.channel = MeshChannel.decode(f.message);
      }
    }
    return out;
  }
}

final Random _rng = Random.secure();

/// Builders for messages from the client to the radio.
class ToRadio {
  /// Asks the radio to send its node database and config; it finishes with a
  /// `config_complete_id` echoing [configId].
  static Uint8List wantConfig(int configId) => (ProtoWriter()..varint(3, configId, force: true)).toBytes();

  /// Keeps serial and TCP links from being dropped by the radio as idle.
  static Uint8List heartbeat() => (ProtoWriter()..message(7, ProtoWriter())).toBytes();

  static Uint8List disconnect() => (ProtoWriter()..varint(4, 1)).toBytes();

  /// Seconds the radio waits before restarting or powering off, so it can
  /// finish talking to us first.
  static const int adminDelaySec = 3;

  /// An admin command for the connected radio itself, whose node number is
  /// [myNodeNum]. Commands from the attached client need no session key.
  static Uint8List admin(RadioCommand command, {required int myNodeNum}) {
    final value = switch (command) {
      RadioCommand.reboot || RadioCommand.shutdown => adminDelaySec,
      // true: favourites survive the node list reset.
      RadioCommand.resetNodeDb || RadioCommand.factoryReset => 1,
    };
    return adminMessage((ProtoWriter()..varint(command.field, value)).toBytes(), myNodeNum: myNodeNum);
  }

  /// Wraps an encoded `AdminMessage` for the connected radio.
  static Uint8List adminMessage(List<int> adminMessage, {required int myNodeNum}) =>
      packet(portnum: PortNum.admin, payload: adminMessage, to: myNodeNum, wantAck: true);

  /// `AdminMessage.set_config` carrying the whole LoRa config.
  static Uint8List setLora(LoraConfig lora) =>
      (ProtoWriter()..message(34, ProtoWriter()..bytes(6, lora.raw, force: true))).toBytes();

  /// `AdminMessage.set_channel`.
  static Uint8List setChannel(MeshChannel channel) => (ProtoWriter()..bytes(33, channel.encode(), force: true)).toBytes();

  /// `AdminMessage.begin_edit_settings`: the radio holds changes until
  /// [commitEdit], then saves them together and restarts once.
  static Uint8List beginEdit() => (ProtoWriter()..varint(64, 1)).toBytes();
  static Uint8List commitEdit() => (ProtoWriter()..varint(65, 1)).toBytes();

  /// Wraps [payload] for transmission on the mesh.
  static Uint8List packet({
    required int portnum,
    required List<int> payload,
    int to = meshBroadcast,
    int channel = 0,
    int hopLimit = 3,
    bool wantAck = false,
  }) {
    final data = ProtoWriter()
      ..varint(1, portnum)
      ..bytes(2, payload);
    final mp = ProtoWriter()
      ..fixed32(2, to)
      ..varint(3, channel)
      ..message(4, data)
      ..fixed32(6, _rng.nextInt(0x7FFFFFFF) + 1)
      ..varint(9, hopLimit)
      ..boolean(10, wantAck);
    return (ProtoWriter()..message(1, mp)).toBytes();
  }
}

/// Framing used on the radio's stream interfaces (TCP port 4403 and USB
/// serial): `0x94 0xC3 <len hi> <len lo> <protobuf>`.
class StreamFramer {
  static const int start1 = 0x94;
  static const int start2 = 0xC3;
  static const int maxLen = 512;

  final List<int> _buf = [];

  static Uint8List frame(List<int> proto) {
    return Uint8List(proto.length + 4)
      ..[0] = start1
      ..[1] = start2
      ..[2] = (proto.length >> 8) & 0xFF
      ..[3] = proto.length & 0xFF
      ..setAll(4, proto);
  }

  /// Feeds raw bytes and returns any complete protobufs. Bytes that are not
  /// part of a frame (the radio's debug log output on serial) are skipped.
  List<Uint8List> add(List<int> data) {
    _buf.addAll(data);
    final out = <Uint8List>[];
    while (true) {
      var i = 0;
      while (i < _buf.length && _buf[i] != start1) {
        i++;
      }
      if (i > 0) _buf.removeRange(0, i);
      if (_buf.length < 4) break;
      if (_buf[1] != start2) {
        _buf.removeAt(0);
        continue;
      }
      final len = (_buf[2] << 8) | _buf[3];
      if (len > maxLen) {
        _buf.removeAt(0);
        continue;
      }
      if (_buf.length < 4 + len) break;
      out.add(Uint8List.fromList(_buf.sublist(4, 4 + len)));
      _buf.removeRange(0, 4 + len);
    }
    return out;
  }
}
