import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../cot/cot_builders.dart';
import '../cot/cot_event.dart';
import '../proto/wire.dart';
import '../tak/tak_connection.dart' show LinkState;
import 'fountain.dart';
import 'mesh_cot.dart';
import 'mesh_proto.dart';
import 'tak_packet.dart';
import 'tak_packet_v2.dart';
import 'transports.dart';

/// Debug builds note what passes between the app and the radio, to compare
/// against another client's log. Nothing is written in a release build.
void _log(String line) {
  if (kDebugMode) debugPrint('MT| $line');
}

String _node(int n) => n == 0xFFFFFFFF ? 'all' : '!${n.toRadixString(16).padLeft(8, '0')}';

/// One line saying what a message from the radio holds, without its contents.
String? _describe(Uint8List data) {
  try {
    for (final f in ProtoReader(data).fields) {
      if (f.number != 2 || f.wireType != 2) continue;
      var from = 0, to = 0, channel = 0;
      String? body;
      for (final m in f.message.fields) {
        switch (m.number) {
          case 1:
            from = m.intValue;
          case 2:
            to = m.intValue;
          case 3:
            channel = m.intValue;
          case 4:
            if (m.wireType != 2) break;
            var port = 0, len = 0;
            String extra = '';
            for (final d in m.message.fields) {
              if (d.number == 1) port = d.intValue;
              if (d.number == 2 && d.wireType == 2) {
                len = d.bytesValue.length;
                if (port == PortNum.atakPlugin) {
                  final parts = [
                    for (final t in ProtoReader(d.bytesValue).fields)
                      switch (t.number) {
                        1 => t.boolean ? 'compressed' : 'plain',
                        5 => 'position',
                        6 => 'chat',
                        _ => null,
                      }
                  ].whereType<String>();
                  extra = ' (${parts.join(', ')})';
                }
              }
            }
            body = 'port=$port len=$len$extra';
          case 5:
            if (m.wireType == 2) body = 'ENCRYPTED, not readable with our channels, len=${m.bytesValue.length}';
        }
      }
      return 'rx ${_node(from)} -> ${_node(to)} ch=$channel ${body ?? 'no content'}';
    }
  } catch (_) {}
  return null;
}

/// Owns the link to a Meshtastic radio: handshake, node database, TAK packet
/// send/receive, and reconnection.
class MeshtasticService {
  MeshtasticService({required this.selfUid, required this.selfCallsign, required this.onEvent});

  final String selfUid;
  String Function() selfCallsign;
  final void Function(CotEvent event) onEvent;

  final ValueNotifier<LinkState> state = ValueNotifier(LinkState.disabled);
  final ValueNotifier<String?> lastError = ValueNotifier(null);

  /// Bumped whenever [nodes], [lora] or [channels] changes.
  final ValueNotifier<int> nodesRevision = ValueNotifier(0);
  final Map<int, MeshNode> nodes = {};
  int? myNodeNum;

  /// The radio's LoRa settings, once it has reported them.
  LoraConfig? lora;

  /// The connected radio's device role, once it has reported its settings.
  int? deviceRole;

  /// True while the connected radio is in a role that rewrites TAK packets.
  final ValueNotifier<bool> takRole = ValueNotifier(false);

  /// The radio's channel slots by index, once it has reported them.
  final Map<int, MeshChannel> channels = {};

  /// Name to show for channel slot [index].
  String channelName(int index) {
    final c = channels[index];
    if (c == null || !c.isActive) return '';
    if (c.name.isNotEmpty) return c.name;
    return c.isPrimary ? 'Default' : 'Unnamed';
  }

  /// Largest Data payload a LoRa packet can carry.
  static const int maxPayload = 233;

  /// Also surface radios that are not running a TAK client.
  bool showPlainNodes = false;

  /// What kind of chat room [id] is, or null when it is not one we are in.
  ChatKind? Function(String id)? chatRoomFor;

  int channel = 0;

