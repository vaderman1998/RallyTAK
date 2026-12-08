import 'package:flutter_test/flutter_test.dart';
import 'package:tandemtak/core/chat_groups.dart';
import 'package:tandemtak/core/cot/cot_builders.dart';
import 'package:tandemtak/core/cot/cot_event.dart';
import 'package:tandemtak/core/meshtastic/mesh_cot.dart';
import 'package:tandemtak/core/meshtastic/tak_packet.dart';
import 'package:tandemtak/core/proto/wire.dart';

ChatKind? rooms(String id) =>
    switch (id) { 'Cyan' => ChatKind.team, 'Medic' => ChatKind.role, 'g-1' => ChatKind.group, _ => null };

void main() {
  CotEvent toRoom(String id, String name, String parent, {String text = 'Moving out', String? hierarchy}) => buildChat(
      senderUid: 'A',
      senderCallsign: 'ALPHA',
      text: text,
      toUid: id,
      toCallsign: name,
      parent: parent,
      memberUids: ['B', 'C'],
      hierarchyXml: hierarchy,
      messageId: 'msg-1');

  ChatMessage? over72(CotEvent e, {String self = 'B', ChatKind? Function(String)? roomFor = rooms}) {
    final back = TakPacket.decode(TakPacket.encode(e, selfUid: 'A', selfCallsign: 'ALPHA')!,
        fromNode: 7, selfUid: self, roomFor: roomFor);
    return back == null ? null : parseChat(back, selfUid: self, knownGroup: (id) => id == 'g-1');
  }

  test('compact chat names the room and carries the message id', () {
    final bytes = TakPacket.encode(toRoom('Cyan', 'Cyan', teamGroupsParent), selfUid: 'A', selfCallsign: 'ALPHA')!;
    String? device, to, text;
    for (final f in ProtoReader(bytes).fields) {
      if (f.number == 2) device = f.message.fields.firstWhere((c) => c.number == 2).string;
      if (f.number == 6) {
        for (final c in f.message.fields) {
          if (c.number == 1) text = c.string;
          if (c.number == 2) to = c.string;
        }
      }
    }
    expect((device, to, text), ('A|msg-1', 'Cyan', 'Moving out'));
  });

  test('team, role and group messages arrive in their rooms', () {
    final team = over72(toRoom('Cyan', 'Cyan', teamGroupsParent))!;
    expect((team.kind, team.conversationId, team.senderUid, team.senderCallsign, team.text, team.id),
        (ChatKind.team, 'Cyan', 'A', 'ALPHA', 'Moving out', 'msg-1'));
    final role = over72(toRoom('Medic', 'Medic', rootContactGroup))!;
    expect((role.kind, role.conversationId), (ChatKind.role, 'Medic'));
    final group = over72(toRoom('g-1', 'Recon', userGroupsParent))!;
    expect((group.kind, group.conversationId, group.conversationName), (ChatKind.group, 'g-1', 'Recon'));
    expect(group.via, CotSource.meshtastic);
  });

  test('rooms we are not in, and other people\'s messages, are dropped', () {
    expect(over72(toRoom('Red', 'Red', teamGroupsParent)), isNull);
    expect(over72(toRoom('HQ', 'HQ', rootContactGroup)), isNull);
    expect(over72(toRoom('g-other', 'Other', userGroupsParent)), isNull);
    expect(over72(toRoom('Cyan', 'Cyan', teamGroupsParent), roomFor: null), isNull);
    final dm = buildChat(senderUid: 'A', senderCallsign: 'ALPHA', text: 'psst', toUid: 'B', toCallsign: 'BRAVO');
    expect(over72(dm, self: 'C'), isNull);
    final mine = over72(dm)!;
    expect((mine.kind, mine.conversationId, mine.text), (ChatKind.direct, 'A', 'psst'));
    final all = over72(buildChat(senderUid: 'A', senderCallsign: 'ALPHA', text: 'hi all'))!;
    expect((all.kind, all.conversationId), (ChatKind.everyone, allChatRooms));
  });

  test('reads what ATAK\'s plugin sends: no room name, receipts as text', () {
    ProtoWriter packet(String to, String text) => ProtoWriter()
      ..message(
          2,
          ProtoWriter()
            ..string(1, 'ALPHA')
            ..string(2, 'ANDROID-a|m-9'))
      ..message(
          6,
          ProtoWriter()
            ..string(1, text)
            ..string(2, to));
    final e = TakPacket.decode(packet('Cyan', 'Rally at the bridge').toBytes(),
        fromNode: 7, selfUid: 'ANDROID-b', roomFor: rooms)!;
    final m = parseChat(e, selfUid: 'ANDROID-b')!;
    expect((m.kind, m.conversationId, m.conversationName, m.senderUid, m.id),
        (ChatKind.team, 'Cyan', 'Cyan', 'ANDROID-a', 'm-9'));
    expect(TakPacket.decode(packet('ANDROID-b', 'ACK:D:m-3').toBytes(), fromNode: 7, selfUid: 'ANDROID-b'), isNull);
    expect(TakPacket.decode(packet('ANDROID-b', 'ACK:R:m-3').toBytes(), fromNode: 7, selfUid: 'ANDROID-b'), isNull);
  });

  test('a position report\'s uid is left alone', () {
    final sa = buildSelfSa(uid: 'ANDROID-a', callsign: 'ALPHA', team: 'Cyan', role: 'Team Member', lat: 1, lon: 2, staleSec: 60);
    final back = TakPacket.decode(TakPacket.encode(sa, selfUid: 'ANDROID-a', selfCallsign: 'ALPHA')!,
        fromNode: 7, selfUid: 'x')!;
    expect(back.uid, 'ANDROID-a');
  });

  test('chat sent in full keeps its room, members and id, and loses server routing', () {
    final g = ChatGroup(id: 'g-1', name: 'Recon', owner: true, members: {'B': 'BRAVO', 'C': 'CHARLIE'});
    final e = buildChat(
        senderUid: 'A',
        senderCallsign: 'ALPHA',
        text: updatedContactsText,
        toUid: g.id,
        toCallsign: g.name,
        parent: userGroupsParent,
        groupOwner: true,
        memberUids: g.members.keys.toList(),
        destCallsigns: ['BRAVO'],
        hierarchyXml: g.hierarchyXml(selfUid: 'A', selfCallsign: 'ALPHA'),
        messageId: 'msg-2');
    final xml = MeshCot.compactXml(e);
    expect(xml.contains('marti'), isFalse);
    final back = MeshCot.decode(MeshCot.compress(xml))!;
    final m = parseChat(back, selfUid: 'B')!;
    expect((m.kind, m.conversationId, m.conversationName, m.groupOwner, m.id, m.text),
        (ChatKind.group, 'g-1', 'Recon', true, 'msg-2', updatedContactsText));
    expect(m.hierarchyMembers!.keys.toSet(), {'A', 'B', 'C'});
    expect(m.via, CotSource.meshtastic);
  });
}
