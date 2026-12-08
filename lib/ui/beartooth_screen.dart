import 'dart:async';
import 'dart:io';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/beartooth/beartooth_service.dart';
import '../core/tak/tak_connection.dart';
import 'settings_screen.dart' show IntervalTile, SectionHeader;

class BeartoothScreen extends StatefulWidget {
  const BeartoothScreen({super.key});

  @override
  State<BeartoothScreen> createState() => _BeartoothScreenState();
}

class _BeartoothScreenState extends State<BeartoothScreen> {
  List<BeartoothCandidate> _found = [];
  StreamSubscription<List<BeartoothCandidate>>? _scanSub;
  bool _scanning = false;
  bool _showAll = false;
  String? _problem;

  @override
  void dispose() {
    _scanSub?.cancel();
    if (_scanning) BeartoothLink.stopScan();
    super.dispose();
  }

  Future<void> _scan() async {
    setState(() {
      _problem = null;
      _found = [];
    });
    if (Platform.isAndroid) {
      final granted = await [Permission.bluetoothScan, Permission.bluetoothConnect].request();
      if (granted.values.any((g) => !g.isGranted)) {
        return setState(() => _problem = 'Bluetooth permission is needed to find radios. Allow it in system settings.');
      }
    }
    final adapter = await FlutterBluePlus.adapterState
        .firstWhere((s) => s != BluetoothAdapterState.unknown)
        .timeout(const Duration(seconds: 3), onTimeout: () => BluetoothAdapterState.unknown);
    if (adapter != BluetoothAdapterState.on) {
      return setState(() => _problem = 'Bluetooth is turned off.');
    }
    setState(() => _scanning = true);
    await _scanSub?.cancel();
    try {
      _scanSub = BeartoothLink.scan().listen((list) {
        if (mounted) setState(() => _found = list);
      }, onError: (Object e) {
        if (mounted) setState(() => _problem = 'Scan failed: $e');
      });
    } catch (e) {
      setState(() => _problem = 'Scan failed: $e');
    }
    await Future<void>.delayed(const Duration(seconds: 12));
    if (mounted) setState(() => _scanning = false);
  }

  Future<void> _connect(BeartoothCandidate r) async {
    final app = context.read<AppState>();
    if (_scanning) {
      await BeartoothLink.stopScan();
      setState(() => _scanning = false);
    }
    app.settings
      ..beartoothName = r.name
      ..beartoothAddress = r.address;
    await app.beartooth.connect(r.address);
  }

  Future<void> _disconnect() async {
    final app = context.read<AppState>();
    app.settings.beartoothAddress = '';
    await app.beartooth.disconnect();
  }

  static String _ago(DateTime t) {
    final s = DateTime.now().difference(t).inSeconds;
    if (s < 60) return '${s < 0 ? 0 : s} s ago';
    if (s < 3600) return '${s ~/ 60} min ago';
    return '${s ~/ 3600} h ago';
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final bt = app.beartooth;
    final state = bt.state.value;
    final s = app.settings;
    final active = state != LinkState.disabled;
    final likely = _found.where((r) => r.likely).toList();
    final shown = _showAll || likely.isEmpty ? _found : likely;
    final peers = bt.peers.values.toList()..sort((a, b) => b.lastHeard.compareTo(a.lastHeard));

    return Scaffold(
      appBar: AppBar(title: const Text('Beartooth radio')),
      body: ListView(
        children: [
          ListTile(
            leading: Icon(Icons.cell_tower,
                color: switch (state) {
                  LinkState.connected => const Color(0xFF66BB6A),
                  LinkState.connecting => const Color(0xFFFFCA28),
                  LinkState.waiting => const Color(0xFFEF5350),
                  LinkState.disabled => Colors.white38,
                }),
            title: Text(switch (state) {
              LinkState.connected => s.beartoothName.isEmpty ? 'Connected' : 'Connected to ${s.beartoothName}',
              LinkState.connecting => 'Connecting…',
              LinkState.waiting => 'Connection lost, retrying',
              LinkState.disabled => 'Not connected',
            }),
            subtitle: state == LinkState.waiting && bt.lastError.value != null
                ? Text(bt.lastError.value!)
                : (active ? Text(s.beartoothAddress) : null),
            trailing: active ? TextButton(onPressed: _disconnect, child: const Text('Disconnect')) : null,
          ),
          if (!active) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: FilledButton.icon(
                icon: _scanning
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.search),
                label: Text(_scanning ? 'Scanning…' : 'Scan for radios'),
                onPressed: _scanning ? null : _scan,
              ),
            ),
            if (_problem != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                child: Text(_problem!, style: const TextStyle(color: Color(0xFFFFCA28))),
              ),
            for (final r in shown)
              ListTile(
                leading: Icon(Icons.bluetooth, color: r.likely ? null : Colors.white38),
                title: Text(r.name),
                subtitle: Text(r.likely ? r.address : '${r.address} · may not be a radio'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _connect(r),
              ),
            if (!_showAll && likely.isNotEmpty && likely.length < _found.length)
              TextButton(
                onPressed: () => setState(() => _showAll = true),
                child: Text('Show ${_found.length - likely.length} other Bluetooth devices'),
              ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Text(
                'Close the Beartooth app first: the radio talks to one app at a time. '
                'Pair it in your phone\'s Bluetooth settings if it asks.',
                style: TextStyle(color: Colors.white60, fontSize: 12),
              ),
            ),
          ],
          const SectionHeader('Sharing'),
          IntervalTile(
            icon: Icons.share_location,
            title: 'Position interval',
            subtitle: 'How often my position goes out over Beartooth',
            value: s.beartoothIntervalSec,
            min: 10,
            max: 3600,
            presets: const [15, 30, 60, 300],
            enabled: s.broadcastPosition,
            onChanged: (v) => s.beartoothIntervalSec = v,
          ),
          SwitchListTile(
            secondary: const Icon(Icons.place_outlined),
            title: const Text('Send map items'),
            subtitle: const Text('Markers, shapes and routes I make go out whole; very large ones are skipped'),
            value: s.beartoothMarkers,
            onChanged: (v) => s.beartoothMarkers = v,
          ),
          if (state == LinkState.connected) ...[
            const SectionHeader('Heard'),
            ListTile(
              dense: true,
              leading: const Icon(Icons.swap_vert),
              title: Text('${bt.received} messages read'),
              subtitle: bt.ignored == 0 ? null : Text('${bt.ignored} were of kinds RallyTAK does not use'),
            ),
            if (peers.isEmpty)
              const ListTile(dense: true, title: Text('Nobody heard yet', style: TextStyle(color: Colors.white60))),
            for (final p in peers)
              ListTile(
                dense: true,
                leading: const Icon(Icons.person_outline),
                title: Text(p.name.isEmpty ? p.uid : p.name),
                subtitle: Text(p.uid),
                trailing: Text(_ago(p.lastHeard), style: const TextStyle(color: Colors.white60)),
              ),
          ],
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 20, 16, 24),
            child: Text(
              'Experimental. Positions with team colour, chat to everyone or to one person, and map items are carried. '
              'Voice, files, rooms and groups, and encrypted Beartooth networks are not.',
              style: TextStyle(color: Colors.white60, fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }
}
