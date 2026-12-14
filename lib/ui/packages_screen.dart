import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/cot/cot_event.dart';
import '../core/cot/shapes.dart';
import '../core/package_record.dart';
import '../core/tak/data_package.dart';
import '../core/tak/package_client.dart';
import '../core/tak/tak_http.dart';
import '../core/tak/tak_connection.dart';
import 'layers_sheet.dart' show formatBytes;
import 'more_screen.dart' show showImportResult;
import 'settings_screen.dart' show SectionHeader;

void _toast(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

String _when(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return 'just now';
  if (d.inHours < 1) return '${d.inMinutes} min ago';
  if (d.inDays < 1) return '${d.inHours} h ago';
  return '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
}

/// Data packages on this device: import one from a file, make one from map
/// items, send one to contacts through a TAK server, or save it as a file.
class PackagesScreen extends StatefulWidget {
  const PackagesScreen({super.key});

  @override
  State<PackagesScreen> createState() => _PackagesScreenState();
}

class _PackagesScreenState extends State<PackagesScreen> {
  bool _busy = false;

  Future<void> _importFile() async {
    final app = context.read<AppState>();
    final picked = await FilePicker.pickFiles(dialogTitle: 'Choose a data package (.zip), KML or KMZ file');
    final path = picked.firstOrNull?.path;
    if (path == null) return;
    setState(() => _busy = true);
    try {
      final result = await app.importPath(path);
      if (mounted) await _showResult(result);
    } on FormatException catch (e) {
      if (mounted) _toast(context, e.message);
    } catch (e) {
      if (mounted) _toast(context, 'Could not read that file');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Lists what a server holds and brings in the one that is picked.
  Future<void> _fromServer() async {
    final app = context.read<AppState>();
    final servers = app.connections.values.where((c) => c.config.tls).toList();
    if (servers.isEmpty) return _toast(context, 'Add a TAK server (TLS) first');
    final result = await showModalBottomSheet<PackageImport>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _ServerPackagesSheet(servers: servers),
    );
    if (result != null && mounted) await _showResult(result);
  }

  Future<void> _showResult(PackageImport result) => showImportResult(context, result);

  Future<void> _create() async {
    final app = context.read<AppState>();
    final items = app.markers.values.toList()
      ..sort((a, b) => a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));
    if (items.isEmpty) return _toast(context, 'There is nothing on the map to put in a package yet');
    final name = TextEditingController(text: 'Package ${app.packages.length + 1}');
    final chosen = <String>{};
    final made = await showDialog<bool>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, setD) => AlertDialog(
          title: const Text('New data package'),
          contentPadding: const EdgeInsets.fromLTRB(0, 12, 0, 0),
          content: SizedBox(
            width: double.maxFinite,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: TextField(
                      controller: name, decoration: const InputDecoration(labelText: 'Name', isDense: true)),
                ),
                Row(
                  children: [
                    const SizedBox(width: 24),
                    Expanded(child: Text('${chosen.length} of ${items.length} chosen')),
                    TextButton(
                      onPressed: () => setD(() => chosen.length == items.length
                          ? chosen.clear()
                          : chosen.addAll(items.map((e) => e.uid))),
                      child: Text(chosen.length == items.length ? 'None' : 'All'),
                    ),
                    const SizedBox(width: 12),
                  ],
                ),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final e in items)
                        CheckboxListTile(
                          dense: true,
                          value: chosen.contains(e.uid),
                          title: Text(e.displayName),
                          subtitle: Text(_kindOf(e)),
                          onChanged: (on) => setD(() => on == true ? chosen.add(e.uid) : chosen.remove(e.uid)),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: chosen.isEmpty || name.text.trim().isEmpty ? null : () => Navigator.pop(d, true),
              child: const Text('Create'),
            ),
          ],
        ),
      ),
    );
    if (made != true) return;
    final record = await app.createPackage(name.text.trim(), chosen);
    if (mounted) _open(record);
  }

  static String _kindOf(CotEvent e) {
    final shape = MapShape.fromEvent(e);
    if (shape != null) {
      return switch (shape.kind) {
        ShapeKind.route => 'Route',
        ShapeKind.line => 'Line',
        ShapeKind.circle => 'Circle',
        _ => 'Area',
      };
    }
    if (e.type == 'b-m-p-s-m') return 'Spot';
    if (e.type.startsWith('b-m-p-w')) return 'Waypoint';
    return switch (e.affiliation) {
      'f' => 'Friendly marker',
      'h' => 'Hostile marker',
      'n' => 'Neutral marker',
      _ => 'Marker',
    };
  }

  void _open(PackageRecord r) => showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (_) => _PackageSheet(record: r, onResult: _showResult),
      );

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(title: const Text('Data packages')),
      body: ListView(
        children: [
          if (_busy) const LinearProgressIndicator(),
          if (app.packages.isEmpty)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                'No packages yet. A data package is a zip of markers, routes, maps and files that TAK apps '
                'pass around. Ones a contact sends you through a TAK server appear here on their own.',
                style: TextStyle(color: Colors.white60),
              ),
            ),
          for (final r in app.packages)
            ListTile(
              leading: Icon(switch (r.origin) {
                PackageRecord.received => Icons.call_received,
                PackageRecord.created => Icons.inventory_2_outlined,
                PackageRecord.server => Icons.cloud_download_outlined,
                _ => Icons.folder_zip_outlined,
              }),
              title: Text(r.name),
              subtitle: Text([
                r.summary,
                if (r.from.isNotEmpty) 'from ${r.from}',
                _when(r.time),
              ].join(' · ')),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _open(r),
            ),
          const SectionHeader('Add'),
          ListTile(
            leading: const Icon(Icons.cloud_download_outlined),
            title: const Text('Get from a TAK server'),
            subtitle: const Text('Browse the packages posted on a server and bring one in'),
            enabled: !_busy,
            onTap: _fromServer,
          ),
          ListTile(
            leading: const Icon(Icons.file_open_outlined),
            title: const Text('Import a file'),
            subtitle: const Text('A .zip data package from ATAK, WinTAK, iTAK or a TAK server, or a KML or KMZ file'),
            enabled: !_busy,
            onTap: _importFile,
          ),
          ListTile(
            leading: const Icon(Icons.inventory_2_outlined),
            title: const Text('New package from map items'),
            subtitle: const Text('Bundle markers, routes and shapes to send or save'),
            onTap: _create,
          ),
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text(
              'Packages travel through TAK servers or as files. They are too large for Meshtastic and '
              'Beartooth radios.',
              style: TextStyle(color: Colors.white60, fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }
}

