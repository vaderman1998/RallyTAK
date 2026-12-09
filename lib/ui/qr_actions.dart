import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/settings.dart';
import '../core/tak/preference_link.dart';
import '../core/tak/provisioning.dart';
import 'admin_lock_screen.dart';
import 'qr_scan_screen.dart';
import 'servers_screen.dart';
import 'settings_screen.dart' show describeInterval;

void _toast(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 5)));

/// Opens the camera and acts on the code it reads: a server sign-in code
/// starts the sign-in, a settings code is applied after asking.
Future<void> scanQrCode(BuildContext context) async {
  final text = await Navigator.push(
    context,
    MaterialPageRoute<String>(
      builder: (_) => const QrScanScreen(
        title: 'Scan a QR code',
        hint: 'Point the camera at a TAK server sign-in code or a settings code',
      ),
    ),
  );
  if (text == null || !context.mounted) return;
  final link = EnrollLink.parse(text);
  if (link != null) {
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => EnrollScreen(link: link)));
    return;
  }
  final prefs = PreferenceLink.parse(text);
  if (prefs != null) return applyPreferenceCode(context, prefs);
  _toast(context, 'That is not a code RallyTAK can use');
}

class _Change {
  _Change(this.label, this.apply);
  final String label;
  final void Function() apply;
}

/// Applies the settings from a scanned code, after showing what will change.
///
/// A code may switch locks on or off, so on a device that already has an
/// admin passcode it is asked for first: otherwise anyone could undo a lock
/// with a code of their own. A code can only lock a device that has a
/// passcode, or that it gives one to.
Future<void> applyPreferenceCode(BuildContext context, Map<String, String> prefs) async {
  final s = context.read<Settings>();
  String? get(List<String> names) => names.map((n) => prefs[n]).whereType<String>().firstOrNull;

  final identity = <_Change>[];
  final reporting = <_Change>[];
  final locks = <_Change>[];

  final callsign = get(['callsign', 'locationCallsign']);
  if (callsign != null && callsign.isNotEmpty) {
    identity.add(_Change('Callsign: $callsign', () => s.callsign = callsign));
  }
  final teamIn = get(['team', 'locationTeam'])?.replaceAll(RegExp(r'[\s_]'), '').toLowerCase();
  final team = teamColors.keys.where((k) => k.replaceAll(' ', '').toLowerCase() == teamIn).firstOrNull;
  if (team != null) identity.add(_Change('Team: $team', () => s.team = team));

  void interval(List<String> names, String label, void Function(int) set) {
    final v = int.tryParse(get(names) ?? '');
    if (v != null && v > 0) reporting.add(_Change('$label: ${describeInterval(v)}', () => set(v)));
  }

  final share = PreferenceLink.asBool(get(['broadcastPosition']));
  if (share != null) {
    reporting.add(_Change('Share my position: ${share ? 'on' : 'off'}', () => s.broadcastPosition = share));
  }
  interval(['serverIntervalSec', 'dispatchLocationCotInterval', 'locationReportingInterval'], 'TAK server interval',
      (v) => s.serverIntervalSec = v);
  interval(['meshSaIntervalSec'], 'Network mesh interval', (v) => s.meshSaIntervalSec = v);
  interval(['meshtasticIntervalSec'], 'Meshtastic interval', (v) => s.meshtasticIntervalSec = v);
  interval(['staleSec'], 'Stale after', (v) => s.staleSec = v);
  interval(['gpsIntervalSec'], 'GPS update interval', (v) => s.gpsIntervalSec = v);

  void lock(String name, String label, void Function(bool) set) {
    final v = PreferenceLink.asBool(get([name]));
    if (v != null) locks.add(_Change('$label: ${v ? 'on' : 'off'}', () => set(v)));
  }

  lock('lockReporting', 'Lock position reporting', (v) => s.lockReporting = v);
  lock('blockMarkerSharing', 'Stop sharing points', (v) => s.blockMarkerSharing = v);
  lock('blockShapeSharing', 'Stop sharing routes and shapes', (v) => s.blockShapeSharing = v);
  lock('blockChat', 'Stop sending chat', (v) => s.blockChat = v);
  final passcode = get(['adminPasscode']);
  final newPasscode = passcode != null && passcode.length >= 4 ? passcode : null;

  if (identity.isEmpty && reporting.isEmpty && locks.isEmpty && newPasscode == null) {
    return _toast(context, 'That code has no settings RallyTAK uses');
  }

  final notes = <String>[];
  final touchesLock = locks.isNotEmpty || newPasscode != null;
  if (s.adminLocked && (touchesLock || (reporting.isNotEmpty && s.lockReporting))) {
    if (!await askAdminPasscode(context, s)) return;
    if (!context.mounted) return;
  }
  if (reporting.isNotEmpty && s.forcedBy((p) => p.lockReporting).isNotEmpty) {
    reporting.clear();
    notes.add('Position reporting is locked by a server, so those settings are left alone.');
  }
  if (locks.isNotEmpty && !s.adminLocked && newPasscode == null) {
    locks.clear();
    notes.add('The locks in this code are skipped: the code carries no admin passcode and none is set here.');
  }
  final setsPasscode = newPasscode != null && (locks.isNotEmpty || s.adminLocked);
  final all = [...identity, ...reporting, ...locks];
  if (all.isEmpty && !setsPasscode) return _toast(context, notes.join(' '));

  final ok = await showDialog<bool>(
    context: context,
    builder: (d) => AlertDialog(
      title: const Text('Apply these settings?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final c in all) Padding(padding: const EdgeInsets.only(bottom: 4), child: Text('• ${c.label}')),
            if (setsPasscode) const Text('• Sets the admin passcode'),
            for (final n in notes)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(n, style: const TextStyle(color: Colors.white60, fontSize: 12)),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Apply')),
      ],
    ),
  );
  if (ok != true) return;
  // The passcode first: the locks only count once there is one.
  if (setsPasscode) s.setAdminPasscode(newPasscode);
  for (final c in all) {
    c.apply();
  }
  if (context.mounted) _toast(context, 'Settings applied');
}
