import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../cot/cot_event.dart';
import 'takproto.dart';

/// Serverless TAK on the local network: situational awareness over UDP
/// multicast (239.2.3.1:6969) and GeoChat over 224.10.10.1:17012, the same
/// groups ATAK, WinTAK and iTAK use out of the box.
///
/// Also listens for traffic addressed to this device alone (direct chat
/// messages) on TCP and UDP port 4242, and advertises that address in our
/// position report so peers know where to send it.
class MeshSa {
  MeshSa({required this.selfUid, required this.onEvent});

  static final InternetAddress saGroup = InternetAddress('239.2.3.1');
  static const int saPort = 6969;
  static final InternetAddress chatGroup = InternetAddress('224.10.10.1');
  static const int chatPort = 17012;

  /// Port ATAK uses by default for traffic addressed to a single device.
  static const int defaultDirectPort = 4242;

  /// Endpoint meaning "reachable through a TAK server only".
  static const String serverOnlyEndpoint = '*:-1:stcp';

  static const int maxDirectBytes = 1 << 20;

  static const _platform = MethodChannel('tandemtak/platform');

  final String selfUid;
  final void Function(CotEvent event) onEvent;

  final ValueNotifier<bool> running = ValueNotifier(false);
  final ValueNotifier<String?> lastError = ValueNotifier(null);

  RawDatagramSocket? _saRx;
  RawDatagramSocket? _chatRx;
  ServerSocket? _directTcp;
  RawDatagramSocket? _directUdp;

  /// Port we accept direct traffic on, or null when no port could be opened.
  int? directPort;
  final List<RawDatagramSocket> _tx = [];
  Timer? _rescan;
  String _interfaceKey = '';

  Future<void> start() async {
    if (running.value) return;
    running.value = true;
    await _bind();
    // Interfaces come and go (WiFi roaming, hotspot, USB tether): rebind when
    // the set of local addresses changes.
    _rescan = Timer.periodic(const Duration(seconds: 15), (_) async {
      final key = await _currentInterfaceKey();
      if (key != _interfaceKey) {
        await _close();
        await _bind();
      }
    });
  }

  Future<void> stop() async {
    _rescan?.cancel();
    _rescan = null;
    await _close();
    running.value = false;
  }

