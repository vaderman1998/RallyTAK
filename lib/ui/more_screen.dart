import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/package_record.dart';
import 'maps_screen.dart';
import 'missions_screen.dart';
import 'packages_screen.dart';
import 'server_channels_screen.dart';
import 'servers_screen.dart';
import 'settings_screen.dart' show SectionHeader;

/// The things reached for most after the map, team and chat: channels,
/// Data Sync, data packages and bringing files in.
class MoreScreen extends StatefulWidget {
  const MoreScreen({super.key});

  @override
  State<MoreScreen> createState() => _MoreScreenState();
}

class _MoreScreenState extends State<MoreScreen> {
  bool _busy = false;

  void _open(Widget screen) => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => screen));

  Future<void> _importFile() async {
    final app = context.read<AppState>();
    final messenger = ScaffoldMessenger.of(context);
    final picked = await FilePicker.pickFiles(dialogTitle: 'Choose a KML, KMZ or data package file');
    final path = picked.firstOrNull?.path;
    if (path == null) return;
    setState(() => _busy = true);
    try {
      final result = await app.importFile(await File(path).readAsBytes(), p.basename(path));
      if (mounted) await showImportResult(context, result);
    } on FormatException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } catch (_) {
      messenger.showSnackBar(const SnackBar(content: Text('Could not read that file')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final tlsServers = app.settings.servers.where((s) => s.tls && s.enabled).toList();
    var channels = 0, channelsOn = 0;
    for (final s in tlsServers) {
      final groups = app.serverGroups[s.id] ?? const [];
      channels += groups.length;
      channelsOn += groups.where((g) => g.active).length;
    }
    final missions = app.missionSubs.values.fold(0, (a, b) => a + b.length);
    final overlays = app.imageOverlays.length;

    return Scaffold(
      appBar: AppBar(title: const Text('More')),
      body: ListView(
        children: [
          if (_busy) const LinearProgressIndicator(),
          const SectionHeader('Server'),
          ListTile(
            leading: const Icon(Icons.layers_outlined),
            title: const Text('Channels'),
            subtitle: Text(tlsServers.isEmpty
                ? 'Needs a TAK server'
                : (channels == 0 ? 'Switch your server groups on and off' : '$channelsOn of $channels switched on')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _open(const ChannelsScreen()),
          ),
          ListTile(
            leading: const Icon(Icons.sync),
            title: const Text('Data Sync'),
            subtitle: Text(missions == 0
                ? 'Shared missions on your TAK servers'
                : 'Subscribed to $missions mission${missions == 1 ? '' : 's'}'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _open(const MissionsScreen()),
          ),
          ListTile(
            leading: const Icon(Icons.dns_outlined),
            title: const Text('TAK servers'),
            subtitle: Text(app.connections.isEmpty
                ? (app.settings.servers.isEmpty ? 'None configured' : 'All disabled')
                : '${app.connectedServers} of ${app.connections.length} connected'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _open(const ServersScreen()),
          ),
          const SectionHeader('Files'),
          ListTile(
            leading: const Icon(Icons.folder_zip_outlined),
            title: const Text('Data packages'),
            subtitle: Text(app.packages.isEmpty
                ? 'Import, make and send packages of map items and files'
                : '${app.packages.length} on this device'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _open(const PackagesScreen()),
          ),
          ListTile(
            leading: const Icon(Icons.file_open_outlined),
            title: const Text('Import a file'),
            subtitle: const Text('KML or KMZ (points, lines, areas and image overlays) or a data package'),
            enabled: !_busy,
            onTap: _importFile,
          ),
          ListTile(
            leading: const Icon(Icons.map_outlined),
            title: const Text('Maps and image overlays'),
            subtitle: Text(overlays == 0
                ? '${app.allSources.length} map sources'
                : '${app.allSources.length} map sources · $overlays image overlay${overlays == 1 ? '' : 's'}'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _open(const MapsScreen()),
          ),
        ],
      ),
    );
  }
}

/// Tells the user what an import brought in, and what it could not use.
Future<void> showImportResult(BuildContext context, PackageImport result) => showDialog<void>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(result.name),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(result.nothing ? 'Nothing in it could be used.' : 'Brought in ${result.summary}.'),
              for (final problem in result.problems)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(problem, style: const TextStyle(color: Color(0xFFFFCA28))),
                ),
            ],
          ),
        ),
        actions: [
          if (result.at != null)
            TextButton(
              onPressed: () {
                final app = context.read<AppState>();
                Navigator.of(context).popUntil((route) => route.isFirst);
                app.onShowOnMap?.call(result.at!.lat, result.at!.lon);
              },
              child: const Text('Show on map'),
            ),
          FilledButton(onPressed: () => Navigator.pop(d), child: const Text('OK')),
        ],
      ),
    );
