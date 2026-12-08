import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/tak/server_groups.dart';

/// The channels (server groups) this device's account has on one TAK
/// server, with a switch for each.
class ServerChannelsScreen extends StatefulWidget {
  const ServerChannelsScreen({super.key, required this.serverId});

  final String serverId;

  @override
  State<ServerChannelsScreen> createState() => _ServerChannelsScreenState();
}

class _ServerChannelsScreenState extends State<ServerChannelsScreen> {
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

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final id = widget.serverId;
    final conn = app.connections[id];
    final groups = app.serverGroups[id];
    final error = app.serverGroupErrors[id];
    final loading = app.isFetchingServerGroups(id);
    final noneOn = groups != null && groups.isNotEmpty && groups.every((g) => !g.active);

    return Scaffold(
      appBar: AppBar(
        title: Text(conn == null ? 'Channels' : 'Channels · ${conn.config.name}'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh',
            onPressed: loading || conn == null ? null : () => app.refreshServerGroups(id),
          ),
        ],
      ),
      body: ListView(
        children: [
          if (loading) const LinearProgressIndicator(),
          if (conn == null)
            const ListTile(
              leading: Icon(Icons.link_off),
              title: Text('Server is switched off'),
              subtitle: Text('Turn the server on to see its channels.'),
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
          for (final g in groups ?? const <ServerGroup>[])
            SwitchListTile(
              secondary: const Icon(Icons.layers_outlined),
              title: Text(g.name),
              subtitle: g.description == null || g.description!.isEmpty ? null : Text(g.description!),
              value: g.active,
              onChanged: _changing != null || loading ? null : (v) => _toggle(g, v),
            ),
          if (groups != null && groups.isNotEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'You see, and are seen by, people who share a switched-on channel with you. '
                'Changing channels clears what this server has put on your map; the server then sends '
                'everything current for the new selection.',
                style: TextStyle(color: Colors.white60, fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }
}
