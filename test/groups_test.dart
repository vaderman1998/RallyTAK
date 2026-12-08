import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tandemtak/app_state.dart';
import 'package:tandemtak/core/chat_groups.dart';
import 'package:tandemtak/core/cot/cot_builders.dart';
import 'package:tandemtak/core/cot/cot_event.dart';
import 'package:tandemtak/core/tak/server_groups.dart';
import 'package:tandemtak/core/tak/takproto.dart';

/// What another device makes of [e] after it has crossed the wire as XML.
ChatMessage? _seenBy(String uid, CotEvent e, {bool Function(String)? known}) =>
    parseChat(CotEvent.tryParse(e.toXml())!, selfUid: uid, knownGroup: known);

void main() {
  group('team and role rooms', () {
    final team = buildChat(
      senderUid: 'A',
      senderCallsign: 'ALPHA',
      text: 'cyan only',
      toUid: 'Cyan',
      toCallsign: 'Cyan',
      parent: teamGroupsParent,
      memberUids: ['B', 'C'],
      destCallsigns: ['BRAVO'],
    );

    test('team message has the shape ATAK expects', () {
      expect(team.uid, startsWith('GeoChat.A.Cyan.'));
      expect(team.detailXml, contains('parent="TeamGroups"'));
      expect(team.detailXml, contains('<chatgrp uid0="A" uid1="B" uid2="C" id="Cyan"/>'));
      expect(team.detailXml, contains('<marti><dest callsign="BRAVO"/></marti>'));
      // "to" names one recipient, so a room message must not carry it.
      expect(team.detailXml, isNot(contains(' to="')));
      expect(team.detailXml, isNot(contains('<hierarchy>')));
    });

    test('members and the sender file it under the team room', () {
      for (final uid in ['A', 'B', 'C']) {
        final m = _seenBy(uid, team)!;
        expect((m.kind, m.conversationId, m.conversationName), (ChatKind.team, 'Cyan', 'Cyan'));
      }
      expect(_seenBy('A', team)!.mine, isTrue);
    });

    test('survives the protobuf encoding', () {
      final back = TakProto.decodeDatagram(TakProto.encodeMesh(team))!;
      expect(parseChat(back, selfUid: 'B')!.kind, ChatKind.team);
    });

    test('role room', () {
      final e = buildChat(
          senderUid: 'A', senderCallsign: 'ALPHA', text: 'hq', toUid: 'HQ', toCallsign: 'HQ', memberUids: ['B']);
      final m = _seenBy('B', e)!;
      expect((m.kind, m.conversationId), (ChatKind.role, 'HQ'));
      expect(isRoleRoom('Team Member'), isFalse);
    });
  });

  group('direct messages', () {
    final dm = buildChat(senderUid: 'A', senderCallsign: 'ALPHA', text: 'psst', toUid: 'B', toCallsign: 'BRAVO');

    test('are not shown to anyone but the two parties', () {
      expect(_seenBy('B', dm)!.kind, ChatKind.direct);
      expect(_seenBy('B', dm)!.conversationId, 'A');
      expect(_seenBy('C', dm), isNull);
    });
  });

  group('created groups', () {
    final g = ChatGroup(id: 'g-1', name: 'Recon', owner: true, members: {'B': 'BRAVO', 'C': 'CHARLIE'});
    CotEvent message(String text, {ChatGroup? group, bool owner = true, Map<String, String>? to}) {
      final gg = group ?? g;
      return buildChat(
        senderUid: 'A',
        senderCallsign: 'ALPHA',
        text: text,
        toUid: gg.id,
        toCallsign: gg.name,
        parent: userGroupsParent,
        groupOwner: owner,
        memberUids: gg.members.keys.toList(),
        destCallsigns: (to ?? gg.members).values.toList(),
        hierarchyXml: gg.hierarchyXml(selfUid: 'A', selfCallsign: 'ALPHA'),
      );
    }

    test('message carries the member list', () {
      final e = message('hello');
      expect(e.detailXml, contains('parent="UserGroups" groupOwner="true"'));
      expect(
          e.detailXml,
          contains('<hierarchy><group uid="UserGroups" name="Groups"><group uid="g-1" name="Recon">'
              '<contact uid="B" name="BRAVO"/><contact uid="C" name="CHARLIE"/><contact uid="A" name="ALPHA"/>'
              '</group></group></hierarchy>'));
      expect(e.detailXml, contains('<dest callsign="BRAVO"/><dest callsign="CHARLIE"/>'));
    });

    test('a member learns the group and who is in it', () {
      final m = _seenBy('B', message('hello'))!;
      expect((m.kind, m.conversationId, m.conversationName, m.groupOwner), (ChatKind.group, 'g-1', 'Recon', true));
      expect(m.hierarchyMembers, {'A': 'ALPHA', 'B': 'BRAVO', 'C': 'CHARLIE'});
    });

    test('someone removed sees a member list without themselves', () {
      final smaller = ChatGroup(id: 'g-1', name: 'Recon', owner: true, members: {'B': 'BRAVO'});
      final m = _seenBy('C', message(kickedFromGroupText, group: smaller, to: {'C': 'CHARLIE'}), known: (_) => true)!;
      expect(m.kind, ChatKind.group);
      expect(m.hierarchyMembers!.containsKey('C'), isFalse);
    });

    test('a group with one other member is still a group, not a direct message', () {
      final pair = ChatGroup(id: 'g-2', name: 'Pair', owner: true, members: {'B': 'BRAVO'});
      expect(_seenBy('B', message('hi', group: pair))!.conversationId, 'g-2');
      expect(_seenBy('A', message('hi', group: pair))!.conversationId, 'g-2');
    });

    test('deleting a group names it in deleteChild', () {
      final e = buildChat(
        senderUid: 'A',
        senderCallsign: 'ALPHA',
        text: 'Deleted group: Recon',
        toUid: userGroupsParent,
        toCallsign: 'Groups',
        groupOwner: true,
        memberUids: ['B', 'C'],
        hierarchyXml: ChatGroup.emptyHierarchyXml,
        deleteChild: 'g-1',
      );
      final m = _seenBy('B', e)!;
      expect(m.deleteChild, 'g-1');
      expect(m.conversationId, 'g-1');
    });

    test('an ATAK group message with no member list still lands in the group', () {
      const xml = '<event version="2.0" uid="GeoChat.X.g-9.m1" type="b-t-f" how="h-g-i-g-o" '
          'time="2026-01-01T00:00:00Z" start="2026-01-01T00:00:00Z" stale="2026-01-02T00:00:00Z">'
          '<point lat="0" lon="0" hae="0" ce="0" le="0"/><detail>'
          '<__chat id="g-9" messageId="m1" senderCallsign="XRAY" chatroom="Old">'
          '<chatgrp id="g-9" uid0="X" uid1="B"/></__chat>'
          '<remarks source="BAO.F.ATAK.X" time="2026-01-01T00:00:00Z">hi</remarks></detail></event>';
      final m = parseChat(CotEvent.tryParse(xml)!, selfUid: 'B')!;
      expect((m.kind, m.conversationId, m.conversationName), (ChatKind.group, 'g-9', 'Old'));
      expect(m.listedUids, ['X', 'B']);
    });

    test('groups are stored and restored', () {
      final back = ChatGroup.listFromJson(ChatGroup.listToJson([g..locked = true])).single;
      expect((back.id, back.name, back.owner, back.locked), ('g-1', 'Recon', true, true));
      expect(back.members, g.members);
      expect(ChatGroup.listFromJson('not json'), isEmpty);
    });
  });

  group('chat history', () {
    test('messages, names and unread counts survive a save and load', () {
      final dm = parseChat(
          buildChat(senderUid: 'A', senderCallsign: 'ALPHA', text: 'psst "quoted" é', toUid: 'B', toCallsign: 'BRAVO'),
          selfUid: 'B')!;
      final team = parseChat(
          buildChat(senderUid: 'B', senderCallsign: 'BRAVO', text: 'cyan', toUid: 'Cyan', toCallsign: 'Cyan', memberUids: ['A']),
          selfUid: 'B')!;
      final raw = AppState.encodeChats({
        'A': [dm],
        'Cyan': [team]
      }, {
        'A': 'ALPHA'
      }, {
        'A': 2
      });
      final back = AppState.decodeChats(raw);
      expect(back.names, {'A': 'ALPHA'});
      expect(back.unread, {'A': 2});
      final m = back.chats['A']!.single;
      expect((m.id, m.senderUid, m.senderCallsign, m.text, m.mine, m.kind),
          (dm.id, 'A', 'ALPHA', 'psst "quoted" é', false, ChatKind.direct));
      expect(m.time.millisecondsSinceEpoch, dm.time.millisecondsSinceEpoch);
      final t = back.chats['Cyan']!.single;
      expect((t.mine, t.kind, t.conversationName), (true, ChatKind.team, 'Cyan'));
    });

    test('a damaged file loses history without failing', () {
      expect(AppState.decodeChats('{"messages":[{"id":1},3,{"id":"x"}],"unread":{"A":"many"}').chats, isEmpty);
      expect(AppState.decodeChats('').chats, isEmpty);
      expect(AppState.decodeChats('[]').names, isEmpty);
    });
  });

  group('server channels', () {
    const response = '{"version":"3","type":"com.bbn.marti.remote.groups.Group","data":['
        '{"name":"Blue","direction":"OUT","created":"2023-05-01","type":"SYSTEM","bitpos":2,"active":true,"description":"Blue force"},'
        '{"name":"Blue","direction":"IN","created":"2023-05-01","type":"SYSTEM","bitpos":2,"active":true},'
        '{"name":"__ANON__","direction":"OUT","created":1682899200000,"type":"SYSTEM","bitpos":0,"active":false},'
        '{"direction":"OUT"}],"nodeId":"n"}';

    test('reads the channel list', () {
      final all = ServerGroup.listFromResponse(response);
      expect(all.map((g) => '${g.name}/${g.direction}/${g.active}'),
          ['Blue/OUT/true', 'Blue/IN/true', '__ANON__/OUT/false']);
      expect(all.first.description, 'Blue force');
      expect(() => ServerGroup.listFromResponse('<html>'), throwsFormatException);
      expect(() => ServerGroup.listFromResponse('{"data":3}'), throwsFormatException);
    });

    test('a change sends every channel, both halves alike', () {
      final all = ServerGroup.listFromResponse(response);
      all.first.active = false;
      final body = jsonDecode(ServerGroup.activeRequestBody(all)) as List;
      expect(body.map((g) => '${g['name']}/${g['direction']}/${g['active']}'),
          ['Blue/OUT/false', 'Blue/IN/false', '__ANON__/OUT/false', '__ANON__/IN/false']);
      // Dates go back as milliseconds, as other TAK clients send them.
      expect(body.first['created'], DateTime.parse('2023-05-01').millisecondsSinceEpoch);
      expect(body[2]['created'], 1682899200000);
      expect(body.first['bitpos'], 2);
      expect((body.first as Map).containsKey('description'), isFalse);
    });
  });
}
