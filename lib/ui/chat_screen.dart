import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/chat_groups.dart';
import '../core/cot/cot_builders.dart';
import '../core/settings.dart';
import 'settings_screen.dart' show SectionHeader;

/// Conversation list: everyone, our team and role rooms, created groups,
/// then direct threads.
class ChatScreen extends StatelessWidget {
  const ChatScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    DateTime lastAt(String id) => app.chats[id]?.lastOrNull?.time ?? DateTime.fromMillisecondsSinceEpoch(0);
    final rooms = [allChatRooms, app.teamRoomId, ?app.roleRoomId];
    final groups = app.groups.keys.toList()..sort((a, b) => lastAt(b).compareTo(lastAt(a)));
    final others = app.chats.keys.where((id) => !rooms.contains(id) && !app.groups.containsKey(id)).toList()
      ..sort((a, b) => lastAt(b).compareTo(lastAt(a)));

    Widget tile(String id) {
      final last = app.chats[id]?.lastOrNull;
      final unread = app.unread[id] ?? 0;
      final name = app.conversationName(id);
      final kind = app.kindOf(id);
      final group = app.groups[id];
      final (IconData icon, Color color, String empty) = switch (kind) {
        ChatKind.everyone => (Icons.groups, const Color(0xFF37474F), 'Message everyone you are connected to'),
        ChatKind.team => (Icons.flag, teamColor(id), 'Everyone on the $id team'),
        ChatKind.role => (Icons.badge_outlined, const Color(0xFF546E7A), 'Everyone with the $id role'),
        ChatKind.group => (
            group?.locked ?? false ? Icons.lock_outline : Icons.group,
            const Color(0xFF455A64),
            group?.locked ?? false ? 'You are no longer in this group' : '${(group?.members.length ?? 0) + 1} members'
          ),
        ChatKind.direct => (Icons.person, teamColor(app.contacts[id]?.team), ''),
      };
      final dark = color.computeLuminance() < 0.4;
      return ListTile(
        leading: CircleAvatar(backgroundColor: color, child: Icon(icon, color: dark ? Colors.white : Colors.black)),
        title: Text(name),
        subtitle: Text(
          last == null ? empty : '${last.mine ? 'Me' : last.senderCallsign}: ${last.text}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: unread > 0 ? Badge(label: Text('$unread')) : null,
        onTap: () => Navigator.of(context)
            .push(MaterialPageRoute<void>(builder: (_) => ChatThreadPage(conversationId: id, name: name))),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Chat'),
        actions: [
          IconButton(
            icon: const Icon(Icons.group_add_outlined),
            tooltip: 'New group',
            onPressed: () =>
                Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const GroupEditPage())),
          ),
        ],
      ),
      body: ListView(
        children: [
          for (final id in rooms) tile(id),
          for (final id in groups) tile(id),
          for (final id in others) tile(id),
          if (others.isEmpty)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                  'To message one person, open them from the Team tab or the map and choose Message. '
                  'To make a group, use the button at the top.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white60)),
            ),
        ],
      ),
    );
  }
}

/// Create a group, or see and change who is in one.
class GroupEditPage extends StatefulWidget {
  const GroupEditPage({super.key, this.groupId});

  /// Null to create a new group.
  final String? groupId;

  @override
  State<GroupEditPage> createState() => _GroupEditPageState();
}

class _GroupEditPageState extends State<GroupEditPage> {
  final TextEditingController _name = TextEditingController();
  final Map<String, String> _picked = {};
  String? _error;