  MeshTransport? _transport;
  StreamSubscription<Uint8List>? _sub;
  Timer? _heartbeat;
  Timer? _retry;
  String _kind = '';
  String _address = '';
  bool _wanted = false;
  int _generation = 0;
  final Map<String, DateTime> _recentChat = {};

  bool get isConnected => state.value == LinkState.connected;
  String get radioName => myNodeNum == null ? '' : (nodes[myNodeNum]?.name ?? '');

  /// Connects to the radio at [address] over [kind] (`ble`, `tcp`, `usb`) and
  /// keeps the link up until [disconnect].
  Future<void> connect(String kind, String address) async {
    await disconnect();
    _kind = kind;
    _address = address;
    _wanted = true;
    await _dial();
  }

  Future<void> disconnect() async {
    _wanted = false;
    _retry?.cancel();
    _generation++;
    await _teardown();
    state.value = LinkState.disabled;
  }

  MeshTransport _make() {
    switch (_kind) {
      case 'ble':
        return BleTransport(_address);
      case 'tcp':
        return TcpTransport(_address);
      case 'usb':
        return UsbTransport(_address);
    }
    throw ArgumentError('Unknown Meshtastic transport "$_kind"');
  }

  Future<void> _dial() async {
    if (!_wanted) return;
    final gen = ++_generation;
    state.value = LinkState.connecting;
    try {
      final t = _make();
      _transport = t;
      await t.connect();
      if (gen != _generation) {
        await t.close();
        return;
      }
      _sub = t.fromRadio.listen(
        _onFromRadio,
        onError: (Object e) => _dropped('$e', gen),
        onDone: () => _dropped('radio disconnected', gen),
      );
      // The radio reports its settings afresh on every connection.
      lora = null;
      deviceRole = null;
      takRole.value = false;
      channels.clear();
      await t.send(ToRadio.wantConfig(Random().nextInt(0x7FFFFFFE) + 1));
      if (t.needsHeartbeat) {
        _heartbeat = Timer.periodic(const Duration(seconds: 60), (_) {
          _transport?.send(ToRadio.heartbeat()).catchError((Object e) => _dropped('$e', gen));
        });
      }
      lastError.value = null;
      state.value = LinkState.connected;
    } catch (e) {
      _dropped(e is StateError ? e.message : '$e', gen);
    }
  }

  void _dropped(String reason, int gen) {
    if (gen != _generation) return;
    lastError.value = reason;
    _teardown();
    if (!_wanted) {
      state.value = LinkState.disabled;
      return;
    }
    state.value = LinkState.waiting;
    _retry?.cancel();
    _retry = Timer(const Duration(seconds: 15), _dial);
  }

  Future<void> _teardown() async {
    _heartbeat?.cancel();
    _heartbeat = null;
    final sub = _sub;
    final t = _transport;
    _sub = null;
    _transport = null;
    await sub?.cancel();
    await t?.close();
  }

  void _onFromRadio(Uint8List data) {
    if (kDebugMode) {
      final line = _describe(data);
      if (line != null) _log(line);
    }
    final msg = FromRadio.decode(data);
    if (msg.myNodeNum != null) myNodeNum = msg.myNodeNum;
    final info = msg.nodeInfo;
    if (info != null && msg.nodeInfoNum != null) {
      final node = nodes.putIfAbsent(msg.nodeInfoNum!, () => MeshNode(msg.nodeInfoNum!))..mergeNodeInfo(info);
      nodesRevision.value++;
      _emitNode(node);
    }
    if (msg.deviceRole != null) {
      deviceRole = msg.deviceRole;
      takRole.value = DeviceRole.rewritesTak(deviceRole);
      _log('radio: device role $deviceRole${takRole.value ? ' (a TAK role: packets get rewritten)' : ''}');
      nodesRevision.value++;
    }
    if (msg.lora != null) {
      _log('radio: region=${msg.lora!.region} preset=${msg.lora!.modemPreset} usePreset=${msg.lora!.usePreset} '
          'me=${myNodeNum == null ? '?' : _node(myNodeNum!)}');
      lora = msg.lora;
      nodesRevision.value++;
    }
    final c = msg.channel;
    if (c != null && c.index >= 0 && c.index < MeshChannel.maxChannels) {
      channels[c.index] = c;
      if (c.isActive) {
        _log('channel ${c.index}${c.isPrimary ? ' (primary)' : ''}: name="${c.name}" ${c.keyLabel}');
      }
      nodesRevision.value++;
    }
    final p = msg.packet;
    if (p != null) _onPacket(p);
  }

