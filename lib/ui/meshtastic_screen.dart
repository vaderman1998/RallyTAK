import 'dart:async';
import 'dart:io';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/geo.dart';
import '../core/meshtastic/mesh_proto.dart' show RadioCommand, loraRegionName;
import '../core/meshtastic/transports.dart';
import '../core/tak/tak_connection.dart';
import 'radio_setup_screen.dart';
import 'settings_screen.dart' show SectionHeader;

class MeshtasticScreen extends StatefulWidget {
  const MeshtasticScreen({super.key});

  @override
  State<MeshtasticScreen> createState() => _MeshtasticScreenState();
}

class _MeshtasticScreenState extends State<MeshtasticScreen> {
  late String _kind;
  late final TextEditingController _tcp;
  List<RadioCandidate> _found = [];
  StreamSubscription<List<RadioCandidate>>? _scanSub;
  bool _scanning = false;
  String? _problem;

  @override
  void initState() {
    super.initState();
    final s = context.read<AppState>().settings;
    _kind = s.meshtasticTransport.isEmpty ? 'ble' : s.meshtasticTransport;
    _tcp = TextEditingController(text: s.meshtasticTransport == 'tcp' ? s.meshtasticAddress : '');
  }

  @override
  void dispose() {
    _scanSub?.cancel();
    if (_scanning) BleTransport.stopScan();
    _tcp.dispose();
    super.dispose();
  }

