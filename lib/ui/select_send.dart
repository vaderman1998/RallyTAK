import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/cot/cot_event.dart';
import '../core/settings.dart';
import 'item_sheet.dart' show sourceLabel;
import 'packages_screen.dart';

/// What can be done with a set of map items picked on the map. Returns
/// true when the selection should be cleared afterwards.
Future<bool> showSelectionActions(BuildContext context, Set<String> uids) async {
  final app = context.read<AppState>();
  final messenger = ScaffoldMessenger.of(context);
  final items = uids.map((u) => app.markers[u]).whereType<CotEvent>().toList();
  if (items.isEmpty) return true;
  final n = items.length;
  final label = '$n item${n == 1 ? '' : 's'}';
  final shareable = items.where(app.canShareItem).length;

  final choice = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (sheet) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(title: Text(label, style: Theme.of(sheet).textTheme.titleMedium)),
          if (shareable < n)
            ListTile(
              dense: true,
              leading: const Icon(Icons.lock_outline, size: 20),
              title: Text(shareable == 0
                  ? 'Sharing these is switched off by the administrator'
                  : '${n - shareable} cannot be shared: switched off by the administrator'),
            ),
          ListTile(
            leading: const Icon(Icons.campaign_outlined),
            title: const Text('Send to everyone'),
            subtitle: const Text('Every server, the network mesh and any radio set to carry markers'),
            enabled: shareable > 0,
            onTap: () => Navigator.pop(sheet, 'all'),
          ),
          ListTile(
            leading: const Icon(Icons.person_outline),
            title: const Text('Send to chosen contacts'),
            subtitle: const Text('Only the people you pick receive them'),
            enabled: shareable > 0 && app.contacts.isNotEmpty,
            onTap: () => Navigator.pop(sheet, 'some'),
          ),
          ListTile(
            leading: const Icon(Icons.folder_zip_outlined),
            title: const Text('Make a data package'),
            subtitle: const Text('To send through a server or save as a file'),
            onTap: () => Navigator.pop(sheet, 'package'),
          ),
          ListTile(
            leading: const Icon(Icons.delete_outline),
            title: const Text('Delete'),
            subtitle: const Text('Shared items of mine are deleted for everyone'),
            onTap: () => Navigator.pop(sheet, 'delete'),
          ),
        ],
      ),
    ),
  );
  if (choice == null || !context.mounted) return false;

  String held(int blocked) => blocked == 0 ? '' : ' $blocked held back by the administrator.';

  switch (choice) {
    case 'all':
      final r = app.shareItems(uids);
      messenger.showSnackBar(SnackBar(
          content: Text('Sent ${r.sent} item${r.sent == 1 ? '' : 's'} to everyone.${held(r.blocked)}')));
      return true;

    case 'some':
      final chosen = await _pickContacts(context, app);
      if (chosen == null || chosen.isEmpty) return false;
      final r = await app.sendItemsTo(uids, chosen);
      final missed = r.unreached.isEmpty
          ? ''
          : ' Not reached: ${r.unreached.join(', ')} (heard only by radio, or no server is connected).';
      messenger.showSnackBar(SnackBar(
        content: Text('Sent ${r.sent} item${r.sent == 1 ? '' : 's'} to '
            '${chosen.length - r.unreached.length} contact${chosen.length - r.unreached.length == 1 ? '' : 's'}.'
            '${held(r.blocked)}$missed'),
        duration: const Duration(seconds: 6),
      ));
      return r.sent > 0;

    case 'package':
      final name = TextEditingController(text: 'Package ${app.packages.length + 1}');
      final ok = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text('Data package of $label'),
          content: TextField(
              controller: name, autofocus: true, decoration: const InputDecoration(labelText: 'Name')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Make')),
          ],
        ),
      );
      if (ok != true) return false;
      await app.createPackage(name.text.trim().isEmpty ? 'Package' : name.text.trim(), uids);
      if (context.mounted) {
        Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const PackagesScreen()));
      }
      return true;

    case 'delete':
      final ok = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text('Delete $label?'),
          content: const Text('Items of mine that were shared are deleted for everyone. '
              'Items from other people are only removed from my map.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Delete')),
          ],
        ),
      );
      if (ok != true) return false;
      for (final uid in uids.toList()) {
        app.deleteMarker(uid, tellOthers: app.isOwnMarker(uid));
      }
      return true;
  }
  return false;
}

Future<List<String>?> _pickContacts(BuildContext context, AppState app) {
  final people = app.contacts.values.toList()
    ..sort((a, b) => a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));
  final chosen = <String>{};
  return showDialog<List<String>>(
    context: context,
    builder: (d) => StatefulBuilder(
      builder: (d, setD) => AlertDialog(
        title: const Text('Send to'),
        contentPadding: const EdgeInsets.fromLTRB(0, 12, 0, 0),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final c in people)
                CheckboxListTile(
                  dense: true,
                  secondary: Icon(Icons.circle, size: 14, color: teamColor(c.team)),
                  title: Text(c.displayName),
                  subtitle: Text(sourceLabel(c)),
                  value: chosen.contains(c.uid),
                  onChanged: (v) => setD(() => v == true ? chosen.add(c.uid) : chosen.remove(c.uid)),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(
            onPressed: chosen.isEmpty ? null : () => Navigator.pop(d, chosen.toList()),
            child: Text(chosen.isEmpty ? 'Send' : 'Send to ${chosen.length}'),
          ),
        ],
      ),
    ),
  );
}
