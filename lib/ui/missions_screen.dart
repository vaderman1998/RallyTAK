import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/geo.dart';
import '../core/map/kml.dart';
import '../core/tak/missions.dart';
import '../core/tak/tak_connection.dart' show LinkState;
import '../core/tak/tak_http.dart';
import 'item_sheet.dart';
import 'layers_sheet.dart' show formatBytes;
import 'more_screen.dart' show showImportResult;
import 'settings_screen.dart' show SectionHeader;

void _toast(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

String _when(DateTime? t) => t == null ? '' : '${formatAge(DateTime.now().toUtc().difference(t))} ago';

/// Asks for a mission's password. Returns null if cancelled.
Future<String?> _askPassword(BuildContext context, String mission) {
  final ctl = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (d) => AlertDialog(
      title: Text('Password for "$mission"'),
      content: TextField(
        controller: ctl,
        obscureText: true,
        autofocus: true,
        decoration: const InputDecoration(labelText: 'Mission password'),
        onSubmitted: (v) => Navigator.pop(d, v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(d, ctl.text), child: const Text('Subscribe')),
      ],
    ),
  );
}

/// Data Sync: the missions on each connected TAK server.
class MissionsScreen extends StatefulWidget {
  const MissionsScreen({super.key});

  @override
  State<MissionsScreen> createState() => _MissionsScreenState();
}