class _PackageSheet extends StatefulWidget {
  const _PackageSheet({required this.record, required this.onResult});
  final PackageRecord record;
  final Future<void> Function(PackageImport) onResult;

  @override
  State<_PackageSheet> createState() => _PackageSheetState();
}

class _PackageSheetState extends State<_PackageSheet> {
  DataPackage? _package;
  Uint8List? _zip;
  String? _problem;
  bool _working = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final app = context.read<AppState>();
    try {
      final zip = await (await app.packageFile(widget.record)).readAsBytes();
      final package = DataPackage.read(zip, fallbackName: widget.record.name);
      if (mounted) {
        setState(() {
          _zip = zip;
          _package = package;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _problem = 'The package file is missing or damaged.');
    }
  }

  static (IconData, String) _describe(PackageItem i) => switch (i.kind) {
        PackageItemKind.mapItem => (Icons.place_outlined, i.event?.displayName ?? i.fileName),
        PackageItemKind.mapSource => (Icons.public, i.fileName),
        PackageItemKind.mapFile => (Icons.sd_storage_outlined, i.fileName),
        PackageItemKind.serverSettings => (Icons.dns_outlined, i.fileName),
        PackageItemKind.certificate => (Icons.key_outlined, i.fileName),
        PackageItemKind.package => (Icons.folder_zip_outlined, i.fileName),
        PackageItemKind.kml => (Icons.travel_explore, i.fileName),
        PackageItemKind.file => (Icons.insert_drive_file_outlined, i.fileName),
      };

  static String _kindName(PackageItemKind k) => switch (k) {
        PackageItemKind.mapItem => 'Map item',
        PackageItemKind.mapSource => 'Online map source',
        PackageItemKind.mapFile => 'Offline map',
        PackageItemKind.serverSettings => 'Server settings',
        PackageItemKind.certificate => 'Certificate',
        PackageItemKind.package => 'Package inside this one',
        PackageItemKind.kml => 'KML: points, lines, areas and image overlays',
        PackageItemKind.file => 'File (kept, not used by this app)',
      };

  Future<void> _save() async {
    final zip = _zip;
    if (zip == null) return;
    try {
      final where = await FilePicker.saveFile(
          fileName: widget.record.fileName, bytes: zip, mimeType: 'application/zip', dialogTitle: 'Save data package');
      if (mounted && where != null) _toast(context, 'Saved ${widget.record.fileName}');
    } catch (e) {
      if (mounted) _toast(context, 'Could not save the file');
    }
  }

  Future<void> _importAgain() async {
    final zip = _zip;
    if (zip == null) return;
    final app = context.read<AppState>();
    setState(() => _working = true);
    try {
      final result = await app.importPackage(zip, fallbackName: widget.record.name, keep: false);
      if (mounted) {
        Navigator.pop(context);
        await widget.onResult(result);
      }
    } catch (_) {
      if (mounted) _toast(context, 'Could not bring that package in');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  /// Puts the package on a server for everyone there to find.
  Future<void> _post() async {
    final app = context.read<AppState>();
    final servers = app.connections.values.where((c) => c.config.tls).toList();
    if (servers.isEmpty) return _toast(context, 'Add a TAK server (TLS) first');
    final server = servers.length == 1
        ? servers.first
        : await showDialog<TakConnection>(
            context: context,
            builder: (d) => SimpleDialog(
              title: const Text('Post on which server?'),
              children: [
                for (final s in servers)
                  SimpleDialogOption(onPressed: () => Navigator.pop(d, s), child: Text(s.config.name)),
              ],
            ),
          );
    if (server == null || !mounted) return;
    setState(() => _working = true);
    final problem = await app.postPackage(widget.record, server.config.id);
    if (!mounted) return;
    setState(() => _working = false);
    if (problem == null) return _toast(context, 'Posted on ${server.config.name} for everyone there');
    // A failure stays up until read; a passing message is easy to miss.
    await showDialog<void>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Not posted'),
        content: Text('$problem.\n\nSettings, then Diagnostic log shows what ${server.config.name} answered.'),
        actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('OK'))],
      ),
    );
  }

  /// Sends to people through whichever way reaches each: the server they
  /// are heard on, or straight to their device on the local network.
  Future<void> _send() async {
    final app = context.read<AppState>();
    final viaServer = {
      for (final c in app.contacts.values) c.uid: ?app.packageServerFor(c),
    };
    final direct = {for (final c in app.directContacts) c.uid};
    final people = app.contacts.values.where((c) => viaServer.containsKey(c.uid) || direct.contains(c.uid)).toList()
      ..sort((a, b) => a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));
    if (people.isEmpty) {
      return _toast(
          context,
          app.contacts.isEmpty
              ? 'Nobody is in reach. Connect to a TAK server, or turn on Network mesh to send over local WiFi.'
              : 'Nobody in reach can be sent a package. It goes through a TAK server (TLS) or over local WiFi, '
                  'not over a radio.');
    }
    final chosen = <String>{};
    final go = await showDialog<bool>(
      context: context,
      builder: (d) => StatefulBuilder(builder: (d, setD) {
        return AlertDialog(
          title: Text('Send "${widget.record.name}"'),
          contentPadding: const EdgeInsets.fromLTRB(0, 12, 0, 0),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final c in people)
                  CheckboxListTile(
                    dense: true,
                    value: chosen.contains(c.uid),
                    title: Text(c.displayName),
                    subtitle: Text(viaServer.containsKey(c.uid)
                        ? 'Through ${viaServer[c.uid]!.config.name}'
                        : 'Straight to their device over local WiFi'),
                    onChanged: (on) => setD(() => on == true ? chosen.add(c.uid) : chosen.remove(c.uid)),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
            FilledButton(onPressed: chosen.isEmpty ? null : () => Navigator.pop(d, true), child: const Text('Send')),
          ],
        );
      }),
    );
    if (go != true || !mounted) return;
    setState(() => _working = true);
    var sent = 0;
    final problems = <String>[];
    final byServer = <String, List<String>>{};
    for (final uid in chosen.where(viaServer.containsKey)) {
      (byServer[viaServer[uid]!.config.id] ??= []).add(uid);
    }
    for (final entry in byServer.entries) {
      final problem = await app.sendPackage(widget.record, entry.key, entry.value);
      problem == null ? sent += entry.value.length : problems.add(problem);
    }
    final nearby = chosen.where((uid) => !viaServer.containsKey(uid)).toList();
    if (nearby.isNotEmpty) {
      final r = await app.sendPackageDirect(widget.record, nearby);
      sent += r.sent;
      if (r.problem != null) {
        problems.add(r.problem!);
      } else if (r.missed.isNotEmpty) {
        problems.add('could not reach ${r.missed.join(', ')}');
      }
    }
    if (!mounted) return;
    setState(() => _working = false);
    final ok = sent == 0 ? '' : 'Sent to $sent ${sent == 1 ? 'person' : 'people'}. ';
    _toast(
        context,
        problems.isEmpty
            ? '${ok}You are told when each has it.'
            : '$ok${sent == 0 ? 'Not sent' : 'Problem'}: ${problems.join('; ')}. '
                'Settings, Diagnostic log has the details.');
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final r = widget.record;
    final package = _package;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.65,
      maxChildSize: 0.92,
      builder: (context, scroll) => ListView(
        controller: scroll,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        children: [
          Text(r.name, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 2),
          Text(
            [
              switch (r.origin) {
                PackageRecord.received => 'Received${r.from.isEmpty ? '' : ' from ${r.from}'}',
                PackageRecord.server => 'Fetched${r.from.isEmpty ? '' : ' from ${r.from}'}',
                PackageRecord.created => 'Made here',
                _ => 'Imported from a file',
              },
              _when(r.time),
              formatBytes(r.size),
            ].join(' · '),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (package != null && package.remarks.isNotEmpty)
            Padding(padding: const EdgeInsets.only(top: 8), child: Text(package.remarks)),
          const SizedBox(height: 12),
          if (_working) const LinearProgressIndicator(),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                  icon: const Icon(Icons.send_outlined),
                  label: const Text('Send'),
                  onPressed: _zip == null || _working ? null : _send),
              OutlinedButton.icon(
                  icon: const Icon(Icons.cloud_upload_outlined),
                  label: const Text('Post on server'),
                  onPressed: _zip == null || _working ? null : _post),
              OutlinedButton.icon(
                  icon: const Icon(Icons.save_alt),
                  label: const Text('Save as file'),
                  onPressed: _zip == null || _working ? null : _save),
              OutlinedButton.icon(
                  icon: const Icon(Icons.replay),
                  label: const Text('Bring in again'),
                  onPressed: _zip == null || _working ? null : _importAgain),
              OutlinedButton.icon(
                icon: const Icon(Icons.delete_outline),
                label: const Text('Delete package'),
                onPressed: _working
                    ? null
                    : () async {
                        final nav = Navigator.of(context);
                        await app.deletePackage(r);
                        nav.pop();
                      },
              ),
            ],
          ),
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text('Deleting the package leaves what it brought in on the map and in the map list.',
                style: TextStyle(color: Colors.white60, fontSize: 12)),
          ),
          if (r.sentTo.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text('SENT TO', style: Theme.of(context).textTheme.labelSmall),
            for (final e in r.sentTo.entries)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  e.value == 'received'
                      ? Icons.done_all
                      : (e.value == 'sent' ? Icons.schedule_send_outlined : Icons.error_outline),
                  color: e.value == 'received'
                      ? const Color(0xFF66BB6A)
                      : (e.value == 'sent' ? null : const Color(0xFFEF5350)),
                ),
                title: Text(e.key),
                subtitle: Text(switch (e.value) {
                  'sent' => 'Offered; no answer yet',
                  'received' => 'Received',
                  _ => e.value,
                }),
              ),
          ],
          const SizedBox(height: 16),
          Text('CONTENTS', style: Theme.of(context).textTheme.labelSmall),
          if (_problem != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_problem!, style: const TextStyle(color: Color(0xFFFFCA28))),
            ),
          if (package == null && _problem == null)
            const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())),
          if (package != null && package.items.isEmpty) const Padding(padding: EdgeInsets.only(top: 8), child: Text('Empty')),
          if (package != null)
            for (final i in package.items)
              Builder(builder: (context) {
                final (icon, title) = _describe(i);
                return ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(icon, color: i.ignore ? Colors.white38 : null),
                  title: Text(title),
                  subtitle: Text('${_kindName(i.kind)}${i.ignore ? ' · marked not to import' : ''} · ${formatBytes(i.bytes.length)}'),
                );
              }),
        ],
      ),
    );
  }
}