  Future<List<NetworkInterface>> _interfaces() async {
    try {
      return await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false);
    } catch (_) {
      return [];
    }
  }

  Future<String> _currentInterfaceKey() async {
    final list = await _interfaces();
    return list.expand((i) => i.addresses.map((a) => '${i.name}/${a.address}')).join(',');
  }

  Future<void> _bind() async {
    try {
      // Android drops inbound multicast on WiFi unless a lock is held.
      if (Platform.isAndroid) {
        await _platform.invokeMethod('acquireMulticastLock').catchError((_) => null);
      }
      final interfaces = await _interfaces();
      _interfaceKey = interfaces.expand((i) => i.addresses.map((a) => '${i.name}/${a.address}')).join(',');

      _saRx = await _listen(saGroup, saPort, interfaces);
      _chatRx = await _listen(chatGroup, chatPort, interfaces);
      await _listenDirect();

      for (final i in interfaces) {
        for (final a in i.addresses) {
          try {
            final s = await RawDatagramSocket.bind(a, 0);
            s.multicastHops = 64;
            s.multicastLoopback = false;
            s.listen((_) {}); // drain so the socket never backs up
            _tx.add(s);
          } catch (_) {
            // An interface that cannot send is skipped.
          }
        }
      }
      lastError.value = interfaces.isEmpty ? 'no network interface available' : null;
    } catch (e) {
      lastError.value = '$e';
    }
  }

  Future<RawDatagramSocket> _listen(InternetAddress group, int port, List<NetworkInterface> interfaces) async {
    final s = await RawDatagramSocket.bind(InternetAddress.anyIPv4, port, reuseAddress: true, reusePort: !Platform.isAndroid && !Platform.isWindows);
    s.readEventsEnabled = true;
    var joined = false;
    for (final i in interfaces) {
      try {
        s.joinMulticast(group, i);
        joined = true;
      } catch (_) {}
    }
    if (!joined) {
      try {
        s.joinMulticast(group);
      } catch (_) {}
    }
    _drain(s);
    return s;
  }

  void _drain(RawDatagramSocket s) {
    s.listen((event) {
      if (event != RawSocketEvent.read) return;
      Datagram? d;
      while ((d = s.receive()) != null) {
        _deliver(TakProto.decodeDatagram(d!.data, source: CotSource.meshSa, sourceName: d.address.address));
      }
    });
  }

  void _deliver(CotEvent? e) {
    if (e == null || e.isTakControl) return;
    if (e.uid == selfUid && !e.isChat) return;
    onEvent(e);
  }

  /// Opens the port peers send direct traffic to. The usual port is taken
  /// when another TAK app is running on this device, so fall back to any free
  /// one; peers use whichever port our position report advertises.
  Future<void> _listenDirect() async {
    for (final port in [defaultDirectPort, 0]) {
      try {
        final tcp = await ServerSocket.bind(InternetAddress.anyIPv4, port);
        _directTcp = tcp;
        directPort = tcp.port;
        tcp.listen(_accept, onError: (_) {});
        break;
      } catch (_) {
        // Try the next port.
      }
    }
    final port = directPort;
    if (port == null) return;
    try {
      final udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, port);
      _directUdp = udp;
      _drain(udp);
    } catch (_) {
      // TCP alone is enough: that is what we advertise.
    }
  }

  /// A peer connects, writes one or more events, and closes.
  void _accept(Socket s) {
    String from;
    try {
      from = s.remoteAddress.address;
    } catch (_) {
      s.destroy();
      return;
    }
    final buf = BytesBuilder(copy: false);
    var finished = false;
    Timer? timeout;
    void finish({bool deliver = true}) {
      if (finished) return;
      finished = true;
      timeout?.cancel();
      s.destroy();
      if (!deliver) return;
      for (final e in decodeDirect(buf.takeBytes(), sourceName: from)) {
        _deliver(e);
      }
    }

    timeout = Timer(const Duration(seconds: 10), finish);
    s.listen((chunk) {
      buf.add(chunk);
      if (buf.length > maxDirectBytes) finish(deliver: false);
    }, onDone: finish, onError: (_) => finish(deliver: false), cancelOnError: true);
  }

  /// Decodes what a peer wrote to our direct port: one protobuf-framed
  /// message, or one or more XML events back to back.
  static List<CotEvent> decodeDirect(List<int> data, {String? sourceName}) {
    if (data.isEmpty) return const [];
    if (data[0] == TakProto.magic) {
      final e = TakProto.decodeDatagram(data, source: CotSource.meshSa, sourceName: sourceName);
      return e == null ? const [] : [e];
    }
    const end = '</event>';
    final text = utf8.decode(data, allowMalformed: true);
    final out = <CotEvent>[];
    var from = 0;
    while (true) {
      final i = text.indexOf(end, from);
      if (i < 0) break;
      final e =
          CotEvent.tryParse(text.substring(from, i + end.length), source: CotSource.meshSa, sourceName: sourceName);
      if (e != null) out.add(e);
      from = i + end.length;
    }
    return out;
  }

  /// Where to send traffic meant for [contact] alone, or null when it was not
  /// heard on the local network or does not accept direct traffic.
  static ({String host, int port, bool udp})? directAddress(CotEvent contact) {
    if (contact.source != CotSource.meshSa) return null;
    final parts = (contact.endpoint ?? '').split(':');
    if (parts.length != 3) return null;
    final port = int.tryParse(parts[1]);
    final proto = parts[2].toLowerCase();
    if (port == null || port <= 0 || port > 65535 || (proto != 'tcp' && proto != 'udp')) return null;
    // The address the report actually came from is more reliable than the one
    // the sender believes it has.
    final host = contact.sourceName ?? parts[0];
    if (host.isEmpty || host == '*') return null;
    return (host: host, port: port, udp: proto == 'udp');
  }

  Future<void> _close() async {
    _saRx?.close();
    _chatRx?.close();
    _saRx = null;
    _chatRx = null;
    try {
      await _directTcp?.close();
    } catch (_) {}
    _directUdp?.close();
    _directTcp = null;
    _directUdp = null;
    directPort = null;
    for (final s in _tx) {
      s.close();
    }
    _tx.clear();
    if (Platform.isAndroid) {
      await _platform.invokeMethod('releaseMulticastLock').catchError((_) => null);
    }
  }

  /// Broadcasts [e] to the SA group, or the chat group for GeoChat.
  void send(CotEvent e) {
    if (!running.value) return;
    final data = TakProto.encodeMesh(e);
    final group = e.isChat ? chatGroup : saGroup;
    final port = e.isChat ? chatPort : saPort;
    for (final s in _tx) {
      try {
        s.send(data, group, port);
      } catch (_) {}
    }
  }

  /// Broadcasts our position report. [build] is called once per network
  /// interface with the endpoint peers on that network should use to reach us
  /// directly.
  void sendSelf(CotEvent Function(String endpoint) build) {
    if (!running.value) return;
    final port = directPort;
    for (final s in _tx) {
      try {
        final endpoint = port == null ? serverOnlyEndpoint : '${s.address.address}:$port:tcp';
        s.send(TakProto.encodeMesh(build(endpoint)), saGroup, saPort);
      } catch (_) {}
    }
  }

  /// Sends [e] to one device. Returns false when it could not be delivered
  /// to the network (for TCP: the peer did not accept the connection).
  Future<bool> sendDirect(CotEvent e, {required String host, required int port, bool udp = false}) async {
    if (!running.value) return false;
    // Plain XML: every TAK client reads it, whatever protocol version it
    // prefers.
    final data = utf8.encode(e.toXml());
    try {
      if (udp) {
        final to = InternetAddress(host);
        var sent = false;
        for (final s in _tx) {
          sent |= s.send(data, to, port) > 0;
        }
        return sent;
      }
      final socket = await Socket.connect(host, port, timeout: const Duration(seconds: 4));
      try {
        socket.add(data);
        await socket.flush();
        await socket.close();
      } finally {
        socket.destroy();
      }
      return true;
    } catch (_) {
      return false;
    }
  }
}
