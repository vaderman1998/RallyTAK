import 'dart:convert';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/meshtastic/mesh_proto.dart';
import '../core/tak/tak_connection.dart' show LinkState;
import 'settings_screen.dart' show SectionHeader;

/// Region, modem preset and channels of the connected Meshtastic radio.
class RadioSetupScreen extends StatefulWidget {
  const RadioSetupScreen({super.key});

  @override
  State<RadioSetupScreen> createState() => _RadioSetupScreenState();
}

class _RadioSetupScreenState extends State<RadioSetupScreen> {
  bool _busy = false;

  /// Runs a change, then reports how it went.
  Future<void> _apply(Future<String?> Function() change, String done) async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    final problem = await change();
    if (mounted) setState(() => _busy = false);
    messenger.showSnackBar(SnackBar(content: Text(problem == null ? done : 'Not changed: $problem')));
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

  Future<int?> _pick(String title, Map<int, String> options, int current) => showDialog<int>(
        context: context,
        builder: (d) => SimpleDialog(
          title: Text(title),
          children: [
            for (final e in options.entries)
              ListTile(
                dense: true,
                leading: Icon(e.key == current ? Icons.radio_button_checked : Icons.radio_button_unchecked),
                title: Text(e.value),
                onTap: () => Navigator.pop(d, e.key),
              ),
          ],
        ),
      );

  Future<void> _changeRegion(LoraConfig lora) async {
    final mesh = context.read<AppState>().meshtastic;
    final region = await _pick('Region', loraRegions, lora.region);
    if (region == null || region == lora.region || !mounted) return;
    final ok = await _confirm(
      'Set region to ${loraRegionName(region)}?',
      'Choose the region you are operating in: it sets the frequencies and power the radio may legally use. '
          'The radio restarts to apply it.',
      'Set region',
    );
    if (ok) await _apply(() => mesh.setLora(region: region), 'Region set, radio is restarting');
  }

  Future<void> _changePreset(LoraConfig lora) async {
    final mesh = context.read<AppState>().meshtastic;
    final preset = await _pick('Modem preset', modemPresets, lora.usePreset ? lora.modemPreset : -1);
    if (preset == null || (lora.usePreset && preset == lora.modemPreset) || !mounted) return;
    final ok = await _confirm(
      'Change modem preset?',
      'Radios only hear each other when they use the same preset, so everyone in your group must change too. '
          'The radio restarts to apply it.',
      'Change',
    );
    if (ok) await _apply(() => mesh.setLora(modemPreset: preset), 'Preset changed, radio is restarting');
  }

  Future<void> _editChannel(MeshChannel channel, {required bool isNew}) async {
    final mesh = context.read<AppState>().meshtastic;
    final edited = await showDialog<MeshChannel>(
      context: context,
      builder: (_) => _ChannelDialog(channel: channel, isNew: isNew),
    );
    if (edited == null) return;
    await _apply(() => mesh.setChannel(edited), isNew ? 'Channel added' : 'Channel saved');
  }

  Future<void> _removeChannel(MeshChannel channel) async {
    final app = context.read<AppState>();
    final ok = await _confirm(
      'Remove channel "${app.meshtastic.channelName(channel.index)}"?',
      'The radio stops sending and receiving on it. Its key is erased from the radio.',
      'Remove',
    );
    if (!ok) return;
    await _apply(() => app.meshtastic.setChannel(MeshChannel(index: channel.index)), 'Channel removed');
    if (app.settings.meshtasticChannel == channel.index) app.settings.meshtasticChannel = 0;
  }

  Future<void> _resetChannels() async {
    final app = context.read<AppState>();
    final ok = await _confirm(
      'Reset channels to default?',
      'The radio goes back to the single public channel it shipped with. Every other channel and its key is '
          'erased from the radio, so save a share link first if you will need them again. '
          'Region and modem preset are kept.',
      'Reset',
    );
    if (!ok) return;
    await _apply(app.meshtastic.resetChannels, 'Channels reset to default, radio is restarting');
    // Only when it went through: the slot TAK traffic used is gone.
    if (!(app.meshtastic.channels[app.settings.meshtasticChannel]?.isActive ?? false)) {
      app.settings.meshtasticChannel = 0;
    }
  }

