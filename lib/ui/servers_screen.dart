import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/settings.dart';
import '../core/tak/provisioning.dart';
import '../core/tak/tak_connection.dart';
import 'cert_trust.dart';
import 'qr_actions.dart';
import 'server_channels_screen.dart';

void _toast(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

class ServersScreen extends StatelessWidget {
  const ServersScreen({super.key});

  Future<void> _importPackage(BuildContext context) async {
    final app = context.read<AppState>();
    final picked = await FilePicker.pickFiles(dialogTitle: 'Choose a TAK data package (.zip)');
    final path = picked.firstOrNull?.path;
    if (path == null) return;
    try {
      final servers = await importDataPackage(path);
      for (final s in servers) {
        app.saveServer(s);
      }
      if (context.mounted) {
        _toast(context, servers.length == 1 ? 'Added ${servers.first.name}' : 'Added ${servers.length} servers');
      }
    } on ProvisioningException catch (e) {
      if (context.mounted) _toast(context, e.message);
    } catch (e) {
      if (context.mounted) _toast(context, 'Could not import that file: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final servers = app.settings.servers;

    return Scaffold(
      appBar: AppBar(title: const Text('TAK servers')),
      body: ListView(
        children: [
          if (servers.isEmpty)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                'No servers yet. Import the data package your TAK Server admin gave you, '
                'scan a sign-in QR code, sign in with a username and password, or enter the details by hand.',
                style: TextStyle(color: Colors.white60),
              ),
            ),
          for (final s in servers)
            Builder(builder: (context) {
              final conn = app.connections[s.id];
              final state = conn?.state.value ?? LinkState.disabled;
              final error = conn?.lastError.value;
              final (Color color, String status) = switch (state) {
                LinkState.connected => (
                    const Color(0xFF66BB6A),
                    'Connected${conn!.usingProtobuf ? ' · TAK protocol v1' : ''}'
                  ),
                LinkState.connecting => (const Color(0xFFFFCA28), 'Connecting…'),
                LinkState.waiting => (const Color(0xFFEF5350), error ?? 'Reconnecting…'),
                LinkState.disabled => (Colors.white38, 'Disabled'),
              };
              final refused = state == LinkState.connected ? null : conn?.refusedCert.value;
              return Column(mainAxisSize: MainAxisSize.min, children: [
                ListTile(
                leading: Icon(Icons.circle, color: color, size: 14),
                title: Text(s.name),
                subtitle: Text(
                    '${s.host}:${s.port} · ${s.tls ? 'TLS' : 'TCP'}\n$status${_channelSummary(app, s.id)}',
                    maxLines: 5),
                isThreeLine: true,
                trailing: Switch(
                  value: s.enabled,
                  onChanged: (v) {
                    s.enabled = v;
                    app.saveServer(s);
                  },
                ),
                onTap: () => Navigator.push(
                    context, MaterialPageRoute<void>(builder: (_) => ServerEditScreen(server: s, isNew: false))),
                ),
                if (refused != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(46, 0, 16, 8),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FilledButton.tonalIcon(
                        icon: const Icon(Icons.gpp_maybe_outlined),
                        label: const Text('Review the certificate'),
                        onPressed: () async {
                          final ok = await askToTrustCertificate(context,
                              host: s.host, cert: refused, action: 'Trust and connect');
                          if (ok) app.trustServerCert(s.id, refused.fingerprint);
                        },
                      ),
                    ),
                  ),
              ]);
            }),
          const Divider(height: 32),
          ListTile(
            leading: const Icon(Icons.folder_zip_outlined),
            title: const Text('Import data package'),
            subtitle: const Text('The .zip from your TAK Server admin (connection + certificates)'),
            onTap: () => _importPackage(context),
          ),
          ListTile(
            leading: const Icon(Icons.qr_code_scanner),
            title: const Text('Scan a sign-in QR code'),
            subtitle: const Text('The same code ATAK scans to enroll'),
            onTap: () => scanQrCode(context),
          ),
          ListTile(
            leading: const Icon(Icons.verified_user_outlined),
            title: const Text('Sign in with username and password'),
            subtitle: const Text('The server issues this device a certificate (enrollment)'),
            onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const EnrollScreen())),
          ),
          ListTile(
            leading: const Icon(Icons.edit_outlined),
            title: const Text('Add manually'),
            onTap: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                    builder: (_) => ServerEditScreen(server: ServerConfig(name: '', host: ''), isNew: true))),
          ),
        ],
      ),
    );
  }
}