/// The packages a server holds, to pick one from.
class _ServerPackagesSheet extends StatefulWidget {
  const _ServerPackagesSheet({required this.servers});
  final List<TakConnection> servers;

  @override
  State<_ServerPackagesSheet> createState() => _ServerPackagesSheetState();
}

class _ServerPackagesSheetState extends State<_ServerPackagesSheet> {
  late TakConnection _server = widget.servers.first;
  List<ServerPackage>? _list;
  String? _problem;
  String? _fetching;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final app = context.read<AppState>();
    final server = _server;
    setState(() {
      _list = null;
      _problem = null;
    });
    try {
      final list = await app.serverPackages(server.config.id);
      if (mounted && server == _server) setState(() => _list = list);
    } catch (e) {
      if (mounted && server == _server) setState(() => _problem = TakHttp.describe(e));
    }
  }

  Future<void> _pull(ServerPackage package) async {
    final app = context.read<AppState>();
    setState(() => _fetching = package.hash);
    try {
      final result = await app.pullPackage(_server.config.id, package);
      if (mounted) Navigator.pop(context, result);
    } catch (e) {
      if (mounted) {
        setState(() => _fetching = null);
        _toast(context, 'Not fetched: ${TakHttp.describe(e)}');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final have = {for (final r in app.packages) r.sha256};
    final list = _list;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      maxChildSize: 0.92,
      builder: (context, scroll) => ListView(
        controller: scroll,
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 8, 4),
            child: Row(
              children: [
                Expanded(
                  child: widget.servers.length == 1
                      ? Text('Packages on ${_server.config.name}', style: Theme.of(context).textTheme.titleMedium)
                      : DropdownButton<String>(
                          isExpanded: true,
                          value: _server.config.id,
                          items: [
                            for (final s in widget.servers)
                              DropdownMenuItem(value: s.config.id, child: Text('Packages on ${s.config.name}')),
                          ],
                          onChanged: (id) {
                            _server = widget.servers.firstWhere((s) => s.config.id == id);
                            _load();
                          },
                        ),
                ),
                IconButton(icon: const Icon(Icons.refresh), tooltip: 'Check again', onPressed: _load),
              ],
            ),
          ),
          if (_problem != null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(_problem!, style: const TextStyle(color: Color(0xFFFFCA28))),
            ),
          if (list == null && _problem == null)
            const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator())),
          if (list != null && list.isEmpty)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Text('Nothing is posted on this server.', style: TextStyle(color: Colors.white60)),
            ),
          for (final package in list ?? const <ServerPackage>[])
            ListTile(
              leading: const Icon(Icons.folder_zip_outlined),
              title: Text(package.name),
              subtitle: Text([
                if (package.size > 0) formatBytes(package.size),
                if (package.user.isNotEmpty) 'from ${package.user}',
                if (package.time != null) _when(package.time!.toLocal()),
                if (have.contains(package.hash)) 'already on this device',
              ].join(' · ')),
              trailing: _fetching == package.hash
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.download_outlined),
              enabled: _fetching == null,
              onTap: () => _pull(package),
            ),
        ],
      ),
    );
  }
}