  Future<void> _scanBle() async {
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
    if (await FlutterBluePlus.adapterState.first != BluetoothAdapterState.on) {
      // The first value can be "unknown" while the adapter reports in.
      final state = await FlutterBluePlus.adapterState
          .firstWhere((s) => s != BluetoothAdapterState.unknown)
          .timeout(const Duration(seconds: 3), onTimeout: () => BluetoothAdapterState.unknown);
      if (state != BluetoothAdapterState.on) {
        return setState(() => _problem = 'Bluetooth is turned off.');
      }
    }
    setState(() => _scanning = true);
    await _scanSub?.cancel();
    try {
      _scanSub = BleTransport.scan().listen((list) {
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

  Future<void> _listUsb() async {
    setState(() => _problem = null);
    final list = await UsbTransport.list();
    setState(() {
      _found = list;
      if (list.isEmpty) _problem = 'No USB device found. Plug the radio in with a data (OTG) cable.';
    });
  }

  Future<void> _connect(String kind, String address) async {
    final app = context.read<AppState>();
    if (_scanning) {
      await BleTransport.stopScan();
      setState(() => _scanning = false);
    }
    app.settings
      ..meshtasticTransport = kind
      ..meshtasticAddress = address;
    await app.meshtastic.connect(kind, address);
  }

  Future<void> _disconnect() async {
    final app = context.read<AppState>();
    app.settings.meshtasticTransport = '';
    await app.meshtastic.disconnect();
  }

  /// Asks first, then sends [command] to the radio.
  Future<void> _command(
    RadioCommand command, {
    required String title,
    required String body,
    required String action,
    required String done,
    bool destructive = false,
  }) async {
    final mesh = context.read<AppState>().meshtastic;
    final messenger = ScaffoldMessenger.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(
            style: destructive ? FilledButton.styleFrom(backgroundColor: const Color(0xFFC62828)) : null,
            onPressed: () => Navigator.pop(d, true),
            child: Text(action),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final problem = await mesh.command(command);
    messenger.showSnackBar(SnackBar(content: Text(problem == null ? done : 'Could not send: $problem')));
    // A radio that is off will not come back, so stop trying to reach it.
    if (problem == null && command == RadioCommand.shutdown) {
      await Future<void>.delayed(const Duration(seconds: 2));
      if (mounted) await _disconnect();
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final mesh = app.meshtastic;
    final state = mesh.state.value;
    final s = app.settings;
    final active = state != LinkState.disabled;
    final nodes = mesh.nodes.values.where((n) => n.num != mesh.myNodeNum).toList()
      ..sort((a, b) => (b.lastHeard ?? DateTime(0)).compareTo(a.lastHeard ?? DateTime(0)));

    return Scaffold(
      appBar: AppBar(title: const Text('Meshtastic radio')),
      body: ListView(
        children: [
          ListTile(
            leading: Icon(Icons.settings_input_antenna,
                color: switch (state) {
                  LinkState.connected => const Color(0xFF66BB6A),
                  LinkState.connecting => const Color(0xFFFFCA28),
                  LinkState.waiting => const Color(0xFFEF5350),
                  LinkState.disabled => Colors.white38,
                }),
            title: Text(switch (state) {
              LinkState.connected => mesh.radioName.isEmpty ? 'Connected' : 'Connected to ${mesh.radioName}',
              LinkState.connecting => 'Connecting…',
              LinkState.waiting => 'Connection lost, retrying',
              LinkState.disabled => 'Not connected',
            }),
            subtitle: state == LinkState.waiting && mesh.lastError.value != null
                ? Text(mesh.lastError.value!)
                : (active ? Text('${s.meshtasticTransport.toUpperCase()} · ${s.meshtasticAddress}') : null),
            trailing: active ? TextButton(onPressed: _disconnect, child: const Text('Disconnect')) : null,
          ),
          if (state == LinkState.connected && mesh.takRole.value)
            Card(
              margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              color: const Color(0xFF5D4037),
              child: const Padding(
                padding: EdgeInsets.all(12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.warning_amber_rounded, color: Color(0xFFFFCA28)),
                    SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'This radio is in a TAK device role. In that role the radio changes TAK messages before '
                        'sending them, and people whose radios are in another role may see your radio\'s name '
                        'instead of your callsign and miss your chat. Set the radio\'s device role to Client in '
                        'the Meshtastic app, or put every radio on the team in the same role.',
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (!active) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: SegmentedButton<String>(
                segments: [
                  const ButtonSegment(value: 'ble', label: Text('Bluetooth'), icon: Icon(Icons.bluetooth)),
                  const ButtonSegment(value: 'tcp', label: Text('WiFi'), icon: Icon(Icons.wifi)),
                  if (Platform.isAndroid)
                    const ButtonSegment(value: 'usb', label: Text('USB'), icon: Icon(Icons.usb)),
                ],
                selected: {_kind},
                onSelectionChanged: (v) => setState(() {
                  _kind = v.first;
                  _found = [];
                  _problem = null;
                }),
              ),
            ),
            if (_kind == 'tcp')
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _tcp,
                        autocorrect: false,
                        keyboardType: TextInputType.url,
                        decoration: const InputDecoration(
                            labelText: 'Radio address', hintText: '192.168.1.50 or meshtastic.local'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    FilledButton(
                      onPressed: () {
                        final a = _tcp.text.trim();
                        if (a.isEmpty) return setState(() => _problem = 'Enter the radio\'s address');
                        _connect('tcp', a);
                      },
                      child: const Text('Connect'),
                    ),
                  ],
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: FilledButton.icon(
                  icon: _scanning
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.search),
                  label: Text(_kind == 'ble' ? (_scanning ? 'Scanning…' : 'Scan for radios') : 'Find USB radio'),
                  onPressed: _scanning ? null : (_kind == 'ble' ? _scanBle : _listUsb),
                ),
              ),
            if (_problem != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Text(_problem!, style: const TextStyle(color: Color(0xFFFFCA28))),
              ),
            for (final r in _found)
              ListTile(
                leading: Icon(_kind == 'ble' ? Icons.bluetooth : Icons.usb),
                title: Text(r.name),
                subtitle: Text(r.address),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _connect(_kind, r.address),
              ),
            if (_kind == 'ble')
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Text(
                  'Pair the radio in your phone\'s Bluetooth settings first if it asks for a PIN.',
                  style: TextStyle(color: Colors.white60, fontSize: 12),
                ),
              ),
          ],
          if (state == LinkState.connected) ...[
            const SectionHeader('Radio setup'),
            ListTile(
              leading: Icon(Icons.tune,
                  color: mesh.lora != null && mesh.lora!.region == 0 ? const Color(0xFFFFCA28) : null),
              title: const Text('Region and channels'),
              subtitle: Text(mesh.lora == null
                  ? 'Reading the radio\'s settings…'
                  : mesh.lora!.region == 0
                      ? 'Region not set: the radio cannot transmit until you choose one'
                      : '${loraRegionName(mesh.lora!.region)} · '
                          '${mesh.channels.values.where((c) => c.isActive).length} channel(s)'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const RadioSetupScreen())),
            ),
            const SectionHeader('Radio control'),
            ListTile(
              leading: const Icon(Icons.restart_alt),
              title: const Text('Restart radio'),
              subtitle: const Text('Reconnects by itself once the radio is back up'),
              onTap: () => _command(
                RadioCommand.reboot,
                title: 'Restart the radio?',
                body: 'It will be off the mesh for about half a minute.',
                action: 'Restart',
                done: 'Radio is restarting',
              ),
            ),
            ListTile(
              leading: const Icon(Icons.power_settings_new),
              title: const Text('Power off radio'),
              subtitle: const Text('Turn it back on with its own button'),
              onTap: () => _command(
                RadioCommand.shutdown,
                title: 'Power off the radio?',
                body: 'It cannot be turned back on from here. Use the button on the radio.',
                action: 'Power off',
                done: 'Radio is powering off',
              ),
            ),
            ListTile(
              leading: const Icon(Icons.group_remove_outlined),
              title: const Text('Reset node list'),
              subtitle: const Text('Forget the other radios this one has heard, then restart'),
              onTap: () => _command(
                RadioCommand.resetNodeDb,
                title: 'Reset the node list?',
                body: 'The radio forgets every other radio it has heard and restarts. '
                    'They reappear as they are heard again. Settings and channels are kept.',
                action: 'Reset list',
                done: 'Node list cleared, radio is restarting',
              ),
            ),
            ListTile(
              leading: const Icon(Icons.warning_amber_rounded, color: Color(0xFFEF5350)),
              title: const Text('Factory reset'),
              subtitle: const Text('Erase all settings and channels on the radio'),
              onTap: () => _command(
                RadioCommand.factoryReset,
                title: 'Factory reset the radio?',
                body: 'This erases the radio\'s name, channels, encryption keys and region, and cannot be undone. '
                    'It will not transmit again until you set its region under "Region and channels", '
                    'and you will need to set up any private channels again.',
                action: 'Erase everything',
                done: 'Radio is resetting to factory settings',
                destructive: true,
              ),
            ),
          ],
          const SectionHeader('Options'),
          ListTile(
            leading: const Icon(Icons.tag),
            title: const Text('Channel'),
            subtitle: const Text('Radio channel slot used for TAK traffic; everyone must use the same one'),
            trailing: DropdownButton<int>(
              value: s.meshtasticChannel,
              items: [
                for (var i = 0; i < 8; i++)
                  DropdownMenuItem(
                      value: i,
                      child: Text(mesh.channelName(i).isNotEmpty
                          ? '$i · ${mesh.channelName(i)}'
                          : (i == 0 ? '0 (primary)' : '$i'))),
              ],
              onChanged: (v) => s.meshtasticChannel = v ?? 0,
            ),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.hub_outlined),
            title: const Text('Show other Meshtastic nodes'),
            subtitle: const Text('Put radios that are not running a TAK app on the map too'),
            value: s.showMeshtasticNodes,
            onChanged: (v) => s.showMeshtasticNodes = v,
          ),
          SwitchListTile(
            secondary: const Icon(Icons.place_outlined),
            title: const Text('Send map points'),
            subtitle: const Text('Markers you place or delete also go out over the radio'),
            value: s.meshtasticMarkers,
            onChanged: (v) => s.meshtasticMarkers = v,
          ),
          SwitchListTile(
            secondary: const Icon(Icons.forum_outlined),
            title: const Text('Room and group chat for ATAK'),
            subtitle: const Text(
                'ATAK only shows team, role and group messages sent in full, which takes several packets each. '
                'Off, they take one packet and only RallyTAK users see them'),
            isThreeLine: true,
            value: s.meshtasticFullChat,
            onChanged: (v) => s.meshtasticFullChat = v,
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: Text(
              'Works with ATAK users running the Meshtastic plugin: positions, chat and map points are exchanged. '
              'A point with remarks takes several packets, so keep them short. How often your position is sent is set under '
              'Settings → Position reporting.',
              style: TextStyle(color: Colors.white60, fontSize: 12),
            ),
          ),
          if (nodes.isNotEmpty) ...[
            SectionHeader('Radios heard (${nodes.length})'),
            for (final n in nodes)
              ListTile(
                dense: true,
                leading: const Icon(Icons.router_outlined),
                title: Text(n.name),
                subtitle: Text([
                  '!${n.hexId}',
                  if (n.lastHeard != null) '${formatAge(DateTime.now().toUtc().difference(n.lastHeard!))} ago',
                  if (n.snr != null) 'SNR ${n.snr!.toStringAsFixed(1)} dB',
                  if (n.battery != null) '${n.battery!.clamp(0, 100)}%',
                ].join(' · ')),
              ),
          ],
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
