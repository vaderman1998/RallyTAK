import 'dart:io';

import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/cot/cot_builders.dart';
import '../core/settings.dart';
import '../core/tak/tak_connection.dart';
import 'admin_lock_screen.dart';
import 'beartooth_screen.dart';
import 'diagnostics_screen.dart';
import 'exit_dialog.dart';
import 'guide_screen.dart';
import 'maps_screen.dart';
import 'packages_screen.dart';
import 'qr_actions.dart';
import 'meshtastic_screen.dart';
import 'missions_screen.dart';
import 'servers_screen.dart';

class SectionHeader extends StatelessWidget {
  const SectionHeader(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
        child: Text(text.toUpperCase(),
            style: TextStyle(
                fontSize: 12,
                letterSpacing: 0.8,
                fontWeight: FontWeight.w700,
                color: Theme.of(context).colorScheme.primary)),
      );
}

String describeInterval(int seconds) {
  if (seconds < 60) return '$seconds s';
  if (seconds % 3600 == 0) return '${seconds ~/ 3600} h';
  if (seconds % 60 == 0) return '${seconds ~/ 60} min';
  return '${seconds ~/ 60} min ${seconds % 60} s';
}

/// A setting holding a duration in seconds, edited with presets or an exact
/// value.
class IntervalTile extends StatelessWidget {
  const IntervalTile({
    super.key,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.min,
    required this.max,
    required this.presets,
    required this.onChanged,
    this.icon,
    this.enabled = true,
  });

  final String title;
  final String subtitle;
  final int value;
  final int min;
  final int max;
  final List<int> presets;
  final ValueChanged<int> onChanged;
  final IconData? icon;
  final bool enabled;

  @override
  Widget build(BuildContext context) => ListTile(
        enabled: enabled,
        leading: icon == null ? null : Icon(icon),
        title: Text(title),
        subtitle: Text(subtitle),
        trailing: Text(describeInterval(value),
            style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: enabled ? Theme.of(context).colorScheme.primary : Colors.white38)),
        onTap: () async {
          final picked = await showDialog<int>(context: context, builder: (_) => _IntervalDialog(tile: this));
          if (picked != null) onChanged(picked);
        },
      );
}

class _IntervalDialog extends StatefulWidget {
  const _IntervalDialog({required this.tile});
  final IntervalTile tile;

  @override
  State<_IntervalDialog> createState() => _IntervalDialogState();
}

class _IntervalDialogState extends State<_IntervalDialog> {
  late final TextEditingController _c = TextEditingController(text: '${widget.tile.value}');
  String? _error;

