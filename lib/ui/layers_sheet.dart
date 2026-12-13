import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_map/flutter_map.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/map/map_source.dart';
import '../core/map/tile_store.dart';
import 'maps_screen.dart';

String formatBytes(int bytes) {
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  if (bytes < 1024 * 1024 * 1024) return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
}

/// Base map picker, overlay toggles and offline download for the area in view.
Future<void> showLayersSheet(BuildContext context, MapCamera Function() camera) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      maxChildSize: 0.92,
      builder: (sheet, scroll) => Consumer<AppState>(builder: (sheet, app, _) {
        final base = app.baseSource;
        final overlayIds = app.settings.overlayIds;
        return ListView(
          controller: scroll,
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            const _Heading('Base map'),
            for (final s in app.allSources)
              ListTile(
                dense: true,
                leading: Icon(s.id == base.id ? Icons.radio_button_checked : Icons.radio_button_off,
                    color: s.id == base.id ? Theme.of(sheet).colorScheme.primary : null),
                title: Text(s.name),
                subtitle: Text(s.isOffline
                    ? 'Offline file · zoom ${s.minZoom}–${s.maxZoom}'
                    : '${s.type == MapSourceType.wms ? 'WMS' : 'Online'} · up to zoom ${s.maxZoom}'),
                onTap: () => app.settings.mapSourceId = s.id,
              ),
            if (app.customSources.isNotEmpty) ...[
              const _Heading('Overlays (drawn on top of the base map)'),
              for (final s in app.customSources)
                SwitchListTile(
                  dense: true,
                  title: Text(s.name),
                  value: overlayIds.contains(s.id),
                  onChanged: s.id == base.id
                      ? null
                      : (on) => app.settings.overlayIds =
                          on ? [...overlayIds, s.id] : overlayIds.where((id) => id != s.id).toList(),
                ),
            ],
            if (app.imageOverlays.isNotEmpty) ...[
              const _Heading('Image overlays'),
              for (final o in app.imageOverlays)
                SwitchListTile(
                  dense: true,
                  title: Text(o.name),
                  subtitle: o.from.isEmpty ? null : Text('From ${o.from}'),
                  value: o.visible,
                  onChanged: (on) => app.setImageOverlayVisible(o.id, on),
                ),
            ],
            const _Heading('Offline'),
            ListTile(
              leading: const Icon(Icons.download_for_offline_outlined),
              title: const Text('Download the area in view'),
              subtitle: Text(base.isOffline
                  ? '${base.name} is already an offline file'
                  : 'Saves ${base.name} tiles for use without a connection'),
              enabled: !base.isOffline,
              onTap: () {
                final cam = camera();
                Navigator.pop(sheet);
                showDialog<void>(context: context, builder: (_) => _DownloadDialog(source: base, camera: cam));
              },
            ),
            ListTile(
              leading: const Icon(Icons.file_open_outlined),
              title: const Text('Import map files'),
              subtitle: const Text('ATAK map sources and offline map files'),
              onTap: () {
                Navigator.pop(sheet);
                Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const MapsScreen()));
              },
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: Text(
                'Every tile you view is also kept on the device automatically. '
                'Manage maps under Settings → Maps.',
                style: TextStyle(color: Colors.white60, fontSize: 12),
              ),
            ),
          ],
        );
      }),
    ),
  );
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
        child: Text(text.toUpperCase(),
            style: TextStyle(
                fontSize: 12, letterSpacing: 0.8, fontWeight: FontWeight.w700, color: Theme.of(context).colorScheme.primary)),
      );
}

class _DownloadDialog extends StatefulWidget {
  const _DownloadDialog({required this.source, required this.camera});
  final MapSource source;
  final MapCamera camera;

  @override
  State<_DownloadDialog> createState() => _DownloadDialogState();
}

class _DownloadDialogState extends State<_DownloadDialog> {
  /// Beyond this a download is unreasonably large for a phone and unfair to
  /// free tile servers.
  static const int maxTiles = 30000;

  late int _minZ;
  late int _maxZ;
  DownloadProgress? _progress;
  StreamSubscription<DownloadProgress>? _sub;
  final ValueNotifier<bool> _cancel = ValueNotifier(false);

  LatLngBounds get _bounds => widget.camera.visibleBounds;

  @override
  void initState() {
    super.initState();
    final s = widget.source;
    _minZ = widget.camera.zoom.floor().clamp(s.minZoom, s.maxZoom);
    _maxZ = math.min(_minZ + 3, s.maxZoom);
  }

  @override
  void dispose() {
    _cancel.value = true;
    _sub?.cancel();
    super.dispose();
  }

  int get _count => TileStore.countTiles(_bounds.west, _bounds.south, _bounds.east, _bounds.north, _minZ, _maxZ);

  void _start() {
    final store = context.read<AppState>().tiles;
    setState(() => _progress = DownloadProgress(0, _count, 0));
    _sub = store
        .downloadRegion(widget.source,
            west: _bounds.west,
            south: _bounds.south,
            east: _bounds.east,
            north: _bounds.north,
            minZ: _minZ,
            maxZ: _maxZ,
            cancel: _cancel)
        .listen((p) {
      if (mounted) setState(() => _progress = p);
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.source;
    final p = _progress;
    final count = _count;
    final tooMany = count > maxTiles;
    if (p != null) {
      final got = p.done - p.failed;
      return AlertDialog(
        title: Text(p.finished ? (p.cancelled ? 'Download stopped' : 'Download finished') : 'Downloading ${s.name}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LinearProgressIndicator(value: p.total == 0 ? null : p.done / p.total),
            const SizedBox(height: 12),
            Text('${p.done} of ${p.total} tiles'),
            if (p.failed > 0)
              Text(
                p.finished
                    ? '$got saved, ${p.failed} could not be downloaded. Run the download again to retry them.'
                    : '${p.failed} failed so far',
                style: const TextStyle(color: Color(0xFFFFCA28)),
              ),
          ],
        ),
        actions: [
          if (p.finished)
            FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done'))
          else
            TextButton(onPressed: () => _cancel.value = true, child: const Text('Stop')),
        ],
      );
    }
    return AlertDialog(
      title: const Text('Download area in view'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${s.name}, zoom $_minZ to $_maxZ'),
          RangeSlider(
            min: s.minZoom.toDouble(),
            max: s.maxZoom.toDouble(),
            divisions: math.max(1, s.maxZoom - s.minZoom),
            values: RangeValues(_minZ.toDouble(), _maxZ.toDouble()),
            labels: RangeLabels('$_minZ', '$_maxZ'),
            onChanged: (v) => setState(() {
              _minZ = v.start.round();
              _maxZ = v.end.round();
            }),
          ),
          Text('$count tiles, roughly ${formatBytes(count * 20 * 1024)}'),
          if (tooMany)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('Too large (limit $maxTiles tiles). Zoom the map in or lower the maximum zoom.',
                  style: const TextStyle(color: Color(0xFFEF5350))),
            ),
          if (s.id == 'osm')
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('OpenStreetMap asks apps not to bulk-download from its public servers.',
                  style: TextStyle(color: Colors.white60, fontSize: 12)),
            ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: tooMany || count == 0 ? null : _start, child: const Text('Download')),
      ],
    );
  }
}