  @override
  void initState() {
    super.initState();
    final g = context.read<AppState>().groups[widget.groupId];
    if (g != null) {
      _name.text = g.name;
      _picked.addAll(g.members);
    }
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save(ChatGroup? existing) {
    final app = context.read<AppState>();
    final name = _name.text.trim();
    if (name.isEmpty) return setState(() => _error = 'Give the group a name');
    if (_picked.isEmpty) return setState(() => _error = 'Choose at least one person');
    final nav = Navigator.of(context);
    if (existing == null) {
      final g = app.createGroup(name, _picked);
      nav.pushReplacement(
          MaterialPageRoute<void>(builder: (_) => ChatThreadPage(conversationId: g.id, name: g.name)));
    } else {
      app.setGroupMembers(existing.id, _picked);
      nav.pop();
    }
  }

  Future<void> _remove(ChatGroup g) async {
    final app = context.read<AppState>();
    final nav = Navigator.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(g.owner ? 'Delete "${g.name}" for everyone?' : 'Remove "${g.name}"?'),
        content: Text(g.owner
            ? 'The group and its messages are removed from this device, and members are told it was deleted.'
            : 'The group and its messages are removed from this device. Other members are not told, '
                'and it comes back if someone messages it again.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: Text(g.owner ? 'Delete' : 'Remove')),
        ],
      ),
    );
    if (ok != true) return;
    app.deleteGroup(g.id);
    // Leave this page and the group's thread behind it.
    nav.popUntil((r) => r.isFirst);
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final g = app.groups[widget.groupId];
    final creating = widget.groupId == null;
    final canEdit = creating || (g?.owner ?? false);
    // People who can be added: everyone reporting themselves, plus current
    // members we cannot see right now.
    final people = <String, String>{
      for (final c in app.contacts.values)
        if (!c.uid.startsWith('MESHTASTIC-')) c.uid: c.displayName,
      ..._picked,
    };
    final uids = people.keys.toList()..sort((a, b) => people[a]!.toLowerCase().compareTo(people[b]!.toLowerCase()));

    return Scaffold(
      appBar: AppBar(
        title: Text(creating ? 'New group' : 'Group'),
        actions: [
          if (g != null)
            IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: g.owner ? 'Delete group' : 'Remove group',
              onPressed: () => _remove(g),
            ),
        ],
      ),
      body: ListView(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: TextField(
              controller: _name,
              enabled: creating,
              decoration: InputDecoration(
                labelText: 'Group name',
                helperText: creating ? null : 'A group\'s name cannot be changed once it exists',
                errorText: _error,
              ),
            ),
          ),
          if (g != null && !g.owner)
            ListTile(
              leading: Icon(g.locked ? Icons.lock_outline : Icons.info_outline),
              title: Text(g.locked ? 'You were removed from this group' : 'Created by someone else'),
              subtitle: const Text('Only the person who made a group can change who is in it.'),
            ),
          SectionHeader(canEdit ? 'Members (${_picked.length} chosen)' : 'Members'),
          if (uids.isEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('Nobody to add yet. People appear here once you can see them on the map.',
                  style: TextStyle(color: Colors.white60)),
            ),
          for (final uid in uids)
            if (canEdit)
              CheckboxListTile(
                secondary: Icon(Icons.person, color: teamColor(app.contacts[uid]?.team)),
                title: Text(people[uid]!),
                subtitle: app.contacts.containsKey(uid) ? null : const Text('Not visible right now'),
                value: _picked.containsKey(uid),
                onChanged: (v) => setState(() {
                  _error = null;
                  v == true ? _picked[uid] = people[uid]! : _picked.remove(uid);
                }),
              )
            else if (_picked.containsKey(uid))
              ListTile(
                leading: Icon(Icons.person, color: teamColor(app.contacts[uid]?.team)),
                title: Text(people[uid]!),
                subtitle: app.contacts.containsKey(uid) ? null : const Text('Not visible right now'),
              ),
          if (canEdit)
            Padding(
              padding: const EdgeInsets.all(16),
              child: FilledButton(onPressed: () => _save(g), child: Text(creating ? 'Create group' : 'Save members')),
            ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 24),
            child: Text(
              'Group messages reach members through a TAK server, the local network, or a Meshtastic radio '
              'for members heard that way.',
              style: TextStyle(color: Colors.white60, fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }
}

class ChatThreadPage extends StatefulWidget {
  const ChatThreadPage({super.key, required this.conversationId, required this.name});

  final String conversationId;
  final String name;

  @override
  State<ChatThreadPage> createState() => _ChatThreadPageState();
}

class _ChatThreadPageState extends State<ChatThreadPage> {
  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();
  late final AppState _app;
  int _shown = 0;

  @override
  void initState() {
    super.initState();
    _app = context.read<AppState>();
    WidgetsBinding.instance.addPostFrameCallback((_) => _app.markRead(widget.conversationId));
  }