  void _onPacket(MeshPacket p) {
    if (p.from == 0 || p.from == myNodeNum) return;
    final node = nodes.putIfAbsent(p.from, () => MeshNode(p.from))
      ..lastHeard = DateTime.now().toUtc()
      ..snr = p.rxSnr ?? nodes[p.from]?.snr;
    switch (p.portnum) {
      case PortNum.atakForwarder:
        _onForwarder(p, node);
      case PortNum.atakPluginV2:
        final e = TakPacketV2.decode(p.payload, sourceName: '!${node.hexId}');
        if (e == null || e.uid == selfUid) return;
        _takNodes.add(p.from);
        onEvent(e);
      case PortNum.atakPlugin:
        final e = TakPacket.decode(p.payload, fromNode: p.from, selfUid: selfUid, roomFor: chatRoomFor);
        if (e == null || e.uid == selfUid) {
          _log('  TAK packet not used: ${e == null ? 'not for us, a receipt, or unreadable' : 'our own'}');
          return;
        }
        if (e.isChat && _seenChat(e)) {
          _log('  chat dropped as a repeat');
          return;
        }
        _log('  TAK ${e.isChat ? 'chat' : 'position'} taken');
        _takNodes.add(p.from);
        onEvent(e);
      case PortNum.position:
        node.position = MeshPosition.decode(ProtoReader(p.payload)) ?? node.position;
        _emitNode(node);
      case PortNum.nodeInfo:
        node.user = MeshUser.decode(ProtoReader(p.payload));
    }
    nodesRevision.value++;
  }

  final Set<int> _takNodes = {};

  final FountainReceiver _incoming = FountainReceiver();

  /// Fountain transfers we sent that nobody has confirmed yet.
  final Map<int, Completer<void>> _unconfirmed = {};

  /// Map items arrive on the forwarder port, either whole in one packet or
  /// as fountain-coded blocks.
  void _onForwarder(MeshPacket p, MeshNode node) {
    final d = p.payload;
    if (d.isEmpty) return;
    if (Fountain.isFountain(d)) {
      final ack = FountainAck.parse(d);
      if (ack != null) {
        if (ack.isComplete) _unconfirmed.remove(ack.transferId)?.complete();
        return;
      }
      final block = FountainBlock.parse(d);
      if (block == null) return;
      final done = _incoming.add(block, p.from);
      if (done == null) return;
      _confirm(block.transferId, done.blocks, done.data, p.channel);
      final type = done.data[0];
      // Senders mark CoT with a zero byte or the character '0'; the other
      // kind is files, which we do not take.
      if (type == Fountain.typeCot || type == 0x30) _onCot(Uint8List.sublistView(done.data, 1), node);
      return;
    }
    // Voice frames, encrypted payloads and file-transfer notes share the port.
    if (d[0] == 0xC2 || d[0] == 0xEE || (d.length == 3 && d[0] == 0x4D && d[1] == 0x46 && d[2] == 0x54)) return;
    _onCot(d, node);
  }

  void _onCot(List<int> data, MeshNode node) {
    final e = MeshCot.decode(data, sourceName: '!${node.hexId}');
    if (e == null || e.uid == selfUid) return;
    if (e.isChat && !_chatIsForUs(e)) return;
    _takNodes.add(node.num);
    onEvent(e);
  }

  /// Everything on the radio is heard by everyone, so chat sent in full has
  /// to be checked against who it was meant for.
  bool _chatIsForUs(CotEvent e) {
    final chat = e.child('__chat');
    if (chat == null) return true;
    final deleted = chat.getAttribute('deleteChild');
    if (deleted != null) return chatRoomFor?.call(deleted) != null;
    final id = chat.getAttribute('id') ?? '';
    if (id == selfUid || id.toLowerCase().contains('all chat')) return true;
    if (chatRoomFor?.call(id) != null) return true;
    if (isTeamRoom(id) || isRoleRoom(id)) return false;
    // A group we do not have yet, or were removed from: ours if it names us.
    return chat.toXmlString().contains('"$selfUid"');
  }