class _MissionsScreenState extends State<MissionsScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _refreshAll());
  }

  void _refreshAll() {
    final app = context.read<AppState>();
    for (final c in app.connections.values.where((c) => c.config.tls)) {
      app.refreshMissions(c.config.id);
    }
  }

  Future<void> _create(List<(String, String)> servers) async {
    final app = context.read<AppState>();
    final name = TextEditingController();
    final description = TextEditingController();
    final password = TextEditingController();
    var serverId = servers.first.$1;
    String? error;
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, setD) => AlertDialog(
          title: const Text('New mission'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (servers.length > 1)
                  DropdownButtonFormField<String>(
                    initialValue: serverId,
                    decoration: const InputDecoration(labelText: 'Server'),
                    items: [for (final s in servers) DropdownMenuItem(value: s.$1, child: Text(s.$2))],
                    onChanged: (v) => serverId = v ?? serverId,
                  ),
                TextField(
                  controller: name,
                  autocorrect: false,
                  decoration: InputDecoration(labelText: 'Name', errorText: error),
                ),
                TextField(controller: description, decoration: const InputDecoration(labelText: 'Description')),
                TextField(
                  controller: password,
                  obscureText: true,
                  decoration: const InputDecoration(
                      labelText: 'Password (optional)', helperText: 'Others need it to subscribe'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                final n = name.text.trim();
                if (n.isEmpty) return setD(() => error = 'Give the mission a name');
                if (n.contains('/')) return setD(() => error = 'The name cannot contain "/"');
                Navigator.pop(d, true);
              },
              child: const Text('Create'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final problem = await app.createMission(serverId, name.text.trim(),
        description: description.text.trim(), password: password.text);
    messenger.showSnackBar(SnackBar(content: Text(problem == null ? 'Mission created' : 'Not created: $problem')));
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final servers = app.connections.values.where((c) => c.config.tls).toList();
    final connected = [
      for (final c in servers)
        if (c.state.value == LinkState.connected) (c.config.id, c.config.name)
    ];

    return Scaffold(
      appBar: AppBar(
        title: const Text('Data Sync'),
        actions: [
          IconButton(icon: const Icon(Icons.refresh), tooltip: 'Refresh', onPressed: _refreshAll),
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: 'New mission',
            onPressed: connected.isEmpty ? null : () => _create(connected),
          ),
        ],
      ),
      body: ListView(
        children: [
          if (servers.isEmpty)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                'Data Sync needs a TAK server with an encrypted (TLS) connection. '
                'Add one under Settings → TAK servers.',
                style: TextStyle(color: Colors.white60),
              ),
            ),
          for (final c in servers) ...[
            SectionHeader(c.config.name),
            if (app.isMissionBusy(c.config.id)) const LinearProgressIndicator(),
            if (app.missionErrors[c.config.id] != null)
              ListTile(
                leading: const Icon(Icons.error_outline, color: Color(0xFFEF5350)),
                title: const Text('Could not load missions'),
                subtitle: Text('${app.missionErrors[c.config.id]}\nData Sync uses the server\'s API port '
                    '(${c.config.apiPort}), which you can change in the server\'s settings.'),
                isThreeLine: true,
              )
            else if (app.serverMissions[c.config.id]?.isEmpty ?? false)
              const ListTile(
                leading: Icon(Icons.inbox_outlined),
                title: Text('No missions'),
                subtitle: Text('None exist on this server that your account can see.'),
              ),
            // Subscribed missions first, including any the list no longer shows.
            for (final m in _ordered(app, c.config.id))
              Builder(builder: (context) {
                final sub = app.missionSub(c.config.id, m.name);
                final detail = app.missionDetails[AppState.missionKey(c.config.id, m.name)] ?? m;
                return ListTile(
                  leading: Icon(sub != null ? Icons.sync : (m.passwordProtected ? Icons.lock_outline : Icons.sync_disabled),
                      color: sub != null ? const Color(0xFF66BB6A) : null),
                  title: Text(m.name),
                  subtitle: Text([
                    if (sub != null) 'Subscribed · ${sub.roleLabel}' else 'Not subscribed',
                    '${detail.items.length} item${detail.items.length == 1 ? '' : 's'}',
                    '${detail.files.length} file${detail.files.length == 1 ? '' : 's'}',
                    if (detail.logs.isNotEmpty) '${detail.logs.length} log entr${detail.logs.length == 1 ? 'y' : 'ies'}',
                    if (m.description.isNotEmpty) m.description,
                  ].join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                          builder: (_) => MissionDetailScreen(serverId: c.config.id, mission: m.name))),
                );
              }),
          ],
          if (servers.isNotEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'Subscribe to a mission to put its map items on your map and keep them up to date. '
                'To add one of your own markers to a mission, open the marker and choose "Add to mission".',
                style: TextStyle(color: Colors.white60, fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }

  List<Mission> _ordered(AppState app, String serverId) {
    final listed = app.serverMissions[serverId] ?? const <Mission>[];
    final subs = app.missionSubs[serverId] ?? const <String, MissionSubscription>{};
    final names = listed.map((m) => m.name).toSet();
    return [
      ...listed.where((m) => subs.containsKey(m.name)),
      for (final s in subs.keys)
        if (!names.contains(s)) app.missionDetails[AppState.missionKey(serverId, s)] ?? Mission(name: s),
      ...listed.where((m) => !subs.containsKey(m.name)),
    ];
  }
}

/// One mission: subscribe, see its items and files, add and remove content.
class MissionDetailScreen extends StatefulWidget {
  const MissionDetailScreen({super.key, required this.serverId, required this.mission});

  final String serverId;
  final String mission;

  @override
  State<MissionDetailScreen> createState() => _MissionDetailScreenState();
}

class _MissionDetailScreenState extends State<MissionDetailScreen> {
  String? _working;

  String get _id => widget.serverId;
  String get _name => widget.mission;

  @override
  void initState() {
    super.initState();
    final app = context.read<AppState>();
    if (app.missionSub(_id, _name) != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => app.syncMission(_id, _name));
    }
  }

  /// Runs an action and reports how it went.
  Future<bool> _run(String doing, Future<String?> Function() action, {String? done}) async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _working = doing);
    final problem = await action();
    if (mounted) setState(() => _working = null);
    if (problem != null) {
      messenger.showSnackBar(SnackBar(content: Text('$doing failed: $problem')));
    } else if (done != null) {
      messenger.showSnackBar(SnackBar(content: Text(done)));
    }
    return problem == null;
  }

  Future<bool> _confirm(String title, String body, String action) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: Text(action)),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _subscribe(bool needsPassword) async {
    final app = context.read<AppState>();
    String? password;
    if (needsPassword) {
      password = await _askPassword(context, _name);
      if (password == null) return;
    }
    await _run('Subscribing', () => app.subscribeMission(_id, _name, password: password), done: 'Subscribed');
  }

  Future<void> _unsubscribe() async {
    final app = context.read<AppState>();
    final ok = await _confirm('Unsubscribe from "$_name"?',
        'Its items are taken off your map and you stop receiving changes. The mission itself is untouched.', 'Unsubscribe');
    if (ok) await _run('Unsubscribing', () => app.unsubscribeMission(_id, _name), done: 'Unsubscribed');
  }

  Future<void> _delete() async {
    final app = context.read<AppState>();
    final nav = Navigator.of(context);
    final ok = await _confirm('Delete "$_name" for everyone?',
        'The mission is removed from the server for all subscribers. This cannot be undone.', 'Delete mission');
    if (!ok) return;
    if (await _run('Deleting', () => app.deleteMission(_id, _name), done: 'Mission deleted')) nav.pop();
  }

  /// Writes a new log entry, or edits [existing].
  Future<void> _writeLog([MissionLogEntry? existing]) async {
    final app = context.read<AppState>();
    final text = TextEditingController(text: existing?.content ?? '');
    final content = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(existing == null ? 'New log entry' : 'Edit log entry'),
        content: TextField(
          controller: text,
          autofocus: true,
          minLines: 3,
          maxLines: 8,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(hintText: 'What happened?', border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              if (text.text.trim().isNotEmpty) Navigator.pop(d, text.text.trim());
            },
            child: Text(existing == null ? 'Add' : 'Save'),
          ),
        ],
      ),
    );
    if (content == null || content == existing?.content) return;
    await _run(existing == null ? 'Adding the entry' : 'Saving the entry',
        () => app.saveMissionLog(_id, _name, content, existing: existing));
  }

  Future<void> _deleteLog(MissionLogEntry entry) async {
    final app = context.read<AppState>();
    final ok = await _confirm('Delete this log entry?', 'It is removed for every subscriber.', 'Delete');
    if (ok) await _run('Deleting the entry', () => app.deleteMissionLog(_id, _name, entry));
  }

  Future<void> _upload() async {
    final app = context.read<AppState>();
    final picked = await FilePicker.pickFiles(dialogTitle: 'Choose a file to add to the mission');
    final path = picked.firstOrNull?.path;
    if (path == null || !mounted) return;
    final file = File(path);
    final size = await file.length();
    if (size > 50 * 1024 * 1024) {
      if (mounted) _toast(context, 'That file is over 50 MB, which is more than this app will upload');
      return;
    }
    final bytes = await file.readAsBytes();
    await _run('Upload', () => app.addFileToMission(_id, _name, p.basename(path), bytes), done: 'File added');
  }

  Future<void> _download(MissionFile f) async {
    final app = context.read<AppState>();
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _working = 'Downloading');
    try {
      final bytes = await app.downloadMissionFile(_id, f);
      if (mounted) setState(() => _working = null);
      // KML and KMZ can go straight onto the map.
      if (KmlFile.looksLike(bytes, f.name) && mounted) {
        final onMap = await showDialog<bool>(
          context: context,
          builder: (d) => AlertDialog(
            title: Text(f.name),
            content: const Text('Put its points, lines, areas and image overlays on the map, or save the file?'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Save the file')),
              FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Put on the map')),
            ],
          ),
        );
        if (onMap == null) return;
        if (onMap) {
          final result = await app.importFile(bytes, f.name);
          if (mounted) await showImportResult(context, result);
          return;
        }
      }
      final saved = await FilePicker.saveFile(dialogTitle: 'Save ${f.name}', fileName: f.name, bytes: bytes);
      if (saved != null) messenger.showSnackBar(SnackBar(content: Text('Saved ${f.name}')));
    } on FormatException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Download failed: ${TakHttp.describe(e)}')));
    } finally {
      if (mounted) setState(() => _working = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final key = AppState.missionKey(_id, _name);
    final sub = app.missionSub(_id, _name);
    final listed = app.serverMissions[_id]?.where((m) => m.name == _name).firstOrNull;
    final m = app.missionDetails[key] ?? listed ?? Mission(name: _name);
    final changes = app.missionChanges[key] ?? const <MissionChange>[];
    final busy = _working != null || app.isMissionBusy(_id, _name);
    final connected = app.connections[_id]?.state.value == LinkState.connected;
    final canWrite = sub?.canWrite ?? false;
    String who(String? uid) =>
        uid == null ? '' : (uid == app.settings.uid ? 'me' : (app.contacts[uid]?.displayName ?? uid));

    return Scaffold(
      appBar: AppBar(
        title: Text(_name),
        actions: [
          if (sub != null)
            IconButton(
              icon: const Icon(Icons.refresh),
              tooltip: 'Sync now',
              onPressed: busy ? null : () => _run('Sync', () => app.syncMission(_id, _name)),
            ),
          if (sub?.isOwner ?? false)
            IconButton(icon: const Icon(Icons.delete_outline), tooltip: 'Delete mission', onPressed: busy ? null : _delete),
        ],
      ),
      body: ListView(
        children: [
          if (busy) const LinearProgressIndicator(),
          if (!connected)
            const ListTile(
              leading: Icon(Icons.link_off, color: Color(0xFFFFCA28)),
              title: Text('Server not connected'),
              subtitle: Text('Showing what was last synced. Changes resume when the server is back.'),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (m.description.isNotEmpty) Text(m.description),
                const SizedBox(height: 4),
                Text(
                  [
                    if (m.creatorUid != null) 'Created by ${who(m.creatorUid)}',
                    if (m.createTime != null) _when(m.createTime),
                    if (m.passwordProtected) 'password protected',
                    if (sub != null) 'you: ${sub.roleLabel.toLowerCase()}',
                  ].join(' · '),
                  style: const TextStyle(color: Colors.white60, fontSize: 12),
                ),
                const SizedBox(height: 12),
                if (sub == null)
                  FilledButton.icon(
                    icon: const Icon(Icons.sync),
                    label: const Text('Subscribe'),
                    onPressed: busy || !connected ? null : () => _subscribe(m.passwordProtected),
                  )
                else
                  OutlinedButton.icon(
                    icon: const Icon(Icons.sync_disabled),
                    label: const Text('Unsubscribe'),
                    onPressed: busy ? null : _unsubscribe,
                  ),
              ],
            ),
          ),
          if (sub == null)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('Subscribe to put this mission\'s items on your map and see its files.',
                  style: TextStyle(color: Colors.white60)),
            )
          else ...[
            SectionHeader('Map items (${m.items.length})'),
            if (m.items.isEmpty)
              const ListTile(dense: true, title: Text('None yet', style: TextStyle(color: Colors.white60))),
            for (final i in m.items)
              Builder(builder: (context) {
                final onMap = app.markers[i.uid] ?? app.contacts[i.uid];
                return ListTile(
                  dense: true,
                  leading: const Icon(Icons.place_outlined),
                  title: Text(onMap?.displayName ?? i.name),
                  subtitle: Text([
                    if (i.type != null) i.type!,
                    if (i.creatorUid != null) 'by ${who(i.creatorUid)}',
                    _when(i.time),
                  ].where((s) => s.isNotEmpty).join(' · ')),
                  trailing: canWrite
                      ? IconButton(
                          icon: const Icon(Icons.remove_circle_outline),
                          tooltip: 'Remove from mission',
                          onPressed: busy
                              ? null
                              : () async {
                                  final ok = await _confirm('Remove "${i.name}" from the mission?',
                                      'It is removed for every subscriber.', 'Remove');
                                  if (ok) await _run('Removing', () => app.removeFromMission(_id, _name, uid: i.uid));
                                },
                        )
                      : null,
                  onTap: onMap == null
                      ? null
                      : () => showItemSheet(context, i.uid, onShowOnMap: (lat, lon) {
                            Navigator.of(context).popUntil((r) => r.isFirst);
                            app.onShowOnMap?.call(lat, lon);
                          }),
                );
              }),
            SectionHeader('Files (${m.files.length})'),
            for (final f in m.files)
              ListTile(
                dense: true,
                leading: const Icon(Icons.insert_drive_file_outlined),
                title: Text(f.name),
                subtitle: Text([
                  if (f.size != null) formatBytes(f.size!),
                  if (f.submitter != null) 'by ${who(f.submitter)}',
                  _when(f.time),
                ].where((s) => s.isNotEmpty).join(' · ')),
                trailing: PopupMenuButton<String>(
                  enabled: !busy,
                  onSelected: (action) async {
                    if (action == 'save') await _download(f);
                    if (action == 'remove') {
                      final ok = await _confirm(
                          'Remove "${f.name}" from the mission?', 'It is removed for every subscriber.', 'Remove');
                      if (ok) await _run('Removing', () => app.removeFromMission(_id, _name, hash: f.hash));
                    }
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'save', child: Text('Download')),
                    if (canWrite) const PopupMenuItem(value: 'remove', child: Text('Remove from mission')),
                  ],
                ),
                onTap: busy ? null : () => _download(f),
              ),
            if (canWrite)
              ListTile(
                leading: const Icon(Icons.upload_file),
                title: const Text('Add a file'),
                enabled: !busy && connected,
                onTap: _upload,
              ),
            SectionHeader('Log (${m.logs.length})'),
            if (m.logs.isEmpty)
              const ListTile(dense: true, title: Text('No entries yet', style: TextStyle(color: Colors.white60))),
            for (final l in m.logs)
              Builder(builder: (context) {
                // Authors manage their own entries; the mission's owner can
                // manage anyone's.
                final mine = canWrite && (l.creatorUid == app.settings.uid || sub.isOwner);
                return ListTile(
                  leading: const Icon(Icons.notes),
                  title: Text(l.content),
                  subtitle: Text([if (l.creatorUid != null) who(l.creatorUid), _when(l.dtg)]
                      .where((s) => s.isNotEmpty)
                      .join(' · ')),
                  trailing: mine
                      ? PopupMenuButton<String>(
                          enabled: !busy,
                          onSelected: (action) => action == 'edit' ? _writeLog(l) : _deleteLog(l),
                          itemBuilder: (_) => const [
                            PopupMenuItem(value: 'edit', child: Text('Edit')),
                            PopupMenuItem(value: 'delete', child: Text('Delete')),
                          ],
                        )
                      : null,
                );
              }),
            if (canWrite)
              ListTile(
                leading: const Icon(Icons.edit_note),
                title: const Text('Add a log entry'),
                enabled: !busy && connected,
                onTap: _writeLog,
              ),
            if (changes.isNotEmpty) ...[
              const SectionHeader('Recent activity'),
              for (final c in changes.take(25))
                ListTile(
                  dense: true,
                  leading: Icon(switch (c.type) {
                    'ADD_CONTENT' => Icons.add_circle_outline,
                    'REMOVE_CONTENT' => Icons.remove_circle_outline,
                    _ => Icons.history,
                  }),
                  title: Text(c.summary),
                  subtitle: Text([if (c.creatorUid != null) who(c.creatorUid), _when(c.time)]
                      .where((s) => s.isNotEmpty)
                      .join(' · ')),
                ),
            ],
            if (!canWrite)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text('Your role in this mission is read only, so you cannot add or remove content.',
                    style: TextStyle(color: Colors.white60, fontSize: 12)),
              ),
          ],
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