  @override
  void dispose() {
    if (_app.openConversation == widget.conversationId) _app.openConversation = null;
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    _input.clear();
    final everyone = widget.conversationId == allChatRooms;
    final warning = await _app.sendChat(
      text,
      toUid: widget.conversationId,
      toCallsign: everyone ? null : _app.conversationName(widget.conversationId),
    );
    if (warning != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(warning)));
    }
  }

  Future<void> _clearHistory() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Delete these messages?'),
        content: const Text('They are removed from this device only. Other people keep their copies.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok == true) _app.clearConversation(widget.conversationId);
  }

  String _time(DateTime t) {
    final l = t.toLocal();
    final now = DateTime.now();
    final clock = '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
    // Stored history spans days, so older messages carry their date.
    if (l.year == now.year && l.month == now.month && l.day == now.day) return clock;
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${l.day} ${months[l.month - 1]}${l.year == now.year ? '' : ' ${l.year}'} $clock';
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final messages = app.chats[widget.conversationId] ?? const <ChatMessage>[];
    if (messages.length != _shown) {
      _shown = messages.length;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
        app.markRead(widget.conversationId);
      });
    }
    final scheme = Theme.of(context).colorScheme;
    final kind = app.kindOf(widget.conversationId);
    final group = app.groups[widget.conversationId];
    final chatOff = app.settings.blockChat;
    final locked = (group?.locked ?? false) || chatOff;
    final isRoom = kind == ChatKind.team || kind == ChatKind.role || kind == ChatKind.group;
    final memberCount = isRoom ? app.roomMembers(widget.conversationId).length : 0;
    // A thread opened before its first message has no stored name yet.
    final title = kind == ChatKind.direct && !app.chatNames.containsKey(widget.conversationId)
        ? widget.name
        : app.conversationName(widget.conversationId);
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title),
            if (isRoom)
              Text(
                (group?.locked ?? false)
                    ? 'You are no longer in this group'
                    : (memberCount == 0 ? 'Nobody else here yet' : '$memberCount other${memberCount == 1 ? '' : 's'}'),
                style: const TextStyle(fontSize: 12, color: Colors.white60),
              ),
          ],
        ),
        actions: [
          if (group != null)
            IconButton(
              icon: const Icon(Icons.group_outlined),
              tooltip: 'Members',
              onPressed: () => Navigator.of(context)
                  .push(MaterialPageRoute<void>(builder: (_) => GroupEditPage(groupId: group.id))),
            ),
          PopupMenuButton<String>(
            onSelected: (_) => _clearHistory(),
            itemBuilder: (_) => [
              PopupMenuItem(value: 'clear', enabled: messages.isNotEmpty, child: const Text('Delete messages')),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: messages.isEmpty
                ? const Center(child: Text('No messages yet', style: TextStyle(color: Colors.white60)))
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.all(12),
                    itemCount: messages.length,
                    itemBuilder: (_, i) {
                      final m = messages[i];
                      return Align(
                        alignment: m.mine ? Alignment.centerRight : Alignment.centerLeft,
                        child: Container(
                          constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.8),
                          margin: const EdgeInsets.symmetric(vertical: 3),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          decoration: BoxDecoration(
                            color: m.mine ? scheme.primaryContainer : const Color(0xFF1E252B),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (!m.mine)
                                Text(m.senderCallsign,
                                    style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: teamColor(app.contacts[m.senderUid]?.team))),
                              Text(m.text),
                              const SizedBox(height: 2),
                              Text(
                                '${_time(m.time)}${m.via.isRadio ? ' · radio' : ''}',
                                style: const TextStyle(fontSize: 10, color: Colors.white54),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 4, 8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _input,
                      enabled: !locked,
                      minLines: 1,
                      maxLines: 4,
                      // Keeps messages within one LoRa packet when relayed by radio.
                      maxLength: app.meshtastic.isConnected && !isRoom ? 180 : null,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      decoration: InputDecoration(
                          hintText: chatOff ? 'Sending is switched off by the administrator' : 'Message',
                          border: const OutlineInputBorder(),
                          isDense: true,
                          counterText: ''),
                    ),
                  ),
                  IconButton(icon: const Icon(Icons.send), tooltip: 'Send', onPressed: locked ? null : _send),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
