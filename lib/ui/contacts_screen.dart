import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/cot/cot_event.dart';
import '../core/cot/shapes.dart';
import '../core/geo.dart';
import '../core/settings.dart';
import 'item_sheet.dart';
import 'map_screen.dart' show affiliationColor;

/// Teammates and map points, nearest first, with range and bearing to each.
class ContactsScreen extends StatelessWidget {
  const ContactsScreen({super.key, required this.onShowOnMap});

  final void Function(double lat, double lon) onShowOnMap;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final s = app.settings;

    double range(CotEvent e) => app.rangeAndBearing(e.lat, e.lon)?.$1 ?? double.infinity;
    List<CotEvent> sorted(Iterable<CotEvent> items) {
      final list = items.toList();
      if (app.hasFix) {
        list.sort((a, b) => range(a).compareTo(range(b)));
      } else {
        list.sort((a, b) => a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));
      }
      return list;
    }

    final contacts = sorted(app.contacts.values);
    final markers = sorted(app.markers.values);

    Widget tile(CotEvent e, {required bool isContact}) {
      final rb = app.rangeAndBearing(e.lat, e.lon);
      final age = DateTime.now().toUtc().difference(e.receivedAt);
      final navigating = app.navTarget?.uid == e.uid;
      return ListTile(
        leading: isContact
            ? Opacity(
                opacity: e.isStale ? 0.4 : 1,
                child: CircleAvatar(
                  backgroundColor: teamColor(e.team),
                  radius: 16,
                  child: e.source.isRadio
                      ? const Icon(Icons.settings_input_antenna, size: 16, color: Colors.black)
                      : null,
                ),
              )
            : isShapeType(e.type)
                ? Icon(e.type == 'b-m-r' ? Icons.route : Icons.polyline,
                    color: Color((MapShape.fromEvent(e)?.strokeArgb ?? -1) & 0xFFFFFFFF))
                : Icon(e.type.startsWith('b-m-p-w') ? Icons.flag : Icons.place,
                    color: e.colorArgb != null ? Color(e.colorArgb! & 0xFFFFFFFF) : affiliationColor(e.affiliation)),
        title: Text(e.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          isContact
              ? '${e.role ?? 'Team Member'} · ${e.isStale ? 'stale, ' : ''}${formatAge(age)} ago'
              : ((e.remarks ?? '').isNotEmpty ? e.remarks! : (app.isOwnMarker(e.uid) ? 'Placed by me' : sourceLabel(e))),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (rb != null)
              Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(formatDistance(rb.$1, s.units),
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                  Text(formatBearing(rb.$2), style: const TextStyle(color: Colors.white60)),
                ],
              ),
            IconButton(
              icon: Icon(navigating ? Icons.near_me : Icons.near_me_outlined,
                  color: navigating ? const Color(0xFFFFA726) : null),
              tooltip: navigating ? 'Stop navigating' : 'Navigate',
              onPressed: () => navigating ? app.navigateTo(null) : app.navigateToItem(e),
            ),
          ],
        ),
        onTap: () => showItemSheet(context, e.uid, onShowOnMap: onShowOnMap),
      );
    }

    Widget header(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Text(text.toUpperCase(),
              style: TextStyle(
                  fontSize: 12,
                  letterSpacing: 0.8,
                  fontWeight: FontWeight.w700,
                  color: Theme.of(context).colorScheme.primary)),
        );

    return Scaffold(
      appBar: AppBar(title: const Text('Team & objectives')),
      body: contacts.isEmpty && markers.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Text(
                  'Nobody here yet.\n\nTeammates appear when a TAK server, the network mesh or a Meshtastic '
                  'radio is connected. Long-press the map to place an objective.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white60),
                ),
              ),
            )
          : ListView(
              children: [
                if (contacts.isNotEmpty) header('Team (${contacts.length})'),
                for (final c in contacts) tile(c, isContact: true),
                if (markers.isNotEmpty) header('Points (${markers.length})'),
                for (final m in markers) tile(m, isContact: false),
              ],
            ),
    );
  }
}