String _channelSummary(AppState app, String serverId) {
  final groups = app.serverGroups[serverId];
  if (groups == null || groups.isEmpty) return '';
  final on = groups.where((g) => g.active).length;
  return on == 0 ? '\nNo channels switched on' : '\n$on of ${groups.length} channels on';
}

class ServerEditScreen extends StatefulWidget {
  const ServerEditScreen({super.key, required this.server, required this.isNew});
  final ServerConfig server;
  final bool isNew;

  @override
  State<ServerEditScreen> createState() => _ServerEditScreenState();
}

class _ServerEditScreenState extends State<ServerEditScreen> {
  late final ServerConfig s = widget.server;
  late final _name = TextEditingController(text: s.name);
  late final _host = TextEditingController(text: s.host);
  late final _port = TextEditingController(text: '${s.port}');
  late final _apiPort = TextEditingController(text: '${s.apiPort}');
  late final _clientPw = TextEditingController(text: s.clientP12Password);
  late final _caPw = TextEditingController(text: s.caP12Password);
  late final _user = TextEditingController(text: s.username);
  late final _pass = TextEditingController(text: s.password);
  String? _error;

  Future<void> _pick(void Function(String path) assign) async {
    final picked = await FilePicker.pickFiles(dialogTitle: 'Choose a .p12 certificate file');
    final path = picked.firstOrNull?.path;
    if (path == null) return;
    final stored = await importCertFile(path);
    setState(() => assign(stored));
  }

  void _save() {
    final host = _host.text.trim();
    final port = int.tryParse(_port.text.trim());
    if (host.isEmpty) return setState(() => _error = 'Enter the server address');
    if (port == null || port < 1 || port > 65535) return setState(() => _error = 'Enter a port from 1 to 65535');
    final apiPort = int.tryParse(_apiPort.text.trim());
    if (apiPort == null || apiPort < 1 || apiPort > 65535) {
      return setState(() => _error = 'Enter a channels port from 1 to 65535');
    }
    s
      ..name = _name.text.trim().isEmpty ? host : _name.text.trim()
      ..host = host
      ..port = port
      ..apiPort = apiPort
      ..clientP12Password = _clientPw.text
      ..caP12Password = _caPw.text
      ..username = _user.text.trim()
      ..password = _pass.text;
    context.read<AppState>().saveServer(s);
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    Widget certTile(String title, String? path, String empty, void Function(String?) assign) => ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.key_outlined),
          title: Text(title),
          subtitle: Text(path == null ? empty : p.basename(path).replaceFirst(RegExp(r'^\d+-'), '')),
          trailing: path == null
              ? const Icon(Icons.upload_file)
              : IconButton(
                  icon: const Icon(Icons.clear), tooltip: 'Remove', onPressed: () => setState(() => assign(null))),
          onTap: () => _pick(assign),
        );

    final enrolled = s.clientCertPemPath != null;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.isNew ? 'Add server' : 'Edit server'),
        actions: [
          if (!widget.isNew)
            IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: 'Delete server',
              onPressed: () {
                context.read<AppState>().deleteServer(s.id);
                Navigator.pop(context);
              },
            ),
        ],
      ),
      body: ListView(
        // Keeps the last control clear of the system navigation bar.
        padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.paddingOf(context).bottom),
        children: [
          TextField(controller: _name, decoration: const InputDecoration(labelText: 'Name (optional)')),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _host,
                  autocorrect: false,
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(labelText: 'Address', hintText: 'tak.example.org'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _port,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(labelText: 'Port'),
                ),
              ),
            ],
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Encrypted (TLS)'),
            subtitle: Text(s.tls ? 'Usual port 8089' : 'Unencrypted TCP, usual port 8087'),
            value: s.tls,
            onChanged: (v) => setState(() {
              s.tls = v;
              if (_port.text == '8089' && !v) _port.text = '8087';
              if (_port.text == '8087' && v) _port.text = '8089';
            }),
          ),
          if (s.tls) ...[
            if (!widget.isNew)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.layers_outlined),
                title: const Text('Channels'),
                subtitle: const Text('Choose which of your server groups are switched on'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(
                    context, MaterialPageRoute<void>(builder: (_) => ServerChannelsScreen(serverId: s.id))),
              ),
            TextField(
              controller: _apiPort,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(
                  labelText: 'Channels (API) port', helperText: 'Usually 8443', isDense: true),
            ),
            const Divider(),
            if (enrolled)
              const ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.verified_user_outlined, color: Color(0xFF66BB6A)),
                title: Text('Client certificate issued by the server'),
                subtitle: Text('From username/password sign-in'),
              )
            else ...[
              certTile('Client certificate (.p12)', s.clientP12Path, 'Identifies this device to the server',
                  (v) => s.clientP12Path = v),
              if (s.clientP12Path != null)
                TextField(
                    controller: _clientPw,
                    obscureText: true,
                    decoration: const InputDecoration(labelText: 'Client certificate password', isDense: true)),
            ],
            certTile('Truststore (.p12)', s.caP12Path,
                s.caPemPath != null ? 'Using the CA received at sign-in' : 'The CA that signed the server certificate',
                (v) => s.caP12Path = v),
            if (s.caP12Path != null)
              TextField(
                  controller: _caPw,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'Truststore password', isDense: true)),
            if (s.trustedCerts.isNotEmpty)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.gpp_maybe_outlined),
                title: Text(s.trustedCerts.length == 1
                    ? 'A certificate you chose to trust'
                    : '${s.trustedCerts.length} certificates you chose to trust'),
                subtitle: const Text('Accepted although this device could not verify it'),
                trailing: TextButton(
                  onPressed: () => setState(() => s.trustedCerts = []),
                  child: const Text('Forget'),
                ),
              ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Accept any server certificate'),
              subtitle: const Text('Not recommended: the server is not verified, so traffic could be intercepted'),
              value: s.allowUntrusted,
              onChanged: (v) => setState(() => s.allowUntrusted = v),
            ),
          ],
          const Divider(),
          const Text('Stream sign-in (only if your server asks for it)', style: TextStyle(color: Colors.white60)),
          TextField(
              controller: _user, autocorrect: false, decoration: const InputDecoration(labelText: 'Username', isDense: true)),
          TextField(
              controller: _pass, obscureText: true, decoration: const InputDecoration(labelText: 'Password', isDense: true)),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_error!, style: const TextStyle(color: Color(0xFFEF5350))),
            ),
          const SizedBox(height: 20),
          FilledButton(onPressed: _save, child: Text(widget.isNew ? 'Add server' : 'Save')),
        ],
      ),
    );
  }
}