  /// Tells the sender its transfer arrived. Sent twice, as acknowledgements
  /// get lost like anything else.
  Future<void> _confirm(int transferId, int blocks, Uint8List data, int onChannel) async {
    final ack = FountainAck(
        transferId: transferId, type: FountainAck.complete, received: blocks, needed: 0, hash: Fountain.hash(data));
    final packet = ToRadio.packet(portnum: PortNum.atakForwarder, payload: ack.toBytes(), channel: onChannel);
    try {
      await _transport?.send(packet);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await _transport?.send(packet);
    } catch (_) {
      // The link dropping is noticed and handled elsewhere.
    }
  }

  /// The firmware hands over both the compressed original and a decompressed
  /// copy of each chat packet; show it once.
  bool _seenChat(CotEvent e) {
    final now = DateTime.now();
    _recentChat.removeWhere((_, t) => now.difference(t) > const Duration(seconds: 30));
    final sender = e.uid.split('.').skip(1).take(1).join();
    final key = '$sender|${e.remarks}';
    if (_recentChat.containsKey(key)) return true;
    _recentChat[key] = now;
    return false;
  }

  /// Surfaces a plain Meshtastic node as a map contact.
  void _emitNode(MeshNode node) {
    final pos = node.position;
    if (!showPlainNodes || pos == null || node.num == myNodeNum || _takNodes.contains(node.num)) return;
    final now = DateTime.now().toUtc();
    final name = CotEvent.escape(node.name);
    final d = StringBuffer()
      ..write('<contact callsign="$name"/>')
      ..write('<precisionlocation altsrc="GPS" geopointsrc="Meshtastic"/>')
      ..write('<__meshtastic__ node_id="!${node.hexId}"/>');
    if (node.battery != null) d.write('<status battery="${node.battery!.clamp(0, 100)}"/>');
    onEvent(CotEvent(
      uid: 'MESHTASTIC-${node.hexId.toUpperCase()}',
      type: 'a-f-G-E-S',
      how: 'm-g',
      lat: pos.lat,
      lon: pos.lon,
      hae: pos.altitude?.toDouble() ?? CotEvent.unknownValue,
      ce: 50,
      time: now,
      start: now,
      stale: now.add(const Duration(minutes: 30)),
      detailXml: d.toString(),
      source: CotSource.meshtastic,
      sourceName: '!${node.hexId}',
    ));
  }

  /// Sends a position report or chat message over the mesh. Returns a reason
  /// when it could not be sent, or null on success. Chat normally goes as one
  /// compact packet; with [full], or when it is too long for that, it goes as
  /// the whole CoT event over several.
  Future<String?> send(CotEvent e, {bool full = false}) async {
    final t = _transport;
    if (t == null || !isConnected) return 'radio not connected';
    if (full && e.isChat) {
      _log('tx chat in full on the forwarder port (not readable by clients that only take TAK packets)');
      return sendCot(e);
    }
    final payload = TakPacket.encode(e, selfUid: selfUid, selfCallsign: selfCallsign());
    if (payload == null) return 'this item type cannot be sent over Meshtastic';
    if (payload.length > maxPayload) return e.isChat ? sendCot(e) : 'too long for a LoRa packet';
    try {
      await t.send(ToRadio.packet(portnum: PortNum.atakPlugin, payload: payload, channel: channel));
      _log('tx TAK ${e.isChat ? 'chat' : 'position'} port=${PortNum.atakPlugin} ch=$channel len=${payload.length}');
      return null;
    } catch (err) {
      _log('tx FAILED: $err');
      _dropped('$err', _generation);
      return '$err';
    }
  }

