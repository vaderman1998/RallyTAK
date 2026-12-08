import 'dart:convert';

import 'cot/cot_event.dart';

/// Group ids ATAK uses as the parents of chat conversations.
const String rootContactGroup = 'RootContactGroup';
const String teamGroupsParent = 'TeamGroups';
const String userGroupsParent = 'UserGroups';

/// Messages ATAK sends to carry a membership change. They are bookkeeping,
/// not conversation.
const String updatedContactsText = '[UPDATED CONTACTS]';
const String kickedFromGroupText = '[KICKED FROM GROUP]';

/// A chat group somebody created, as opposed to a team or role room whose
/// members are whoever currently reports that team or role.
class ChatGroup {
  ChatGroup({required this.id, required this.name, required this.owner, Map<String, String>? members, this.locked = false})
      : members = members ?? {};

  final String id;
  String name;

  /// We created it, so we decide who is in it.
  final bool owner;

  /// Members other than us, UID to callsign.
  final Map<String, String> members;

  /// We were removed from it: the history stays, sending is off.
  bool locked;

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'owner': owner, 'members': members, 'locked': locked};

  factory ChatGroup.fromJson(Map<String, dynamic> j) => ChatGroup(
        id: j['id'] as String,
        name: j['name'] as String? ?? 'Group',
        owner: j['owner'] as bool? ?? false,
        members: (j['members'] as Map?)?.map((k, v) => MapEntry('$k', '$v')) ?? {},
        locked: j['locked'] as bool? ?? false,
      );

  static List<ChatGroup> listFromJson(String raw) {
    try {
      return (jsonDecode(raw) as List).map((e) => ChatGroup.fromJson(e as Map<String, dynamic>)).toList();
    } catch (_) {
      return [];
    }
  }

  static String listToJson(Iterable<ChatGroup> groups) => jsonEncode(groups.map((g) => g.toJson()).toList());

  /// The `<hierarchy>` element that tells recipients who is in the group.
  /// [selfUid]/[selfCallsign] are included as a member.
  String hierarchyXml({required String selfUid, required String selfCallsign}) {
    String e(String s) => CotEvent.escape(s);
    final b = StringBuffer()
      ..write('<hierarchy><group uid="$userGroupsParent" name="Groups">')
      ..write('<group uid="${e(id)}" name="${e(name)}">');
    for (final m in members.entries) {
      b.write('<contact uid="${e(m.key)}" name="${e(m.value)}"/>');
    }
    b
      ..write('<contact uid="${e(selfUid)}" name="${e(selfCallsign)}"/>')
      ..write('</group></group></hierarchy>');
    return b.toString();
  }

  /// The hierarchy sent when a group is deleted: the parent with nothing in it.
  static const String emptyHierarchyXml = '<hierarchy><group uid="$userGroupsParent" name="Groups"/></hierarchy>';
}
