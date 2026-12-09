import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/cot/cot_event.dart';
import '../core/cot/shapes.dart';
import '../core/geo.dart';
import '../core/settings.dart';
import 'chat_screen.dart';

String sourceLabel(CotEvent e) {
  switch (e.source) {
    case CotSource.server:
      return 'TAK server${e.sourceName == null ? '' : ' (${e.sourceName})'}';
    case CotSource.meshSa:
      return 'Network mesh';
    case CotSource.meshtastic:
      return 'Meshtastic${e.sourceName == null ? '' : ' ${e.sourceName}'}';
    case CotSource.beartooth:
      return 'Beartooth${e.sourceName == null || e.sourceName!.isEmpty ? '' : ' (${e.sourceName})'}';
    case CotSource.local:
      return 'This device';
  }
}

/// Lets the user pick a mission they may add to, then publishes the marker
/// into it.
Future<void> _addToMission(BuildContext context, AppState app, String uid) async {
  final messenger = ScaffoldMessenger.of(context);
  final already = app.missionsContaining(uid).toSet();
  final choice = await showDialog<(String, String)>(
    context: context,
    builder: (d) => SimpleDialog(
      title: const Text('Add to mission'),
      children: [
        for (final (serverId, sub) in app.writableMissions)
          ListTile(
            leading: Icon(already.contains((serverId, sub.name)) ? Icons.check : Icons.sync),
            title: Text(sub.name),
            subtitle: Text(already.contains((serverId, sub.name))
                ? 'Already in this mission'
                : (app.connections[serverId]?.config.name ?? '')),
            enabled: !already.contains((serverId, sub.name)),
            onTap: () => Navigator.pop(d, (serverId, sub.name)),
          ),
      ],
    ),
  );
  if (choice == null) return;
  final problem = await app.addMarkerToMission(choice.$1, choice.$2, uid);
  messenger.showSnackBar(
      SnackBar(content: Text(problem == null ? 'Added to ${choice.$2}' : 'Not added: $problem')));
}