  /// Largest map item sent as a fountain transfer, in source blocks (about
  /// 2 kB compressed). Beyond this it would hog the channel.
  static const int maxFountainBlocks = 10;

  /// Pause between the packets of one transfer, so the radio's queue keeps up.
  static const Duration blockSpacing = Duration(milliseconds: 400);

  /// How long to wait for someone to confirm a transfer before sending more.
  static const Duration confirmWait = Duration(seconds: 30);

  /// Sends a map item (a marker, or the notice that one was deleted) over the
  /// mesh the way the Meshtastic ATAK plugin does. Returns a reason when it
  /// could not be sent, or null on success.
  Future<String?> sendCot(CotEvent e) async {
    final t = _transport;
    if (t == null || !isConnected) return 'radio not connected';
    final gen = _generation;
    final full = MeshCot.compress(MeshCot.compactXml(e));
    var single = full.length <= MeshCot.maxSinglePacket ? full : null;
    // Chat needs every part of its detail.
    if (single == null && !e.isChat) {
      final small = MeshCot.compress(MeshCot.compactXml(e, minimal: true));
      if (small.length <= MeshCot.maxSinglePacket) single = small;
    }
    try {
      if (single != null) {
        await t.send(ToRadio.packet(portnum: PortNum.atakForwarder, payload: single, channel: channel));
        return null;
      }
      final data = Uint8List.fromList([Fountain.typeCot, ...full]);
      final k = Fountain.blockCount(data.length);
      if (k > maxFountainBlocks) return 'too large to send over the radio';
      final id = Random().nextInt(0x1000000);
      final n = Fountain.sendCount(k);
      final confirmed = _unconfirmed[id] = Completer<void>();
      await _sendBlocks(t, Fountain.encode(data, id, count: n));
      // If nobody confirms, send a second, different set of blocks once: a
      // receiver that missed some of the first can finish from these.
      unawaited(() async {
        await Future.any([confirmed.future, Future<void>.delayed(confirmWait)]);
        try {
          if (!confirmed.isCompleted && gen == _generation && isConnected) {
            await _sendBlocks(t, Fountain.encode(data, id, from: n, count: n));
            await Future.any([confirmed.future, Future<void>.delayed(confirmWait)]);
          }
        } catch (_) {
          // Best effort; the first round already went out.
        } finally {
          _unconfirmed.remove(id);
        }
      }());
      return null;
    } catch (err) {
      _dropped('$err', gen);
      return '$err';
    }
  }

  Future<void> _sendBlocks(MeshTransport t, List<FountainBlock> blocks) async {
    for (final b in blocks) {
      await t.send(ToRadio.packet(portnum: PortNum.atakForwarder, payload: b.toBytes(), channel: channel));
      await Future<void>.delayed(blockSpacing);
    }
  }

  /// Sends admin messages to the connected radio, in order.
  Future<String?> _admin(List<Uint8List> Function(int myNodeNum) build) async {
    final t = _transport;
    final me = myNodeNum;
    if (t == null || !isConnected) return 'radio not connected';
    if (me == null) return 'still reading the radio\'s details, try again in a moment';
    try {
      for (final m in build(me)) {
        await t.send(m);
      }
      return null;
    } catch (err) {
      _dropped('$err', _generation);
      return '$err';
    }
  }

  static const String _notRead = 'still reading the radio\'s settings, try again in a moment';

  /// Tells the connected radio to restart, power off or reset. Returns a
  /// reason when the command could not be sent, or null on success.
  Future<String?> command(RadioCommand command) async {
    final me = myNodeNum;
    final problem = await _admin((me) => [ToRadio.admin(command, myNodeNum: me)]);
    if (problem != null) return problem;
    if (command == RadioCommand.resetNodeDb || command == RadioCommand.factoryReset) {
      nodes.removeWhere((node, _) => node != me);
      _takNodes.clear();
      nodesRevision.value++;
    }
    return null;
  }

