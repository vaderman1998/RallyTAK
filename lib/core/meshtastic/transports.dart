import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:usb_serial/usb_serial.dart';

import 'mesh_proto.dart';

/// A link to one Meshtastic radio. Carries whole `ToRadio` / `FromRadio`
/// protobufs; each transport handles its own framing.
abstract class MeshTransport {
  /// Complete `FromRadio` protobufs. Closes (or errors) when the link drops.
  Stream<Uint8List> get fromRadio;

  Future<void> connect();
  Future<void> send(Uint8List toRadio);
  Future<void> close();

  /// Stream interfaces need periodic traffic or the radio drops the client.
  bool get needsHeartbeat;
}

/// A radio found by scanning.
class RadioCandidate {
  RadioCandidate(this.address, this.name);
  final String address;
  final String name;
}

// ---------------------------------------------------------------------------
// Bluetooth LE
// ---------------------------------------------------------------------------

class BleTransport implements MeshTransport {
  BleTransport(this.remoteId);

  static final Guid serviceUuid = Guid('6ba1b218-15a8-461f-9fa8-5dcae273eafd');
  static final Guid toRadioUuid = Guid('f75c76d2-129e-4dad-a1dd-7866124401e7');
  static final Guid fromRadioUuid = Guid('2c55e69e-4993-11ed-b878-0242ac120002');
  static final Guid fromNumUuid = Guid('ed9da18c-a800-4f66-a670-aa7547e34453');

  final String remoteId;
  final StreamController<Uint8List> _out = StreamController<Uint8List>();
  BluetoothDevice? _device;
  BluetoothCharacteristic? _toRadio;
  BluetoothCharacteristic? _fromRadio;
  StreamSubscription<List<int>>? _notifySub;
  StreamSubscription<BluetoothConnectionState>? _stateSub;
  bool _draining = false;
  bool _drainAgain = false;
  bool _closed = false;

  @override
  Stream<Uint8List> get fromRadio => _out.stream;

  @override
  bool get needsHeartbeat => false;

  /// Scans for radios advertising the Meshtastic service.
  static Stream<List<RadioCandidate>> scan({Duration timeout = const Duration(seconds: 12)}) async* {
    await FlutterBluePlus.startScan(withServices: [serviceUuid], timeout: timeout);
    yield* FlutterBluePlus.scanResults.map((results) => results
        .map((r) => RadioCandidate(
            r.device.remoteId.str,
            r.advertisementData.advName.isNotEmpty
                ? r.advertisementData.advName
                : (r.device.platformName.isNotEmpty ? r.device.platformName : r.device.remoteId.str)))
        .toList());
  }

  static Future<void> stopScan() => FlutterBluePlus.stopScan();

  @override
  Future<void> connect() async {
    final device = BluetoothDevice.fromId(remoteId);
    _device = device;
    await device.connect(
      // flutter_blue_plus is free for personal/nonprofit use only; a
      // commercial release needs its paid licence (License.commercial).
      license: License.nonprofit,
      timeout: const Duration(seconds: 20),
      mtu: Platform.isAndroid ? 512 : null,
    );
    _stateSub = device.connectionState.listen((s) {
      if (s == BluetoothConnectionState.disconnected) _finish();
    });
    final services = await device.discoverServices();
    final service = services.where((s) => s.uuid == serviceUuid).firstOrNull;
    if (service == null) throw StateError('This device is not a Meshtastic radio');
    BluetoothCharacteristic find(Guid id) => service.characteristics.firstWhere((c) => c.uuid == id,
        orElse: () => throw StateError('Radio is missing a Meshtastic characteristic'));
    _toRadio = find(toRadioUuid);
    _fromRadio = find(fromRadioUuid);
    final fromNum = find(fromNumUuid);
    _notifySub = fromNum.onValueReceived.listen((_) => _drain());
    await fromNum.setNotifyValue(true);
  }

  /// Reads queued packets until the radio returns an empty one.
  Future<void> _drain() async {
    if (_draining) {
      _drainAgain = true;
      return;
    }
    _draining = true;
    try {
      do {
        _drainAgain = false;
        while (!_closed) {
          final data = await _fromRadio!.read();
          if (data.isEmpty) break;
          _out.add(Uint8List.fromList(data));
        }
      } while (_drainAgain && !_closed);
    } catch (e) {
      if (!_closed) _out.addError(e);
      _finish();
    } finally {
      _draining = false;
    }
  }

