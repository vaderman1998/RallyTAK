import 'package:flutter_test/flutter_test.dart';
import 'package:tandemtak/core/cot/cot_event.dart';
import 'package:tandemtak/core/tak/missions.dart';

void main() {
  const missionJson = {
    'version': '3',
    'type': 'Mission',
    'data': [
      {
        'name': 'Op North',
        'description': 'Northern sector',
        'tool': 'public',
        'keywords': ['recon'],
        'creatorUid': 'ANDROID-a',
        'createTime': '2026-11-30T10:00:00.000Z',
        'guid': 'g-123',
        'passwordProtected': true,
        'uids': [
          {
            'data': 'marker-1',
            'timestamp': '2026-12-01T09:00:00.000Z',
            'creatorUid': 'ANDROID-a',
            'details': {
              'type': 'a-h-G',
              'callsign': 'OBJ ALPHA',
              'color': '-65536',
              'location': {'lat': 51.5, 'lon': -0.12}
            }
          },
          {'data': 'marker-2', 'timestamp': 1764579600000},
          {'timestamp': 'no uid'}
        ],
        'contents': [
          {
            'timestamp': '2026-12-01T09:30:00.000Z',
            'creatorUid': 'ANDROID-b',
            'data': {
              'name': 'plan.pdf',
              'hash': 'abc123',
              'size': 2048,
              'mimeType': 'application/pdf',
              'submitter': 'bravo'
            }
          },
          {
            'data': {'name': 'no hash'}
          }
        ]
      }
    ]
  };

  test('reads a mission with its items and files', () {
    final m = Mission.listFromResponse(missionJson).single;
    expect((m.name, m.guid, m.description, m.passwordProtected, m.creatorUid),
        ('Op North', 'g-123', 'Northern sector', true, 'ANDROID-a'));
    expect(m.createTime, DateTime.utc(2026, 11, 30, 10));
    expect(m.items.map((i) => i.uid), ['marker-1', 'marker-2']);
    final i = m.items.first;
    expect((i.name, i.type, i.lat, i.lon, i.creatorUid), ('OBJ ALPHA', 'a-h-G', 51.5, -0.12, 'ANDROID-a'));
    expect(m.items[1].name, 'marker-2');
    expect(m.items[1].time, DateTime.fromMillisecondsSinceEpoch(1764579600000, isUtc: true));
    final f = m.files.single;
    expect((f.name, f.hash, f.size, f.mimeType, f.submitter), ('plan.pdf', 'abc123', 2048, 'application/pdf', 'bravo'));
  });

  test('tolerates answers that are not what was expected', () {
    expect(Mission.listFromResponse(null), isEmpty);
    expect(Mission.listFromResponse({'data': []}), isEmpty);
    expect(
        Mission.listFromResponse([
          {'name': 'Bare'}
        ]).single.name,
        'Bare');
    expect(
        Mission.listFromResponse({
          'data': {'name': 'One'}
        }).single.name,
        'One');
  });

  test('subscription answer gives the token and what the role allows', () {
    final s = MissionSubscription.fromResponse('Op North', {
      'data': {
        'token': 'jwt.token.here',
        'clientUid': 'ANDROID-me',
        'role': {
          'type': 'MISSION_READONLY_SUBSCRIBER',
          'permissions': ['MISSION_READ']
        }
      }
    });
    expect((s.token, s.role, s.canWrite, s.isOwner, s.roleLabel),
        ('jwt.token.here', 'MISSION_READONLY_SUBSCRIBER', false, false, 'Read only'));
    final w = MissionSubscription.fromResponse('X', {
      'data': {
        'role': {
          'type': 'MISSION_SUBSCRIBER',
          'permissions': ['MISSION_READ', 'MISSION_WRITE']
        }
      }
    });
    expect((w.canWrite, w.token), (true, null));
    // No role detail at all: assume an ordinary subscriber.
    expect(MissionSubscription.fromResponse('X', null).canWrite, isTrue);
  });

  test('reads log entries, newest first', () {
    final m = Mission.listFromResponse({
      'data': [
        {
          'name': 'Op North',
          'logs': [
            {
              'id': 'log-1',
              'content': 'Crossed the river',
              'creatorUid': 'ANDROID-a',
              'entryUid': 'e-1',
              'dtg': '2026-12-01T08:00:00.000Z',
              'missionNames': ['Op North'],
              'keywords': ['move'],
              'contentHashes': ['abc']
            },
            {'id': 7, 'content': 'At the objective', 'dtg': 1796119200000},
            {'content': 'no id'}
          ]
        }
      ]
    }).single;
    expect(m.logs.map((l) => l.id), ['7', 'log-1']);
    final first = m.logs.last;
    expect((first.content, first.creatorUid, first.entryUid), ('Crossed the river', 'ANDROID-a', 'e-1'));
    expect(first.dtg, DateTime.utc(2026, 12, 1, 8));
    expect(first.keywords, ['move']);
    expect(first.contentHashes, ['abc']);
    expect(Mission.listFromResponse({'data': [{'name': 'None'}]}).single.logs, isEmpty);
  });

  test('log entry request names the mission and carries the time', () {
    final created = MissionLogEntry.requestBody(
        mission: 'Op North',
        content: 'Hello',
        creatorUid: 'ANDROID-me',
        dtg: DateTime.utc(2026, 12, 2, 10, 30),
        entryUid: 'e-9');
    expect(created.containsKey('id'), isFalse);
    expect(created['missionNames'], ['Op North']);
    expect(created['dtg'], '2026-12-02T10:30:00.000Z');
    expect((created['content'], created['creatorUid'], created['entryUid']), ('Hello', 'ANDROID-me', 'e-9'));
    final updated = MissionLogEntry.requestBody(
        id: 'log-1', mission: 'Op North', content: 'Hi', creatorUid: 'A', dtg: DateTime.utc(2026), entryUid: 'e-1');
    expect(updated['id'], 'log-1');
  });

  test('subscriptions are stored and restored per server', () {
    final store = {
      'srv1': {
        'A': MissionSubscription(name: 'A', token: 't', role: 'MISSION_OWNER', permissions: ['MISSION_WRITE'])
      },
      'srv2': <String, MissionSubscription>{},
    };
    final back = MissionSubscription.storeFromJson(MissionSubscription.storeToJson(store));
    expect(back.keys, ['srv1']);
    final a = back['srv1']!['A']!;
    expect((a.token, a.isOwner, a.canWrite), ('t', true, true));
    expect(MissionSubscription.storeFromJson('garbage'), isEmpty);
  });

  test('reads the mission item document', () {
    const xml = '<?xml version="1.0" encoding="UTF-8"?><events>'
        '<event version="2.0" uid="marker-1" type="a-h-G" how="h-g-i-g-o" time="2026-12-01T09:00:00Z" '
        'start="2026-12-01T09:00:00Z" stale="2027-12-01T09:00:00Z"><point lat="51.5" lon="-0.12" hae="0" ce="10" le="10"/>'
        '<detail><contact callsign="OBJ ALPHA"/></detail></event>'
        '<event version="2.0" uid="marker-2" type="b-m-p-s-m" how="h-g-i-g-o" time="2026-12-01T09:00:00Z" '
        'start="2026-12-01T09:00:00Z" stale="2027-12-01T09:00:00Z"><point lat="1" lon="2" hae="0" ce="10" le="10"/>'
        '<detail/></event></events>';
    final events = MissionClient.parseEvents(xml, sourceName: 'srv');
    expect(events.map((e) => e.uid), ['marker-1', 'marker-2']);
    expect((events.first.callsign, events.first.lat, events.first.source, events.first.sourceName),
        ('OBJ ALPHA', 51.5, CotSource.server, 'srv'));
    expect(MissionClient.parseEvents(''), isEmpty);
    expect(MissionClient.parseEvents('<events/>'), isEmpty);
    expect(MissionClient.parseEvents('not xml'), isEmpty);
  });

  test('reads change history', () {
    final c = MissionChange.fromJson({
      'type': 'ADD_CONTENT',
      'contentUid': 'marker-1',
      'creatorUid': 'ANDROID-a',
      'timestamp': '2026-12-01T09:00:00.000Z',
      'details': {'type': 'a-h-G', 'callsign': 'OBJ ALPHA'}
    })!;
    expect((c.summary, c.creatorUid), ('Added OBJ ALPHA', 'ANDROID-a'));
    final f = MissionChange.fromJson({
      'type': 'REMOVE_CONTENT',
      'contentResource': {'name': 'plan.pdf', 'hash': 'abc'}
    })!;
    expect(f.summary, 'Removed plan.pdf');
    expect(MissionChange.fromJson({'no': 'type'}), isNull);
  });

  test('understands mission notices on the stream', () {
    CotEvent notice(String type, String detail) => CotEvent.tryParse(
        '<event version="2.0" uid="x" type="$type" how="h-g-i-g-o" time="2026-12-01T09:00:00Z" '
        'start="2026-12-01T09:00:00Z" stale="2026-12-01T09:00:20Z">'
        '<point lat="0" lon="0" hae="0" ce="9999999" le="9999999"/><detail>$detail</detail></event>')!;
    final change = MissionNotice.fromEvent(notice(
        't-x-m-c',
        '<mission name="Op North" guid="g-123" type="CHANGE" authorUid="ANDROID-a" tool="public"><MissionChanges>'
            '<MissionChange><contentUid>marker-1</contentUid><type>ADD_CONTENT</type></MissionChange>'
            '</MissionChanges></mission>'))!;
    expect((change.mission, change.isDelete, change.isCreate, change.isInvite), ('Op North', false, false, false));
    expect(MissionNotice.fromEvent(notice('t-x-m-d', '<mission name="Op North" type="DELETE"/>'))!.isDelete, isTrue);
    final invite = MissionNotice.fromEvent(notice(
        't-x-m-i', '<mission name="Op North" type="INVITE" token="tok"><role type="MISSION_SUBSCRIBER"/></mission>'))!;
    expect((invite.isInvite, invite.token, invite.role), (true, 'tok', 'MISSION_SUBSCRIBER'));
    expect(MissionNotice.fromEvent(notice('t-x-m-c', '<mission type="CHANGE"/>')), isNull);
    expect(MissionNotice.fromEvent(notice('a-f-G', '<mission name="x"/>')), isNull);
  });
}