  /// Changes the radio's region and/or modem preset. The radio restarts to
  /// apply it.
  Future<String?> setLora({int? region, int? modemPreset}) async {
    final current = lora;
    if (current == null) return _notRead;
    final next = current.copyWith(region: region, modemPreset: modemPreset);
    final problem = await _admin((me) => [ToRadio.adminMessage(ToRadio.setLora(next), myNodeNum: me)]);
    if (problem != null) return problem;
    lora = next;
    nodesRevision.value++;
    return null;
  }

  /// Writes one channel slot. Takes effect without a restart.
  Future<String?> setChannel(MeshChannel channel) async {
    if (channels.isEmpty) return _notRead;
    final problem = await _admin((me) => [ToRadio.adminMessage(ToRadio.setChannel(channel), myNodeNum: me)]);
    if (problem != null) return problem;
    channels[channel.index] = channel;
    nodesRevision.value++;
    return null;
  }

  /// Puts the channel list back the way a radio ships: one primary channel
  /// with no name and the public default key, every other slot empty. Region
  /// and modem preset are left alone. The radio restarts to apply it.
  Future<String?> resetChannels() async {
    if (channels.isEmpty) return _notRead;
    final next = [
      MeshChannel(index: 0, role: ChannelRole.primary, psk: MeshChannel.defaultPsk),
      for (var i = 1; i < MeshChannel.maxChannels; i++) MeshChannel(index: i),
    ];
    final problem = await _admin((me) => [
          ToRadio.adminMessage(ToRadio.beginEdit(), myNodeNum: me),
          for (final c in next) ToRadio.adminMessage(ToRadio.setChannel(c), myNodeNum: me),
          ToRadio.adminMessage(ToRadio.commitEdit(), myNodeNum: me),
        ]);
    if (problem != null) return problem;
    for (final c in next) {
      channels[c.index] = c;
    }
    nodesRevision.value++;
    return null;
  }

  /// Applies channels from a share link. With [replace] they become the
  /// radio's whole channel list, and the link's modem preset is adopted so we
  /// end up on the same frequency slot as whoever shared it; otherwise they
  /// are added to free slots. The radio restarts to apply it.
  Future<String?> applyShared(SharedChannels shared, {required bool replace}) async {
    if (channels.isEmpty) return _notRead;
    final next = <MeshChannel>[];
    LoraConfig? nextLora;
    if (replace) {
      for (var i = 0; i < MeshChannel.maxChannels; i++) {
        next.add(i < shared.settings.length
            ? MeshChannel.fromSettings(i, i == 0 ? ChannelRole.primary : ChannelRole.secondary, shared.settings[i])
            : MeshChannel(index: i));
      }
      final theirs = shared.lora;
      final ours = lora;
      if (theirs != null && ours != null && theirs.usePreset) {
        // Keep our own region unless it was never set.
        nextLora = ours.copyWith(
            modemPreset: theirs.modemPreset, region: ours.region == 0 && theirs.region != 0 ? theirs.region : null);
      }
    } else {
      final free = [
        for (var i = 1; i < MeshChannel.maxChannels; i++)
          if (!(channels[i]?.isActive ?? false)) i
      ];
      for (final s in shared.settings) {
        final c = MeshChannel.fromSettings(0, ChannelRole.secondary, s);
        final have = channels.values.any((x) => x.isActive && x.name == c.name && listEquals(x.psk, c.psk));
        if (have) continue;
        if (free.isEmpty) return 'the radio has no free channel slots';
        next.add(c.copyWith(index: free.removeAt(0)));
      }
      if (next.isEmpty) return 'the radio already has these channels';
    }
    final problem = await _admin((me) => [
          ToRadio.adminMessage(ToRadio.beginEdit(), myNodeNum: me),
          for (final c in next) ToRadio.adminMessage(ToRadio.setChannel(c), myNodeNum: me),
          if (nextLora != null) ToRadio.adminMessage(ToRadio.setLora(nextLora), myNodeNum: me),
          ToRadio.adminMessage(ToRadio.commitEdit(), myNodeNum: me),
        ]);
    if (problem != null) return problem;
    for (final c in next) {
      channels[c.index] = c;
    }
    if (nextLora != null) lora = nextLora;
    nodesRevision.value++;
    return null;
  }
}
