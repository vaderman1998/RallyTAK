import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/settings.dart';

/// One line saying what the lock currently covers.
String describeAdminLock(Settings s) {
  final parts = [
    if (s.lockReporting) 'reporting settings locked',
    if (s.blockMarkerSharing) 'no sharing points',
    if (s.blockShapeSharing) 'no sharing routes or shapes',
    if (s.blockChat) 'no sending chat',
  ];
  final by = {for (final p in s.serverPolicies) p.serverName}.join(', ');
  if (parts.isEmpty) return 'Passcode set, nothing locked yet';
  return 'On: ${parts.join(', ')}${by.isEmpty ? '' : ' (set by $by)'}';
}

/// Says which servers hold a restriction and when that lapses, or null when
/// none does.
String? _forcedNote(List<ServerPolicy> by) {
  if (by.isEmpty) return null;
  final until = by.map((p) => p.expires).reduce((a, b) => a.isAfter(b) ? a : b).toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return 'Set by ${by.map((p) => p.serverName).toSet().join(', ')}. Lapses ${until.day}/${until.month} '
      '${two(until.hour)}:${two(until.minute)} unless the server renews it.';
}

/// Opens the lock settings, asking for the passcode first, or for a new one
/// when there is no lock yet.
Future<void> openAdminLock(BuildContext context) async {
  final s = context.read<Settings>();
  final bool ok;
  if (s.adminLocked) {
    ok = await askAdminPasscode(context, s);
  } else if (s.serverPolicies.isNotEmpty) {
    // Nothing here to guard: a server's restrictions cannot be changed on
    // the device, only looked at.
    ok = true;
  } else {
    ok = await _newPasscode(context, s);
  }
  if (ok && context.mounted) {
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const AdminLockScreen()));
  }
}

Future<bool> askAdminPasscode(BuildContext context, Settings s) async {
  final c = TextEditingController();
  String? error;
  final ok = await showDialog<bool>(
    context: context,
    builder: (d) => StatefulBuilder(
      builder: (d, setDialog) {
        void submit() {
          if (s.checkAdminPasscode(c.text)) return Navigator.pop(d, true);
          c.clear();
          setDialog(() => error = 'Wrong passcode');
        }

        return AlertDialog(
          title: const Text('Admin passcode'),
          content: TextField(
            controller: c,
            autofocus: true,
            obscureText: true,
            decoration: InputDecoration(labelText: 'Passcode', errorText: error),
            onSubmitted: (_) => submit(),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
            FilledButton(onPressed: submit, child: const Text('Unlock')),
          ],
        );
      },
    ),
  );
  return ok == true;
}

Future<bool> _newPasscode(BuildContext context, Settings s) async {
  final a = TextEditingController();
  final b = TextEditingController();
  String? error;
  final ok = await showDialog<bool>(
    context: context,
    builder: (d) => StatefulBuilder(
      builder: (d, setDialog) {
        void submit() {
          if (a.text.length < 4) return setDialog(() => error = 'Use at least 4 characters');
          if (a.text != b.text) return setDialog(() => error = 'The two do not match');
          s.setAdminPasscode(a.text);
          Navigator.pop(d, true);
        }

        return AlertDialog(
          title: const Text('Choose an admin passcode'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Anyone with this passcode can change or remove the lock. Keep a note of it: '
                  'without it the only way out is to reinstall the app.'),
              const SizedBox(height: 12),
              TextField(
                controller: a,
                autofocus: true,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Passcode'),
              ),
              TextField(
                controller: b,
                obscureText: true,
                decoration: InputDecoration(labelText: 'Passcode again', errorText: error),
                onSubmitted: (_) => submit(),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
            FilledButton(onPressed: submit, child: const Text('Set passcode')),
          ],
        );
      },
    ),
  );
  return ok == true;
}

class AdminLockScreen extends StatelessWidget {
  const AdminLockScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<Settings>();
    final own = s.adminLocked;
    Widget lock({
      required IconData icon,
      required String title,
      required String subtitle,
      required String name,
      required bool value,
      required List<ServerPolicy> forced,
      required ValueChanged<bool> onChanged,
    }) {
      final note = _forcedNote(forced);
      return SwitchListTile(
        secondary: Icon(icon),
        title: Text(title),
        subtitle: Text(note ?? subtitle),
        isThreeLine: note != null,
        value: value,
        // A server's restriction cannot be switched off here.
        onChanged: forced.isNotEmpty || !own ? null : onChanged,
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Admin lock')),
      body: ListView(
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text(
              'Set the reporting intervals the way you want them first, then lock them here. '
              'Whatever is switched on below cannot be changed without the passcode.',
              style: TextStyle(color: Colors.white70),
            ),
          ),
          lock(
            icon: Icons.timer_outlined,
            title: 'Lock position reporting',
            subtitle: '"Share my position", the reporting intervals, "Stale after" and the GPS interval',
            name: 'lockReporting',
            value: s.lockReporting,
            forced: s.forcedBy((p) => p.lockReporting),
            onChanged: (v) => s.lockReporting = v,
          ),
          lock(
            icon: Icons.add_location_alt_outlined,
            title: 'Stop sharing points',
            subtitle: 'Points can still be dropped for this map, but are not sent',
            name: 'blockMarkerSharing',
            value: s.blockMarkerSharing,
            forced: s.forcedBy((p) => p.blockMarkerSharing),
            onChanged: (v) => s.blockMarkerSharing = v,
          ),
          lock(
            icon: Icons.draw_outlined,
            title: 'Stop sharing routes and shapes',
            subtitle: 'They can still be drawn for this map, but are not sent',
            name: 'blockShapeSharing',
            value: s.blockShapeSharing,
            forced: s.forcedBy((p) => p.blockShapeSharing),
            onChanged: (v) => s.blockShapeSharing = v,
          ),
          lock(
            icon: Icons.chat_outlined,
            title: 'Stop sending chat',
            subtitle: 'Messages from others can still be read',
            name: 'blockChat',
            value: s.blockChat,
            forced: s.forcedBy((p) => p.blockChat),
            onChanged: (v) => s.blockChat = v,
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Text(
              'With either kind of sharing stopped, data packages cannot be sent or posted from this device, '
              'since they can carry map items.',
              style: TextStyle(color: Colors.white60, fontSize: 12),
            ),
          ),
          const Divider(),
          if (!own)
            ListTile(
              leading: const Icon(Icons.password),
              title: const Text('Set a passcode'),
              subtitle: const Text('To add locks of your own on this device'),
              onTap: () => _newPasscode(context, s),
            ),
          if (own) ListTile(
            leading: const Icon(Icons.lock_open_outlined),
            title: const Text('Remove the lock'),
            subtitle: const Text('Clears the passcode and what was switched on here. A server\u2019s restrictions stay.'),
            onTap: () {
              s.clearAdminLock();
              Navigator.pop(context);
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Admin lock removed')));
            },
          ),
        ],
      ),
    );
  }
}