  Future<void> _share() async {
    final mesh = context.read<AppState>().meshtastic;
    final url = SharedChannels.build(mesh.channels.values, mesh.lora);
    final messenger = ScaffoldMessenger.of(context);
    await showDialog<void>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Share channels'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Anyone with this link can join your channels and read their traffic. '
                  'Send it only to your group, over something you trust.'),
              const SizedBox(height: 12),
              SelectableText(url, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Close')),
          FilledButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: url));
              messenger.showSnackBar(const SnackBar(content: Text('Link copied')));
              if (d.mounted) Navigator.pop(d);
            },
            child: const Text('Copy link'),
          ),
        ],
      ),
    );
  }

  Future<void> _import() async {
    final mesh = context.read<AppState>().meshtastic;
    final text = TextEditingController();
    String? error;
    final result = await showDialog<(SharedChannels, bool)>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, setD) {
          void submit(bool replace) {
            final shared = SharedChannels.parse(text.text);
            if (shared == null) return setD(() => error = 'That is not a Meshtastic channel link');
            Navigator.pop(d, (shared, replace));
          }

          return AlertDialog(
            title: const Text('Join channels from a link'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: text,
                    autocorrect: false,
                    minLines: 2,
                    maxLines: 5,
                    decoration: InputDecoration(
                      labelText: 'Channel link',
                      hintText: 'https://meshtastic.org/e/#…',
                      errorText: error,
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    '"Replace" makes the radio match the link exactly, including its modem preset, '
                    'and removes the channels it has now. "Add" keeps them and adds the new ones.',
                    style: TextStyle(color: Colors.white60, fontSize: 12),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
              TextButton(onPressed: () => submit(false), child: const Text('Add')),
              FilledButton(onPressed: () => submit(true), child: const Text('Replace')),
            ],
          );
        },
      ),
    );
    if (result == null) return;
    final (shared, replace) = result;
    final n = shared.settings.length;
    await _apply(() => mesh.applyShared(shared, replace: replace),
        '${replace ? 'Radio now uses' : 'Added'} $n channel${n == 1 ? '' : 's'} from the link, radio is restarting');
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final mesh = app.meshtastic;
    final lora = mesh.lora;
    final connected = mesh.state.value == LinkState.connected;
    final ready = connected && !_busy;
    final active = mesh.channels.values.where((c) => c.isActive).toList()..sort((a, b) => a.index.compareTo(b.index));
    final freeSlot = [
      for (var i = 1; i < MeshChannel.maxChannels; i++)
        if (!(mesh.channels[i]?.isActive ?? false)) i
    ].firstOrNull;

    return Scaffold(
      appBar: AppBar(title: const Text('Region and channels')),
      body: ListView(
        children: [
          if (_busy) const LinearProgressIndicator(),
          if (!connected)
            const ListTile(
              leading: Icon(Icons.sync_problem, color: Color(0xFFFFCA28)),
              title: Text('Radio not connected'),
              subtitle: Text('It restarts after some changes; this page fills in again once it is back.'),
            )
          else if (lora == null)
            const ListTile(
              leading: SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2)),
              title: Text('Reading the radio\'s settings…'),
            ),
          if (lora != null) ...[
            const SectionHeader('Radio'),
            ListTile(
              leading: Icon(Icons.public, color: lora.region == 0 ? const Color(0xFFFFCA28) : null),
              title: const Text('Region'),
              subtitle: Text(lora.region == 0
                  ? 'Not set: the radio cannot transmit until you choose one'
                  : loraRegionName(lora.region)),
              enabled: ready,
              onTap: () => _changeRegion(lora),
            ),
            ListTile(
              leading: const Icon(Icons.speed),
              title: const Text('Modem preset'),
              subtitle: Text(lora.usePreset
                  ? '${modemPresetName(lora.modemPreset)} · must match everyone in your group'
                  : 'Custom radio settings · choosing a preset replaces them'),
              enabled: ready,
              onTap: () => _changePreset(lora),
            ),
          ],
          if (active.isNotEmpty || (connected && lora != null)) ...[
            const SectionHeader('Channels'),
            for (final c in active)
              ListTile(
                leading: Icon(c.psk.length >= 16 ? Icons.lock_outline : Icons.lock_open_outlined),
                title: Text('${c.index} · ${mesh.channelName(c.index)}${c.isPrimary ? ' (primary)' : ''}'),
                subtitle: Text(c.keyLabel + (app.settings.meshtasticChannel == c.index ? ' · used for TAK' : '')),
                enabled: ready,
                trailing: PopupMenuButton<String>(
                  enabled: ready,
                  onSelected: (action) {
                    if (action == 'tak') app.settings.meshtasticChannel = c.index;
                    if (action == 'edit') _editChannel(c, isNew: false);
                    if (action == 'remove') _removeChannel(c);
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'edit', child: Text('Edit name and key')),
                    if (app.settings.meshtasticChannel != c.index)
                      const PopupMenuItem(value: 'tak', child: Text('Use for TAK traffic')),
                    if (!c.isPrimary) const PopupMenuItem(value: 'remove', child: Text('Remove')),
                  ],
                ),
                onTap: () => _editChannel(c, isNew: false),
              ),
            ListTile(
              leading: const Icon(Icons.add),
              title: const Text('Add channel'),
              subtitle: Text(freeSlot == null ? 'All 8 slots are in use' : 'A separate channel with its own key'),
              enabled: ready && freeSlot != null && mesh.channels.isNotEmpty,
              onTap: () => _editChannel(
                MeshChannel(index: freeSlot!, role: ChannelRole.secondary, psk: _randomKey()),
                isNew: true,
              ),
            ),
            ListTile(
              leading: const Icon(Icons.link),
              title: const Text('Join channels from a link'),
              subtitle: const Text('Paste a Meshtastic channel link shared by your group'),
              enabled: ready && mesh.channels.isNotEmpty,
              onTap: _import,
            ),
            ListTile(
              leading: const Icon(Icons.ios_share),
              title: const Text('Share channels'),
              subtitle: const Text('Get a link that sets up another radio the same way'),
              enabled: ready && active.isNotEmpty,
              onTap: _share,
            ),
            ListTile(
              leading: const Icon(Icons.settings_backup_restore),
              title: const Text('Reset channels to default'),
              subtitle: const Text('Back to the one public channel a radio ships with'),
              enabled: ready && mesh.channels.isNotEmpty,
              onTap: _resetChannels,
            ),
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'Radios talk when they share a region, a modem preset, and a channel with the same name and key. '
                'The default key is public: anyone can read traffic on it. For private traffic give a channel '
                'its own key and share it with your group using the link.',
                style: TextStyle(color: Colors.white60, fontSize: 12),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

Uint8List _randomKey() {
  final r = Random.secure();
  return Uint8List.fromList([for (var i = 0; i < 32; i++) r.nextInt(256)]);
}

class _ChannelDialog extends StatefulWidget {
  const _ChannelDialog({required this.channel, required this.isNew});

  final MeshChannel channel;
  final bool isNew;

  @override
  State<_ChannelDialog> createState() => _ChannelDialogState();
}

class _ChannelDialogState extends State<_ChannelDialog> {
  late final TextEditingController _name = TextEditingController(text: widget.channel.name);
  late final TextEditingController _key = TextEditingController(text: base64.encode(widget.channel.psk));
  String? _nameError;
  String? _keyError;

  @override
  void dispose() {
    _name.dispose();
    _key.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    Uint8List? psk;
    try {
      final t = _key.text.trim().replaceAll('-', '+').replaceAll('_', '/').replaceAll('=', '');
      psk = base64.decode(t.padRight((t.length + 3) ~/ 4 * 4, '='));
    } catch (_) {}
    setState(() {
      _nameError = utf8.encode(name).length > MeshChannel.maxNameBytes
          ? 'Too long (11 characters at most)'
          : (name.isEmpty && !widget.channel.isPrimary ? 'Give the channel a name' : null);
      _keyError = psk == null
          ? 'Not a valid key'
          : (MeshChannel.validPskLength(psk.length) ? null : 'A key is 16 or 32 bytes; use Generate for a new one');
    });
    if (_nameError != null || _keyError != null) return;
    Navigator.pop(context, widget.channel.copyWith(name: name, psk: psk));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.isNew ? 'Add channel' : 'Edit channel ${widget.channel.index}'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _name,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: 'Name',
                helperText: widget.channel.isPrimary ? 'Leave empty for the default channel name' : null,
                errorText: _nameError,
              ),
            ),
            TextField(
              controller: _key,
              autocorrect: false,
              enableSuggestions: false,
              minLines: 1,
              maxLines: 3,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
              decoration: InputDecoration(
                labelText: 'Key (base64)',
                helperText: 'Empty for no encryption',
                errorText: _keyError,
                errorMaxLines: 2,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton(
                  onPressed: () => setState(() => _key.text = base64.encode(_randomKey())),
                  child: const Text('Generate'),
                ),
                OutlinedButton(
                  onPressed: () => setState(() => _key.text = base64.encode(MeshChannel.defaultPsk)),
                  child: const Text('Default (public)'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            const Text(
              'Everyone on the channel needs exactly the same name and key.',
              style: TextStyle(color: Colors.white60, fontSize: 12),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _save, child: Text(widget.isNew ? 'Add' : 'Save')),
      ],
    );
  }
}