class EnrollScreen extends StatefulWidget {
  const EnrollScreen({super.key, this.link});

  /// From a scanned code: fills the form in and starts the sign-in.
  final EnrollLink? link;

  @override
  State<EnrollScreen> createState() => _EnrollScreenState();
}

class _EnrollScreenState extends State<EnrollScreen> {
  late final _host = TextEditingController(text: widget.link?.host);
  late final _user = TextEditingController(text: widget.link?.username);
  late final _pass = TextEditingController(text: widget.link?.token);
  // A port in a scanned code is the streaming port, as in a TAK connect string.
  final _enrollPort = TextEditingController(text: '$defaultEnrollPort');
  late final _streamPort = TextEditingController(text: '${widget.link?.port ?? 8089}');

  @override
  void initState() {
    super.initState();
    if (widget.link != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _go();
      });
    }
  }

  final _caPw = TextEditingController(text: 'atakatak');
  String? _caPath;
  bool _untrusted = false;
  bool _busy = false;
  String? _error;

  Future<void> _go({List<String> accepted = const []}) async {
    // An address pasted with its scheme or streaming port is tidied first.
    var host = _host.text.trim().replaceFirst(RegExp(r'^[a-zA-Z]+://'), '').split('/').first;
    final colon = host.lastIndexOf(':');
    if (colon > 0 && host.indexOf(':') == colon) {
      final port = int.tryParse(host.substring(colon + 1));
      if (port != null) {
        host = host.substring(0, colon);
        if (port == defaultEnrollPort) {
          _enrollPort.text = '$port';
        } else {
          _streamPort.text = '$port';
        }
      }
    }
    if (host != _host.text) _host.text = host;
    if (host.isEmpty || _user.text.trim().isEmpty || _pass.text.isEmpty) {
      return setState(() => _error = 'Enter the server address, username and password');
    }
    final app = context.read<AppState>();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final server = await enrollWithServer(
        host: host,
        username: _user.text.trim(),
        password: _pass.text,
        clientUid: app.settings.uid,
        enrollPort: int.tryParse(_enrollPort.text) ?? 8446,
        streamPort: int.tryParse(_streamPort.text) ?? 8089,
        caP12Path: _caPath,
        caP12Password: _caPw.text,
        allowUntrusted: _untrusted,
        acceptFingerprints: accepted,
      );
      // An unverified sign-in leaves nothing to verify the stream with unless
      // the server sent its CA; only then carry the choice over.
      if (_untrusted && server.caPemPath == null && server.caP12Path == null) server.allowUntrusted = true;
      // The certificate accepted for the sign-in stays trusted for this
      // server, and only that one: the connection is otherwise checked
      // against the certificate authority the server handed out.
      if (accepted.isNotEmpty) server.trustedCerts = [...accepted];
      app.saveServer(server);
      if (mounted) {
        _toast(context, 'Signed in. Connecting to ${server.name}…');
        Navigator.pop(context);
      }
    } on UntrustedServerException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      // A server can show one certificate on the port first tried and
      // another on its sign-in port, so this may be asked twice; the same
      // certificate coming back refused is not asked about again.
      final again = accepted.contains(e.cert.fingerprint) || accepted.length >= 2;
      if (!again &&
          await askToTrustCertificate(context,
              host: host, cert: e.cert, action: 'Trust and sign in', sendsPassword: true)) {
        if (mounted) await _go(accepted: [...accepted, e.cert.fingerprint]);
      } else if (mounted) {
        setState(() => _error = again
            ? 'Not signed in: the server kept presenting certificates that could not be verified.'
            : 'Not signed in: the server could not be verified. If you have its truststore, add it under Advanced.');
      }
    } on ProvisioningException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = 'Sign-in failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Sign in to a TAK server')),
      body: ListView(
        // Keeps the last control clear of the system navigation bar.
        padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.paddingOf(context).bottom),
        children: [
          TextField(
            controller: _host,
            autocorrect: false,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(labelText: 'Server address', hintText: 'tak.example.org'),
          ),
          TextField(controller: _user, autocorrect: false, decoration: const InputDecoration(labelText: 'Username')),
          TextField(controller: _pass, obscureText: true, decoration: const InputDecoration(labelText: 'Password')),
          const SizedBox(height: 8),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('Advanced'),
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _enrollPort,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Sign-in port', isDense: true),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _streamPort,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Streaming port', isDense: true),
                    ),
                  ),
                ],
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.key_outlined),
                title: const Text('Truststore (.p12)'),
                subtitle: Text(_caPath == null
                    ? 'Needed if the server uses a private certificate authority'
                    : p.basename(_caPath!).replaceFirst(RegExp(r'^\d+-'), '')),
                trailing: const Icon(Icons.upload_file),
                onTap: () async {
                  final picked = await FilePicker.pickFiles(dialogTitle: 'Choose the truststore .p12');
                  final path = picked.firstOrNull?.path;
                  if (path == null) return;
                  final stored = await importCertFile(path);
                  setState(() => _caPath = stored);
                },
              ),
              if (_caPath != null)
                TextField(
                    controller: _caPw,
                    obscureText: true,
                    decoration: const InputDecoration(labelText: 'Truststore password', isDense: true)),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Accept any server certificate'),
                subtitle: const Text(
                    'Not recommended: your password is sent without checking who the server is. '
                    'Use only on a network you trust.'),
                value: _untrusted,
                onChanged: (v) => setState(() => _untrusted = v),
              ),
            ],
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_error!, style: const TextStyle(color: Color(0xFFEF5350))),
            ),
          const SizedBox(height: 20),
          FilledButton(
            onPressed: _busy ? null : () => _go(),
            child: _busy
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('Sign in'),
          ),
          const SizedBox(height: 12),
          const Text(
            'A key is created on this device and the server signs a certificate for it. '
            'The key never leaves the device.',
            style: TextStyle(color: Colors.white60, fontSize: 12),
          ),
        ],
      ),
    );
  }
}
