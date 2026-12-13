import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/map/map_source.dart';
import '../core/map/offline_formats.dart';
import '../core/map/tile_store.dart';
import 'layers_sheet.dart' show formatBytes;
import 'settings_screen.dart' show SectionHeader;

void _toast(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

/// Manage map sources: add tile servers, import ATAK map-source XML and
/// MBTiles files, and see or clear what is stored offline.
class MapsScreen extends StatefulWidget {
  const MapsScreen({super.key});

  @override
  State<MapsScreen> createState() => _MapsScreenState();
}

class _MapsScreenState extends State<MapsScreen> {
  final Map<String, (int, int)> _stats = {};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _refreshStats();
  }

  Future<void> _refreshStats() async {
    final app = context.read<AppState>();
    for (final s in app.allSources) {
      final st = await app.tiles.stats(s);
      if (!mounted) return;
      setState(() => _stats[s.id] = st);
    }
  }

  /// Takes any mix of map files: ATAK map source XML, and offline maps as
  /// MBTiles, ATAK-style SQLite or GeoPackage. Each is recognised by what is
  /// in it, not by its name.
  Future<void> _importFiles() async {
    final app = context.read<AppState>();
    final picked = await FilePicker.pickFiles(dialogTitle: 'Choose map files');
    final paths = picked.map((f) => f.path).whereType<String>().toList();
    if (paths.isEmpty) return;
    setState(() => _busy = true);
    final added = <String>[];
    final problems = <String>[];
    for (final path in paths) {
      final file = p.basename(path);
      String? copied;
      try {
        final head = await File(path).openRead(0, 16).fold<List<int>>([], (a, b) => a..addAll(b));
        if (String.fromCharCodes(head).startsWith('SQLite format 3')) {
          // Copy into app storage so the map survives the original being moved.
          final dest = p.join(await TileStore.mapsDir(), file);
          if (!p.equals(dest, path)) {
            await File(path).copy(dest);
            copied = dest;
          }
          final sources = await TileStore.describeFile(dest);
          app.addSources(sources);
          added.addAll(sources.map((s) => '${s.name} (offline, zoom ${s.minZoom}–${s.maxZoom})'));
        } else {
          final sources = MapSource.parseAtakXml(await File(path).readAsString());
          app.addSources(sources);
          added.addAll(sources.map((s) => s.name));
        }
      } on FormatException catch (e) {
        if (copied != null) await File(copied).delete().catchError((_) => File(copied!));
        problems.add('$file: ${e.message}');
      } catch (e) {
        if (copied != null) await File(copied).delete().catchError((_) => File(copied!));
        problems.add('$file: could not be read');
      }
    }
    await _refreshStats();
    if (!mounted) return;
    setState(() => _busy = false);
    if (problems.isEmpty && added.length == 1) {
      _toast(context, 'Added ${added.single}');
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(added.isEmpty ? 'Nothing added' : 'Added ${added.length} ${added.length == 1 ? 'map' : 'maps'}'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final a in added) Padding(padding: const EdgeInsets.only(bottom: 4), child: Text(a)),
              for (final problem in problems)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(problem, style: const TextStyle(color: Color(0xFFFFCA28))),
                ),
            ],
          ),
        ),
        actions: [FilledButton(onPressed: () => Navigator.pop(d), child: const Text('OK'))],
      ),
    );
  }

  Future<void> _addUrl() async {
    final app = context.read<AppState>();
    final name = TextEditingController();
    final url = TextEditingController();
    final maxZoom = TextEditingController(text: '19');
    var tms = false;
    String? error;
    final source = await showDialog<MapSource>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, setD) => AlertDialog(
          title: const Text('Add tile server'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(controller: name, decoration: const InputDecoration(labelText: 'Name')),
                TextField(
                  controller: url,
                  autocorrect: false,
                  keyboardType: TextInputType.url,
                  maxLines: 3,
                  minLines: 1,
                  decoration: InputDecoration(
                    labelText: 'Tile URL',
                    hintText: 'https://server/tiles/{z}/{x}/{y}.png',
                    errorText: error,
                    errorMaxLines: 3,
                  ),
                ),
                TextField(
                  controller: maxZoom,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Maximum zoom'),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('TMS row order'),
                  subtitle: const Text('Turn on if the map appears vertically scrambled'),
                  value: tms,
                  onChanged: (v) => setD(() => tms = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                final u = url.text.trim();
                final hasXyz = RegExp(r'\{\$?[xX]\}').hasMatch(u) && RegExp(r'\{\$?[yY]\}').hasMatch(u);
                final hasQuad = RegExp(r'\{\$?[qQ]\}').hasMatch(u);
                if (!u.startsWith('http') || !(hasXyz || hasQuad)) {
                  return setD(() => error = 'Enter an http(s) URL containing {z}, {x} and {y} (or {q})');
                }
                Navigator.pop(
                    d,
                    MapSource.fromUrl(name.text.trim().isEmpty ? Uri.parse(u.split('{').first).host : name.text.trim(), u,
                        maxZoom: (int.tryParse(maxZoom.text) ?? 19).clamp(1, 22), tms: tms));
              },
              child: const Text('Add'),
            ),
          ],
        ),
      ),
    );
    if (source != null) {
      app.addSources([source]);
      await _refreshStats();
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final baseId = app.baseSource.id;

    Widget tile(MapSource s) {
      final st = _stats[s.id];
      final kind = switch (s.type) {
        MapSourceType.mbtiles => switch (s.fileKind) {
            OfflineKind.geoPackage => 'Offline GeoPackage',
            OfflineKind.mbtiles => 'Offline MBTiles',
            _ => 'Offline SQLite',
          },
        MapSourceType.wms => 'WMS server',
        MapSourceType.xyz => 'Tile server',
      };
      final stored = st == null || st.$1 == 0
          ? (s.isOffline ? '' : ' · nothing saved offline')
          : ' · ${st.$1} tiles${s.isOffline ? '' : ' saved'}, ${formatBytes(st.$2)}';
      return ListTile(
        leading: Icon(s.isOffline ? Icons.sd_storage_outlined : Icons.public,
            color: s.id == baseId ? Theme.of(context).colorScheme.primary : null),
        title: Text(s.name),
        subtitle: Text('$kind$stored'),
        trailing: PopupMenuButton<String>(
          onSelected: (action) async {
            if (action == 'use') app.settings.mapSourceId = s.id;
            if (action == 'clear') {
              await app.tiles.clearCache(s);
              await _refreshStats();
            }
            if (action == 'remove') {
              await app.removeSource(s);
              if (mounted) setState(() => _stats.remove(s.id));
            }
          },
          itemBuilder: (_) => [
            if (s.id != baseId) const PopupMenuItem(value: 'use', child: Text('Use as base map')),
            if (!s.isOffline && (st?.$1 ?? 0) > 0)
              const PopupMenuItem(value: 'clear', child: Text('Delete saved tiles')),
            if (!s.builtIn)
              PopupMenuItem(value: 'remove', child: Text(s.isOffline ? 'Delete map file' : 'Remove source')),
          ],
        ),
        onTap: () => app.settings.mapSourceId = s.id,
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Maps')),
      body: ListView(
        children: [
          if (_busy) const LinearProgressIndicator(),
          const SectionHeader('Included'),
          for (final s in app.allSources.where((s) => s.builtIn)) tile(s),
          if (app.customSources.isNotEmpty) ...[
            const SectionHeader('Added by you'),
            for (final s in app.customSources) tile(s),
          ],
          if (app.imageOverlays.isNotEmpty) ...[
            const SectionHeader('Image overlays'),
            for (final o in app.imageOverlays)
              ListTile(
                leading: IconButton(
                  icon: const Icon(Icons.center_focus_strong_outlined),
                  tooltip: 'Show on map',
                  onPressed: () {
                    app.setImageOverlayVisible(o.id, true);
                    Navigator.of(context).popUntil((route) => route.isFirst);
                    app.onShowOnMap?.call(o.centre.lat, o.centre.lon);
                  },
                ),
                title: Text(o.name),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (o.from.isNotEmpty) Text('From ${o.from}'),
                    Row(
                      children: [
                        const Text('See-through'),
                        Expanded(
                          child: Slider(
                            min: 0.1,
                            max: 1,
                            divisions: 9,
                            value: o.opacity.clamp(0.1, 1.0),
                            onChanged: o.visible ? (v) => app.setImageOverlayOpacity(o.id, v) : null,
                          ),
                        ),
                        const Text('Solid'),
                      ],
                    ),
                  ],
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Switch(value: o.visible, onChanged: (on) => app.setImageOverlayVisible(o.id, on)),
                    IconButton(
                      icon: const Icon(Icons.delete_outline),
                      tooltip: 'Remove',
                      onPressed: () => app.deleteImageOverlay(o.id),
                    ),
                  ],
                ),
              ),
          ],
          const SectionHeader('Add'),
          ListTile(
            leading: const Icon(Icons.file_open_outlined),
            title: const Text('Import map files'),
            subtitle: const Text('ATAK map sources (.xml), and offline maps: MBTiles, ATAK SQLite, GeoPackage. '
                'Several can be chosen at once.'),
            isThreeLine: true,
            enabled: !_busy,
            onTap: _importFiles,
          ),
          ListTile(
            leading: const Icon(Icons.add_link),
            title: const Text('Add tile server by URL'),
            subtitle: const Text('XYZ, TMS or quadkey tiles, including your own map server'),
            onTap: _addUrl,
          ),
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text(
              'To save part of an online map for offline use, open the map, tap the layers button '
              'and choose "Download the area in view".',
              style: TextStyle(color: Colors.white60, fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }
}