/// Details and actions for a contact or marker. [onShowOnMap] adds a
/// "Show on map" action when opened from somewhere other than the map.
Future<void> showItemSheet(BuildContext context, String uid, {void Function(double lat, double lon)? onShowOnMap}) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) => Consumer<AppState>(builder: (sheet, app, _) {
      final e = app.contacts[uid] ?? app.markers[uid];
      if (e == null) {
        return const Padding(padding: EdgeInsets.all(24), child: Text('This item is no longer on the map.'));
      }
      final isContact = app.contacts.containsKey(uid);
      final shape = isContact ? null : MapShape.fromEvent(e);
      final s = app.settings;
      final rb = app.rangeAndBearing(e.lat, e.lon);
      final navigating = app.navTarget?.uid == uid;
      final coord = formatCoord(e.lat, e.lon, s.coordFormat);
      final age = DateTime.now().toUtc().difference(e.receivedAt);

      Widget row(String label, String value) => Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(width: 96, child: Text(label, style: const TextStyle(color: Colors.white60))),
                Expanded(child: Text(value)),
              ],
            ),
          );

      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (isContact)
                    Container(
                      width: 14,
                      height: 14,
                      margin: const EdgeInsets.only(right: 8),
                      decoration: BoxDecoration(color: teamColor(e.team), shape: BoxShape.circle),
                    ),
                  Expanded(child: Text(e.displayName, style: Theme.of(sheet).textTheme.titleLarge)),
                  if (isContact && e.isStale)
                    const Chip(label: Text('Stale'), visualDensity: VisualDensity.compact),
                ],
              ),
              const SizedBox(height: 8),
              if (rb != null)
                Text(
                  '${formatDistance(rb.$1, s.units)}  at  ${formatBearing(rb.$2)}',
                  style: Theme.of(sheet)
                      .textTheme
                      .headlineSmall
                      ?.copyWith(fontWeight: FontWeight.w700, color: const Color(0xFFFFA726)),
                ),
              const SizedBox(height: 8),
              InkWell(
                onTap: () {
                  Clipboard.setData(ClipboardData(text: coord));
                  ScaffoldMessenger.of(context)
                      .showSnackBar(const SnackBar(content: Text('Coordinates copied'), duration: Duration(seconds: 1)));
                },
                child: row('Position', '$coord  ⧉'),
              ),
              if (e.hasAltitude) row('Altitude', formatAltitude(e.hae, s.units)),
              if (isContact) ...[
                row('Team', '${e.team ?? '—'}  ·  ${e.role ?? '—'}'),
                if ((e.speed ?? 0) > 0.3)
                  row('Moving', '${formatSpeed(e.speed!, s.units)} heading ${formatBearing(e.course ?? 0)}'),
                if (e.battery != null) row('Battery', '${e.battery}%'),
                row('Last heard', '${formatAge(age)} ago via ${sourceLabel(e)}'),
              ] else ...[
                if (shape == null)
                  row('Type', e.type)
                else if (shape.kind == ShapeKind.circle)
                  row('Circle', 'Radius ${formatDistance(shape.radiusM, s.units)}')
                else
                  row(shape.kindLabel,
                      '${shape.points.length} points · ${formatDistance(shape.lengthM, s.units)}'
                      '${shape.isClosed ? ' around' : ''}'),
                if ((e.remarks ?? '').isNotEmpty) row('Remarks', e.remarks!),
                row('From', app.isOwnMarker(uid) ? 'Placed by me' : sourceLabel(e)),
                if (app.missionsContaining(uid).isNotEmpty)
                  row('Missions', app.missionsContaining(uid).map((m) => m.$2).join(', ')),
              ],
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    icon: Icon(navigating ? Icons.close : Icons.near_me),
                    label: Text(navigating
                        ? 'Stop navigating'
                        : (shape?.kind == ShapeKind.route ? 'Follow route' : 'Navigate')),
                    onPressed: () {
                      navigating ? app.navigateTo(null) : app.navigateToItem(e);
                      Navigator.pop(sheet);
                    },
                  ),
                  if (onShowOnMap != null)
                    OutlinedButton.icon(
                      icon: const Icon(Icons.map_outlined),
                      label: const Text('Show on map'),
                      onPressed: () {
                        Navigator.pop(sheet);
                        onShowOnMap(e.lat, e.lon);
                      },
                    ),
                  if (isContact)
                    OutlinedButton.icon(
                      icon: const Icon(Icons.chat_outlined),
                      label: const Text('Message'),
                      onPressed: () {
                        Navigator.pop(sheet);
                        Navigator.of(context).push(MaterialPageRoute<void>(
                            builder: (_) => ChatThreadPage(conversationId: uid, name: e.displayName)));
                      },
                    ),
                  // A rectangle has to stay one, which point-by-point editing cannot promise.
                  if (shape != null && shape.kind != ShapeKind.rectangle && app.onEditShape != null)
                    OutlinedButton.icon(
                      icon: const Icon(Icons.edit_outlined),
                      label: const Text('Edit'),
                      onPressed: () {
                        // Back to the map, wherever this was opened from.
                        Navigator.of(context).popUntil((route) => route.isFirst);
                        app.onShowOnMap?.call(e.lat, e.lon);
                        app.onEditShape?.call(uid);
                      },
                    ),
                  if (!isContact && app.writableMissions.isNotEmpty && app.canShareItem(e))
                    OutlinedButton.icon(
                      icon: const Icon(Icons.sync),
                      label: const Text('Add to mission'),
                      onPressed: () => _addToMission(context, app, uid),
                    ),
                  if (!isContact && app.isOwnMarker(uid) && !app.isSharedMarker(uid) && app.canShareItem(e))
                    OutlinedButton.icon(
                      icon: const Icon(Icons.share_outlined),
                      label: const Text('Share'),
                      onPressed: () {
                        app.shareMarker(uid);
                        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Shared')));
                      },
                    ),
                  if (!isContact && app.meshtastic.isConnected && app.isSharedMarker(uid) && app.canShareItem(e))
                    OutlinedButton.icon(
                      icon: const Icon(Icons.settings_input_antenna),
                      label: const Text('Send over radio'),
                      onPressed: () async {
                        final messenger = ScaffoldMessenger.of(context);
                        final problem = await app.sendMarkerOverRadio(uid);
                        messenger.showSnackBar(SnackBar(
                            content: Text(problem == null ? 'Sent over the radio' : 'Not sent: $problem')));
                      },
                    ),
                  if (!isContact)
                    OutlinedButton.icon(
                      icon: const Icon(Icons.delete_outline),
                      label: Text(!app.isOwnMarker(uid)
                          ? 'Remove from my map'
                          : (app.isSharedMarker(uid) ? 'Delete for everyone' : 'Delete')),
                      onPressed: () {
                        app.deleteMarker(uid, tellOthers: app.isOwnMarker(uid));
                        Navigator.pop(sheet);
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    }),
  );
}