  void _submit() {
    final t = widget.tile;
    final v = int.tryParse(_c.text.trim());
    if (v == null || v < t.min || v > t.max) {
      setState(() => _error = 'Enter ${t.min} to ${t.max} seconds');
      return;
    }
    Navigator.pop(context, v);
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tile;
    return AlertDialog(
      title: Text(t.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            children: [
              for (final p in t.presets)
                ActionChip(label: Text(describeInterval(p)), onPressed: () => Navigator.pop(context, p)),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _c,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: InputDecoration(labelText: 'Seconds', errorText: _error, isDense: true),
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _submit, child: const Text('Set')),
      ],
    );
  }
}

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  Future<void> _editCallsign(BuildContext context, Settings s) async {
    final c = TextEditingController(text: s.callsign);
    final v = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Callsign'),
        content: TextField(
          controller: c,
          autofocus: true,
          maxLength: 32,
          textCapitalization: TextCapitalization.characters,
          onSubmitted: (v) => Navigator.pop(d, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, c.text), child: const Text('Save')),
        ],
      ),
    );
    if (v != null && v.trim().isNotEmpty) s.callsign = v;
  }

  Future<T?> _choose<T>(BuildContext context, String title, List<(T, Widget)> options, T current) {
    return showDialog<T>(
      context: context,
      builder: (d) => SimpleDialog(
        title: Text(title),
        children: [
          for (final (value, label) in options)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(d, value),
              child: Row(
                children: [
                  Icon(value == current ? Icons.radio_button_checked : Icons.radio_button_off, size: 20),
                  const SizedBox(width: 12),
                  Expanded(child: label),
                ],
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final s = app.settings;
    final share = s.broadcastPosition;
    final free = !s.lockReporting;
    final radio = app.meshtastic.state.value;

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        children: [
          const SectionHeader('Identity'),
          ListTile(
            leading: const Icon(Icons.badge_outlined),
            title: const Text('Callsign'),
            subtitle: Text(s.callsign),
            onTap: () => _editCallsign(context, s),
          ),
          ListTile(
            leading: Icon(Icons.circle, color: teamColor(s.team)),
            title: const Text('Team'),
            subtitle: Text(s.team),
            onTap: () async {
              final v = await _choose<String>(
                context,
                'Team',
                [
                  for (final e in teamColors.entries)
                    (
                      e.key,
                      Row(children: [
                        Icon(Icons.circle, color: e.value, size: 16),
                        const SizedBox(width: 8),
                        Text(e.key),
                      ])
                    ),
                ],
                s.team,
              );
              if (v != null) s.team = v;
            },
          ),
          ListTile(
            leading: const Icon(Icons.military_tech_outlined),
            title: const Text('Role'),
            subtitle: Text(s.role),
            onTap: () async {
              final v = await _choose<String>(context, 'Role', [for (final r in teamRoles) (r, Text(r))], s.role);
              if (v != null) s.role = v;
            },
          ),

          const SectionHeader('Background'),
          SwitchListTile(
            secondary: const Icon(Icons.layers_outlined),
            title: const Text('Keep running in the background'),
            subtitle: Text(s.runInBackground
                ? 'Positions, chat and the radio carry on with the screen off'
                : 'Everything pauses when the app is not on screen'),
            value: s.runInBackground,
            onChanged: (v) => s.runInBackground = v,
          ),
          if (Platform.isAndroid && s.runInBackground)
            ListTile(
              leading: const Icon(Icons.battery_saver_outlined),
              title: const Text('Stop battery saving from pausing it'),
              subtitle: const Text('Without this the phone may cut the connection after sitting still a while'),
              onTap: () async {
                final messenger = ScaffoldMessenger.of(context);
                var ok = false;
                try {
                  ok = (await Permission.ignoreBatteryOptimizations.request()).isGranted;
                } catch (_) {}
                messenger.showSnackBar(SnackBar(
                    content: Text(ok ? 'Battery saving will leave RallyTAK alone' : 'Battery saving still applies')));
              },
            ),

          const SectionHeader('Position reporting'),
          if (!free)
            const ListTile(
              dense: true,
              leading: Icon(Icons.lock_outline, size: 20),
              title: Text('Locked by the administrator'),
            ),
          SwitchListTile(
            secondary: const Icon(Icons.share_location),
            title: const Text('Share my position'),
            subtitle: Text(share ? 'Teammates can see where I am' : 'I can see others but they cannot see me'),
            value: share,
            onChanged: free ? (v) => s.broadcastPosition = v : null,
          ),
          IntervalTile(
            icon: Icons.dns_outlined,
            title: 'TAK server interval',
            subtitle: 'How often my position goes to servers',
            value: s.serverIntervalSec,
            min: 1,
            max: 3600,
            presets: const [5, 15, 30, 60, 300],
            enabled: share && free,
            onChanged: (v) => s.serverIntervalSec = v,
          ),
          IntervalTile(
            icon: Icons.wifi_tethering,
            title: 'Network mesh interval',
            subtitle: 'How often my position goes out on local WiFi',
            value: s.meshSaIntervalSec,
            min: 1,
            max: 3600,
            presets: const [3, 10, 30, 60],
            enabled: share && free,
            onChanged: (v) => s.meshSaIntervalSec = v,
          ),
          IntervalTile(
            icon: Icons.settings_input_antenna,
            title: 'Meshtastic interval',
            subtitle: 'Radio airtime is limited; longer is kinder to the mesh',
            value: s.meshtasticIntervalSec,
            min: 15,
            max: 3600,
            presets: const [30, 60, 120, 300, 900],
            enabled: share && free,
            onChanged: (v) => s.meshtasticIntervalSec = v,
          ),
          IntervalTile(
            icon: Icons.hourglass_bottom,
            title: 'Stale after',
            subtitle: 'How long others treat my last position as current',
            value: s.staleSec,
            min: 30,
            max: 86400,
            presets: const [60, 180, 300, 900],
            enabled: share && free,
            onChanged: (v) => s.staleSec = v,
          ),
          IntervalTile(
            icon: Icons.gps_fixed,
            title: 'GPS update interval',
            subtitle: 'How often this device samples its position',
            value: s.gpsIntervalSec,
            min: 1,
            max: 300,
            presets: const [1, 2, 5, 10, 30],
            enabled: free,
            onChanged: (v) => s.gpsIntervalSec = v,
          ),
          IntervalTile(
            icon: Icons.person_off_outlined,
            title: 'Remove silent contacts after',
            subtitle: 'Teammates not heard from for this long leave the map',
            value: s.contactMaxAgeMin * 60,
            min: 60,
            max: 86400,
            presets: const [300, 900, 1800, 3600],
            onChanged: (v) => s.contactMaxAgeMin = (v / 60).round(),
          ),
          ListTile(
            leading: const Icon(Icons.send_outlined),
            title: const Text('Report my position now'),
            enabled: share && app.hasFix,
            onTap: () {
              app.reportNow();
              ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Position sent on all connected links'), duration: Duration(seconds: 2)));
            },
          ),

          const SectionHeader('Connections'),
          ListTile(
            leading: const Icon(Icons.dns_outlined),
            title: const Text('TAK servers'),
            subtitle: Text(app.connections.isEmpty
                ? (s.servers.isEmpty ? 'None configured' : 'All disabled')
                : '${app.connectedServers} of ${app.connections.length} connected'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const ServersScreen())),
          ),
          ListTile(
            leading: const Icon(Icons.sync),
            title: const Text('Data Sync'),
            subtitle: Text(() {
              final n = app.missionSubs.values.fold(0, (a, b) => a + b.length);
              return n == 0 ? 'Shared missions on your TAK servers' : 'Subscribed to $n mission${n == 1 ? '' : 's'}';
            }()),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const MissionsScreen())),
          ),
          ListTile(
            leading: const Icon(Icons.folder_zip_outlined),
            title: const Text('Data packages'),
            subtitle: Text(app.packages.isEmpty
                ? 'Import, make and send packages of map items and files'
                : '${app.packages.length} on this device'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const PackagesScreen())),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.wifi_tethering),
            title: const Text('Network mesh'),
            subtitle: Text(app.meshSa.lastError.value != null && s.meshSaEnabled
                ? 'Problem: ${app.meshSa.lastError.value}'
                : 'Serverless TAK with devices on the same WiFi'),
            value: s.meshSaEnabled,
            onChanged: (v) => s.meshSaEnabled = v,
          ),
          ListTile(
            leading: const Icon(Icons.settings_input_antenna),
            title: const Text('Meshtastic radio'),
            subtitle: Text(switch (radio) {
              LinkState.connected =>
                'Connected${app.meshtastic.radioName.isEmpty ? '' : ' to ${app.meshtastic.radioName}'}',
              LinkState.connecting => 'Connecting…',
              LinkState.waiting => 'Reconnecting: ${app.meshtastic.lastError.value ?? 'link lost'}',
              LinkState.disabled => 'Not connected',
            }),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const MeshtasticScreen())),
          ),
          ListTile(
            leading: const Icon(Icons.cell_tower),
            title: const Text('Beartooth radio'),
            subtitle: Text(switch (app.beartooth.state.value) {
              LinkState.connected => 'Connected${s.beartoothName.isEmpty ? '' : ' to ${s.beartoothName}'}',
              LinkState.connecting => 'Connecting…',
              LinkState.waiting => 'Reconnecting: ${app.beartooth.lastError.value ?? 'link lost'}',
              LinkState.disabled => 'Not connected',
            }),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const BeartoothScreen())),
          ),

          const SectionHeader('Maps'),
          ListTile(
            leading: const Icon(Icons.layers_outlined),
            title: const Text('Map sources and offline maps'),
            subtitle: Text('${app.allSources.length} sources · using ${app.baseSource.name}'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const MapsScreen())),
          ),

          const SectionHeader('Display'),
          ListTile(
            leading: const Icon(Icons.grid_on),
            title: const Text('Coordinates'),
            subtitle: Text(const ['MGRS', 'Decimal degrees', 'Degrees, minutes, seconds'][s.coordFormat.index]),
            onTap: () async {
              final v = await _choose<CoordFormat>(
                context,
                'Coordinates',
                const [
                  (CoordFormat.mgrs, Text('MGRS')),
                  (CoordFormat.dd, Text('Decimal degrees')),
                  (CoordFormat.dms, Text('Degrees, minutes, seconds')),
                ],
                s.coordFormat,
              );
              if (v != null) s.coordFormat = v;
            },
          ),
          ListTile(
            leading: const Icon(Icons.straighten),
            title: const Text('Units'),
            subtitle: Text(const ['Metric', 'Imperial', 'Nautical'][s.units.index]),
            onTap: () async {
              final v = await _choose<UnitSystem>(
                context,
                'Units',
                const [
                  (UnitSystem.metric, Text('Metric (m, km, km/h)')),
                  (UnitSystem.imperial, Text('Imperial (ft, mi, mph)')),
                  (UnitSystem.nautical, Text('Nautical (NM, kn)')),
                ],
                s.units,
              );
              if (v != null) s.units = v;
            },
          ),
          SwitchListTile(
            secondary: const Icon(Icons.light_mode_outlined),
            title: const Text('Keep screen on'),
            value: s.keepScreenOn,
            onChanged: (v) => s.keepScreenOn = v,
          ),

          const SectionHeader('Administrator'),
          ListTile(
            leading: Icon(s.adminLocked || s.serverPolicies.isNotEmpty ? Icons.lock_outline : Icons.lock_open_outlined),
            title: const Text('Admin lock'),
            subtitle: Text(s.adminLocked || s.serverPolicies.isNotEmpty
                ? describeAdminLock(s)
                : 'Lock reporting settings and limit what this device can send'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => openAdminLock(context),
          ),
          ListTile(
            leading: const Icon(Icons.qr_code_scanner),
            title: const Text('Scan a settings QR code'),
            subtitle: const Text('Set callsign, team, intervals and locks from a code'),
            onTap: () => scanQrCode(context),
          ),

          const SectionHeader('About'),
          ListTile(
            leading: const Icon(Icons.fingerprint),
            title: const Text('Device UID'),
            subtitle: Text(s.uid),
            onTap: () {
              Clipboard.setData(ClipboardData(text: s.uid));
              ScaffoldMessenger.of(context)
                  .showSnackBar(const SnackBar(content: Text('UID copied'), duration: Duration(seconds: 1)));
            },
          ),
          ListTile(
            leading: const Icon(Icons.menu_book_outlined),
            title: const Text('How to use RallyTAK'),
            subtitle: const Text('Step-by-step guide to the map, connections, radios and offline maps'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () =>
                Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const GuideScreen())),
          ),
          ListTile(
            leading: const Icon(Icons.receipt_long_outlined),
            title: const Text('Diagnostic log'),
            subtitle: const Text('What the app did on its connections, for working out why something failed'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () =>
                Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const DiagnosticsScreen())),
          ),
          const ListTile(
              leading: Icon(Icons.info_outline), title: Text('RallyTAK'), subtitle: Text('Version $takvVersion')),
          if (app.canExit)
            ListTile(
              leading: const Icon(Icons.power_settings_new),
              title: const Text('Exit RallyTAK'),
              subtitle: const Text('Stop sharing and disconnect until the app is opened again'),
              onTap: () => confirmExit(context),
            ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
