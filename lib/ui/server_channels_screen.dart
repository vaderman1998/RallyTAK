import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/tak/server_groups.dart';
import 'cert_trust.dart';
import 'servers_screen.dart';
import 'settings_screen.dart' show SectionHeader;

/// The channels (server groups) this device's account has on one TAK
/// server, with a switch for each.
class ServerChannelsScreen extends StatelessWidget {
  const ServerChannelsScreen({super.key, required this.serverId});

  final String serverId;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final conn = app.connections[serverId];
    final loading = app.isFetchingServerGroups(serverId);
    return Scaffold(
      appBar: AppBar(
        title: Text(conn == null ? 'Channels' : 'Channels · ${conn.config.name}'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh',
            onPressed: loading || conn == null ? null : () => app.refreshServerGroups(serverId),
          ),
        ],
      ),
      body: ListView(children: [ServerChannelsList(serverId: serverId), const _ChannelsNote()]),
    );
  }
}

/// Every server's channels on one screen, for switching feeds on and off
/// without going through each server's settings.
class ChannelsScreen extends StatelessWidget {
  const ChannelsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final servers = app.settings.servers.where((s) => s.tls && s.enabled).toList();
    final loading = servers.any((s) => app.isFetchingServerGroups(s.id));
    return Scaffold(
      appBar: AppBar(
        title: const Text('Channels'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh',
            onPressed: loading || servers.isEmpty
                ? null
                : () {
                    for (final s in servers) {
                      app.refreshServerGroups(s.id);
                    }
                  },
          ),
        ],
      ),
      body: ListView(
        children: [
          if (servers.isEmpty)
            ListTile(
              leading: const Icon(Icons.dns_outlined),
              title: const Text('No TAK server is switched on'),
              subtitle: const Text('Channels come from a TAK server reached over TLS. Tap to add or switch one on.'),
              onTap: () =>
                  Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const ServersScreen())),
            ),
          for (final s in servers) ...[
            if (servers.length > 1) SectionHeader(s.name),
            ServerChannelsList(key: ValueKey(s.id), serverId: s.id),
          ],
          if (servers.isNotEmpty) const _ChannelsNote(),
        ],
      ),
    );
  }
}

class _ChannelsNote extends StatelessWidget {
  const _ChannelsNote();

  @override
  Widget build(BuildContext context) => const Padding(
        padding: EdgeInsets.all(16),
        child: Text(
          'You see, and are seen by, people who share a switched-on channel with you. '
          'Changing channels clears what that server has put on your map; the server then sends '
          'everything current for the new selection.',
          style: TextStyle(color: Colors.white60, fontSize: 12),
        ),
      );
}

/// One server's channels as a run of switches.
class ServerChannelsList extends StatefulWidget {
  const ServerChannelsList({super.key, required this.serverId});

  final String serverId;

  @override
  State<ServerChannelsList> createState() => _ServerChannelsListState();
}

class _ServerChannelsListState extends State<ServerChannelsList> {
  String? _changing;

  @override
  void initState() {
    super.initState();
    final app = context.read<AppState>();
    WidgetsBinding.instance.addPostFrameCallback((_) => app.refreshServerGroups(widget.serverId));
  }

  Future<void> _toggle(ServerGroup g, bool on) async {
    final app = context.read<AppState>();
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _changing = g.name);
    final problem = await app.setServerGroupActive(widget.serverId, g, on);
    if (mounted) setState(() => _changing = null);
    if (problem != null) messenger.showSnackBar(SnackBar(content: Text('Not changed: $problem')));
  }

  Future<void> _setAll(List<ServerGroup> groups, bool on) async {
    for (final g in groups.where((g) => g.active != on).toList()) {
      if (!mounted) return;
      await _toggle(g, on);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final id = widget.serverId;
    final conn = app.connections[id];
    final groups = app.serverGroups[id];
    final error = app.serverGroupErrors[id];
    final loading = app.isFetchingServerGroups(id);
    final noneOn = groups != null && groups.isNotEmpty && groups.every((g) => !g.active);
    final refused = conn == null || conn.isConnected ? null : conn.refusedCert.value;
    final busy = _changing != null || loading;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (loading) const LinearProgressIndicator(),
        if (conn == null)
          const ListTile(
            leading: Icon(Icons.link_off),
            title: Text('Server is switched off'),
            subtitle: Text('Turn the server on to see its channels.'),
          )
        else if (refused != null)
          ListTile(
            leading: const Icon(Icons.gpp_maybe_outlined, color: Color(0xFFFFCA28)),
            title: const Text('The server could not be verified'),
            subtitle: const Text('Tap to review its certificate'),
            onTap: () async {
              final ok = await askToTrustCertificate(context,
                  host: conn.config.host, cert: refused, action: 'Trust and connect');
              if (ok) app.trustServerCert(id, refused.fingerprint);
            },
          )
        else if (error != null)
          ListTile(
            leading: const Icon(Icons.error_outline, color: Color(0xFFEF5350)),
            title: const Text('Could not load channels'),
            subtitle: Text('$error\nChannels use the server\'s API port (${conn.config.apiPort}), '
                'which you can change in the server\'s settings.'),
            isThreeLine: true,
          )
        else if (groups != null && groups.isEmpty)
          const ListTile(
            leading: Icon(Icons.layers_clear_outlined),
            title: Text('No channels'),
            subtitle: Text('This server has not put your account in any groups.'),
          ),
        if (noneOn)
          const ListTile(
            leading: Icon(Icons.warning_amber_rounded, color: Color(0xFFFFCA28)),
            title: Text('No channels are switched on'),
            subtitle: Text('You will not see or reach anyone through this server.'),
          ),
        if (groups != null && groups.length > 1)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Expanded(
                  child: Text('${groups.where((g) => g.active).length} of ${groups.length} on',
                      style: const TextStyle(color: Colors.white60)),
                ),
                TextButton(
                  onPressed: busy || groups.every((g) => g.active) ? null : () => _setAll(groups, true),
                  child: const Text('All on'),
                ),
                TextButton(
                  onPressed: busy || noneOn ? null : () => _setAll(groups, false),
                  child: const Text('All off'),
                ),
              ],
            ),
          ),
        for (final g in groups ?? const <ServerGroup>[])
          SwitchListTile(
            secondary: const Icon(Icons.layers_outlined),
            title: Text(g.name),
            subtitle: g.description == null || g.description!.isEmpty ? null : Text(g.description!),
            value: g.active,
            onChanged: busy ? null : (v) => _toggle(g, v),
          ),
      ],
    );
  }
}