  @override
  Future<void> send(Uint8List toRadio) async {
    // An iPhone settles on a smaller packet size than we ask Android for, and
    // a message longer than that is refused unless sent as a long write.
    final room = (_device?.mtuNow ?? 23) - 3;
    if (kDebugMode) debugPrint('MT| ble write ${toRadio.length} bytes, room for $room');
    await _toRadio!.write(toRadio, withoutResponse: false, allowLongWrite: toRadio.length > room);
    // The reply to a request is queued on fromRadio; fetch it.
    unawaited(_drain());
  }

  void _finish() {
    if (_closed) return;
    _closed = true;
    _notifySub?.cancel();
    _stateSub?.cancel();
    _out.close();
  }

  @override
  Future<void> close() async {
    _finish();
    try {
      await _device?.disconnect();
    } catch (_) {}
  }
}

// ---------------------------------------------------------------------------
// TCP (WiFi / Ethernet radios, port 4403)
// ---------------------------------------------------------------------------

class TcpTransport implements MeshTransport {
  TcpTransport(String address) {
    final parts = address.split(':');
    host = parts.first.trim();
    port = parts.length > 1 ? int.tryParse(parts[1].trim()) ?? defaultPort : defaultPort;
  }

  static const int defaultPort = 4403;

  late final String host;
  late final int port;
  final StreamController<Uint8List> _out = StreamController<Uint8List>();
  final StreamFramer _framer = StreamFramer();
  Socket? _socket;

  @override
  Stream<Uint8List> get fromRadio => _out.stream;

  @override
  bool get needsHeartbeat => true;

  @override
  Future<void> connect() async {
    final s = await Socket.connect(host, port, timeout: const Duration(seconds: 10));
    s.setOption(SocketOption.tcpNoDelay, true);
    _socket = s;
    s.listen(
      (data) => _framer.add(data).forEach(_out.add),
      onError: (Object e) {
        if (!_out.isClosed) _out.addError(e);
        _out.close();
      },
      onDone: () {
        if (!_out.isClosed) _out.close();
      },
      cancelOnError: true,
    );
  }

  @override
  Future<void> send(Uint8List toRadio) async {
    _socket!.add(StreamFramer.frame(toRadio));
    await _socket!.flush();
  }

  @override
  Future<void> close() async {
    _socket?.destroy();
    if (!_out.isClosed) await _out.close();
  }
}

// ---------------------------------------------------------------------------
// USB serial (Android only)
// ---------------------------------------------------------------------------

class UsbTransport implements MeshTransport {
  UsbTransport(this.deviceKey);

  /// `vid:pid` of the radio's USB interface, or empty for the first device.
  final String deviceKey;
  final StreamController<Uint8List> _out = StreamController<Uint8List>();
  final StreamFramer _framer = StreamFramer();
  UsbPort? _port;
  StreamSubscription<Uint8List>? _sub;

  @override
  Stream<Uint8List> get fromRadio => _out.stream;

  @override
  bool get needsHeartbeat => true;

  static String keyOf(UsbDevice d) => '${d.vid}:${d.pid}';

  static Future<List<RadioCandidate>> list() async {
    if (!Platform.isAndroid) return [];
    final devices = await UsbSerial.listDevices();
    return devices
        .map((d) => RadioCandidate(keyOf(d), d.productName ?? d.manufacturerName ?? 'USB device ${keyOf(d)}'))
        .toList();
  }

  @override
  Future<void> connect() async {
    if (!Platform.isAndroid) throw UnsupportedError('USB serial is only available on Android');
    final devices = await UsbSerial.listDevices();
    if (devices.isEmpty) throw StateError('No USB device attached');
    final device = devices.firstWhere((d) => keyOf(d) == deviceKey, orElse: () => devices.first);
    final port = await device.create();
    if (port == null || !await port.open()) {
      throw StateError('Could not open the USB device (permission denied?)');
    }
    _port = port;
    await port.setDTR(true);
    await port.setRTS(true);
    await port.setPortParameters(115200, UsbPort.DATABITS_8, UsbPort.STOPBITS_1, UsbPort.PARITY_NONE);
    _sub = port.inputStream?.listen(
      (data) => _framer.add(data).forEach(_out.add),
      onError: (Object e) {
        if (!_out.isClosed) _out.addError(e);
        _out.close();
      },
      onDone: () {
        if (!_out.isClosed) _out.close();
      },
    );
    // Wake the radio's serial console out of any sleep/log state.
    await port.write(Uint8List.fromList(List.filled(32, StreamFramer.start2)));
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }

  @override
  Future<void> send(Uint8List toRadio) async {
    await _port!.write(StreamFramer.frame(toRadio));
  }

  @override
  Future<void> close() async {
    await _sub?.cancel();
    try {
      await _port?.close();
    } catch (_) {}
    if (!_out.isClosed) await _out.close();
  }
}
