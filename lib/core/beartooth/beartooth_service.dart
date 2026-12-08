import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:uuid/uuid.dart';

import '../cot/cot_builders.dart';
import '../cot/cot_event.dart';
import '../tak/tak_connection.dart' show LinkState;
import 'beartooth_proto.dart';

/// Debug builds write the radio traffic to the system log, so a session with
/// a real radio can be read back. Release builds write nothing.
void _log(String line) {
  if (kDebugMode) debugPrint('BT| $line');
}

String _hex(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

final Set<String> _loggedScan = {};

/// A Bluetooth device that might be a Beartooth radio.
class BeartoothCandidate {
  BeartoothCandidate(this.address, this.name, this.likely);
  final String address;
  final String name;

  /// It offers the serial service the radio talks over, or is named like one.
  final bool likely;
}

/// Somebody heard over the radio.
class BeartoothPeer {
  BeartoothPeer(this.uid, this.name, this.lastHeard);
  final String uid;
  String name;
  DateTime lastHeard;
}

/// The Bluetooth link to one radio: a serial-style service carrying a plain
/// stream of bytes each way.
class BeartoothLink {
  BeartoothLink(this.remoteId);

  static final Guid serviceUuid = Guid('6e400001-b5a3-f393-e0a9-e50e24dcca9e');
  static final Guid toRadioUuid = Guid('6e400002-b5a3-f393-e0a9-e50e24dcca9e');
  static final Guid fromRadioUuid = Guid('6e400003-b5a3-f393-e0a9-e50e24dcca9e');

  final String remoteId;
  final StreamController<Uint8List> _out = StreamController<Uint8List>();
  BluetoothDevice? _device;
  BluetoothCharacteristic? _toRadio;
  StreamSubscription<List<int>>? _notifySub;
  StreamSubscription<BluetoothConnectionState>? _stateSub;
  int _chunk = 20;
  bool _withoutResponse = false;
  bool _closed = false;
  Future<void> _queue = Future<void>.value();

  /// Bytes from the radio, in whatever pieces Bluetooth delivers them.
  Stream<Uint8List> get fromRadio => _out.stream;

  /// Nearby Bluetooth devices, the likely radios first.
  static Stream<List<BeartoothCandidate>> scan({Duration timeout = const Duration(seconds: 12)}) async* {
    await FlutterBluePlus.startScan(timeout: timeout);
    yield* FlutterBluePlus.scanResults.map((results) {
      final found = <BeartoothCandidate>[];
      for (final r in results) {
        final name = r.advertisementData.advName.isNotEmpty ? r.advertisementData.advName : r.device.platformName;
        final offers = r.advertisementData.serviceUuids.contains(serviceUuid);
        final named = name.toLowerCase().contains('beartooth');
        if (name.isNotEmpty && _loggedScan.add(r.device.remoteId.str)) {
          _log('scan ${r.device.remoteId.str} "$name" rssi=${r.rssi} services=${r.advertisementData.serviceUuids} '
              'mfr=${r.advertisementData.manufacturerData.map((k, v) => MapEntry(k.toRadixString(16), _hex(v)))}');
        }
        // The unnamed ones are mostly beacons and earbuds.
        if (name.isEmpty && !offers) continue;
        found.add(BeartoothCandidate(r.device.remoteId.str, name.isEmpty ? r.device.remoteId.str : name, offers || named));
      }
      return found..sort((a, b) => a.likely == b.likely ? a.name.compareTo(b.name) : (a.likely ? -1 : 1));
    });
  }

  static Future<void> stopScan() => FlutterBluePlus.stopScan();

  Future<void> connect() async {
    final device = BluetoothDevice.fromId(remoteId);
    _device = device;
    await device.connect(
      // flutter_blue_plus is free for personal/nonprofit use only; a
      // commercial release needs its paid licence (License.commercial).
      license: License.nonprofit,
      timeout: const Duration(seconds: 20),
      mtu: Platform.isAndroid ? 247 : null,
    );
    _stateSub = device.connectionState.listen((s) {
      if (s == BluetoothConnectionState.disconnected) _finish();
    });
    final services = await device.discoverServices();
    for (final s in services) {
      _log('service ${s.uuid}');
      for (final c in s.characteristics) {
        final p = c.properties;
        _log('  char ${c.uuid}${p.read ? ' read' : ''}${p.write ? ' write' : ''}'
            '${p.writeWithoutResponse ? ' writeNoRsp' : ''}${p.notify ? ' notify' : ''}${p.indicate ? ' indicate' : ''}');
      }
    }
    final service = services.where((s) => s.uuid == serviceUuid).firstOrNull;
    if (service == null) throw StateError('This device does not offer the Beartooth data service');
    BluetoothCharacteristic find(Guid id) => service.characteristics
        .firstWhere((c) => c.uuid == id, orElse: () => throw StateError('The radio is missing part of its data service'));
    final to = _toRadio = find(toRadioUuid);
    final from = find(fromRadioUuid);
    _withoutResponse = !to.properties.write && to.properties.writeWithoutResponse;
    _chunk = (device.mtuNow - 3).clamp(20, 244);
    _notifySub = from.onValueReceived.listen((d) {
      _log('rx ${d.length} ${_hex(d)}');
      _out.add(Uint8List.fromList(d));
    });
    await from.setNotifyValue(true);
    _log('ready mtu=${device.mtuNow} chunk=$_chunk withoutResponse=$_withoutResponse');
  }

  /// Writes [data] in pieces the link can take. Calls are kept in order, so
  /// two messages never interleave.
  Future<void> send(Uint8List data) {
    final done = _queue.then((_) async {
      for (var i = 0; i < data.length; i += _chunk) {
        final end = i + _chunk > data.length ? data.length : i + _chunk;
        _log('tx ${end - i} ${_hex(data.sublist(i, end))}');
        await _toRadio!.write(data.sublist(i, end), withoutResponse: _withoutResponse);
      }
    });
    _queue = done.catchError((Object _) {});
    return done;
  }

  void _finish() {
    if (_closed) return;
    _closed = true;
    _notifySub?.cancel();
    _stateSub?.cancel();
    _out.close();
  }

  Future<void> close() async {
    _finish();
    try {
      await _device?.disconnect();
    } catch (_) {}
  }
}

class _Assembly {
  _Assembly(this.started);
  final DateTime started;
  final Map<int, Uint8List> pieces = {};
}

/// Owns the link to a Beartooth radio: positions, text and map points each
/// way, and reconnection. Voice, files, radio settings and encrypted
/// networks are not handled.
class BeartoothService {
  BeartoothService({required this.selfUid, required this.selfCallsign, required this.onEvent});

  final String selfUid;
  String Function() selfCallsign;
  final void Function(CotEvent event) onEvent;

  final ValueNotifier<LinkState> state = ValueNotifier(LinkState.disabled);
  final ValueNotifier<String?> lastError = ValueNotifier(null);

  /// Bumped whenever [peers] or the counters change.
  final ValueNotifier<int> revision = ValueNotifier(0);
  final Map<String, BeartoothPeer> peers = {};

  /// Messages read since connecting, and how many of them were of kinds this
  /// app does not use.
  int received = 0;
  int ignored = 0;

  BeartoothLink? _link;
  StreamSubscription<Uint8List>? _sub;
  Timer? _retry;
  String _address = '';
  bool _wanted = false;
  int _generation = 0;
  final BtFramer _framer = BtFramer();
  int _frameId = 0;

  /// Map items arriving in pieces, by sender and message id.
  final Map<String, _Assembly> _partial = {};

  /// A map item needing more pieces than this is not sent: each piece is a
  /// radio packet, and the channel is shared.
  static const int maxPieces = 12;
  final Set<String> _seen = {};
  final Map<String, Uint8List> _sent = {};

  bool get isConnected => state.value == LinkState.connected;

  /// Connects to the radio at Bluetooth [address] and keeps the link up
  /// until [disconnect].
  Future<void> connect(String address) async {
    await disconnect();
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

  Future<void> _dial() async {
    if (!_wanted) return;
    final gen = ++_generation;
    state.value = LinkState.connecting;
    try {
      final link = BeartoothLink(_address);
      _link = link;
      await link.connect();
      if (gen != _generation) {
        await link.close();
        return;
      }
      _framer.reset();
      received = ignored = 0;
      _sub = link.fromRadio.listen(
        _onBytes,
        onError: (Object e) => _dropped('$e', gen),
        onDone: () => _dropped('radio disconnected', gen),
      );
      lastError.value = null;
      state.value = LinkState.connected;
    } catch (e) {
      _log('connect failed: $e');
      _dropped(e is StateError ? e.message : '$e', gen);
    }
  }

  void _dropped(String reason, int gen) {
    if (gen != _generation) return;
    _log('dropped: $reason');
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
    final sub = _sub;
    final link = _link;
    _sub = null;
    _link = null;
    await sub?.cancel();
    await link?.close();
  }

  void _onBytes(Uint8List chunk) {
    for (final contents in _framer.add(chunk)) {
      final frame = BtFrame.message(contents);
      if (frame == null) {
        // The radio's own reports, such as how a send went.
        _log('radio frame ${_hex(contents)}');
        continue;
      }
      try {
        final m = BtMessage.decode(frame);
        _log('msg type=${m.type} from="${m.senderName}"/${m.senderUid} to=${m.targetUid} id=${m.messageId} '
            'text=${m.text.length} geo=${m.geo.length} loc=${m.loc.length} alt=${m.alt.length} '
            'cotEve=${m.cotEvent.length} radio=${BtFrame.radioAddress(contents)} '
            'cot=${m.cot == null ? '-' : '${m.cot!.type}/${m.cot!.coords.length}'} count=${m.count} flag=${m.flag} '
            'frame=${frame.length}');
        onMessage(m);
      } catch (e) {
        _log('undecodable frame ${frame.length}: $e');
        ignored++;
      }
    }
    revision.value++;
  }

  /// Acts on one message from the radio.
  @visibleForTesting
  void onMessage(BtMessage m) {
    received++;
    final uid = BeartoothCodec.uidOf(m);
    if (uid == null || uid == selfUid) return;
    final peer = peers.putIfAbsent(uid, () => BeartoothPeer(uid, m.senderName, DateTime.now()))
      ..lastHeard = DateTime.now();
    if (m.senderName.isNotEmpty) peer.name = m.senderName;

    switch (m.type) {
      case BtType.loc:
        final e = BeartoothCodec.positionEvent(m);
        e == null ? ignored++ : onEvent(e);
      case BtType.text:
        if (_duplicate(uid, m)) return;
        final e = BeartoothCodec.chatEvent(m, selfUid: selfUid);
        if (e != null) onEvent(e);
        // The Beartooth plugin acknowledges chat to everyone as well.
        if (e != null) _acknowledge(m, uid);
      case BtType.geo:
        final e = BeartoothCodec.pinEvent(m);
        e == null ? ignored++ : onEvent(e);
      case BtType.cot when m.count > 0 && m.cotEvent.isNotEmpty:
        final whole = _collect(uid, m);
        if (whole == null) return;
        if (_duplicate(uid, m)) return;
        final e = BeartoothCodec.wholeEvent(whole, sourceName: peer.name);
        e == null ? ignored++ : onEvent(e);
      case BtType.cot:
        if (_duplicate(uid, m)) return;
        final e = BeartoothCodec.cotEvent(m);
        e == null ? ignored++ : onEvent(e);
        if (m.targetUid == selfUid) _acknowledge(m, uid);
      case BtType.resend:
        // Everything we send fits one message, so "send it again" means all of it.
        final again = _sent[m.resendId.isEmpty ? m.messageId : m.resendId];
        if (again != null) _link?.send(again).catchError((Object _) {});
      case BtType.ack:
        break;
      default:
        ignored++;
    }
  }

  /// The radio network repeats messages until they are acknowledged.
  bool _duplicate(String uid, BtMessage m) {
    if (m.messageId.isEmpty) return false;
    if (_seen.length > 500) _seen.clear();
    return !_seen.add('$uid|${m.messageId}');
  }

  /// Keeps one piece of a map item; returns the whole once every piece is in.
  Uint8List? _collect(String uid, BtMessage m) {
    final total = BeartoothCodec.piecesOf(m.messageId);
    if (total < 1 || total > 64 || m.count > total) {
      ignored++;
      return null;
    }
    final now = DateTime.now();
    _partial.removeWhere((_, a) => now.difference(a.started).inSeconds > 60);
    if (_partial.length > 16) _partial.remove(_partial.keys.first);
    final key = '$uid|${m.messageId}';
    final a = _partial.putIfAbsent(key, () => _Assembly(now));
    a.pieces[m.count] = m.cotEvent;
    if (a.pieces.length < total) return null;
    _partial.remove(key);
    return Uint8List.fromList([for (var i = 1; i <= total; i++) ...a.pieces[i]!]);
  }

  void _acknowledge(BtMessage m, String sender) {
    if (m.messageId.isEmpty) return;
    final ack = BeartoothCodec.ack(
        uid: selfUid,
        callsign: selfCallsign(),
        messageId: m.messageId,
        to: m.toEveryone ? BtMessage.everyone : sender);
    _link?.send(ack.toFrame(frameId: _frameId = _frameId % 255 + 1)).catchError((Object _) {});
  }

  Future<String?> _send(BtMessage m) async {
    final link = _link;
    if (link == null || !isConnected) return 'radio not connected';
    if (m.toBytes().length > BeartoothCodec.maxMessage) return 'too long for one radio packet';
    _frameId = _frameId % 255 + 1;
    final frame = m.toFrame(frameId: _frameId);
    if (_sent.length >= 20) _sent.remove(_sent.keys.first);
    _sent[m.messageId] = frame;
    try {
      await link.send(frame);
      return null;
    } catch (err) {
      _dropped('$err', _generation);
      return '$err';
    }
  }

  /// Sends our own position. Returns a reason when it could not be sent, or
  /// null on success.
  Future<String?> sendPosition(CotEvent sa) => _send(BeartoothCodec.position(
        uid: selfUid,
        callsign: selfCallsign(),
        messageId: const Uuid().v4().replaceAll('-', ''),
        lat: sa.lat,
        lon: sa.lon,
        hae: sa.hasAltitude ? sa.hae : null,
        team: sa.attr('__group', 'name') ?? 'Cyan',
        role: sa.attr('__group', 'role') ?? 'Team Member',
      ));

  /// Sends a chat message to everyone or to one person. Rooms and groups
  /// have no counterpart here.
  Future<String?> sendChat(CotEvent e) {
    final msg = parseChat(e, selfUid: selfUid);
    if (msg == null) return Future.value('not a chat message');
    if (msg.kind != ChatKind.everyone && msg.kind != ChatKind.direct) {
      return Future.value('rooms and groups cannot be sent over Beartooth');
    }
    return _send(BeartoothCodec.chat(
      uid: selfUid,
      callsign: selfCallsign(),
      messageId: msg.id,
      text: msg.text,
      toUid: msg.isGroup ? '' : msg.conversationId,
    ));
  }

  /// Sends a map item whole, the way ATAK's Beartooth plugin does: in as
  /// many radio packets as it needs, up to [maxPieces].
  Future<String?> sendCot(CotEvent e) async {
    if (!isConnected) return 'radio not connected';
    final pieces = BeartoothCodec.eventPieces(e, uid: selfUid, id: const Uuid().v4());
    if (pieces.length > maxPieces) return 'too large to send over Beartooth';
    for (final p in pieces) {
      final err = await _send(p);
      if (err != null) return err;
      // The plugin spaces its pieces about this far apart.
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    return null;
  }
}
