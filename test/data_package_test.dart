import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tandemtak/core/cot/cot_event.dart';
import 'package:tandemtak/core/package_record.dart';
import 'package:tandemtak/core/tak/data_package.dart';
import 'package:tandemtak/core/tak/package_client.dart';

void main() {
  final marker = CotEvent(
      uid: 'a1b2-uid', type: 'a-h-G', lat: 51.5, lon: -0.12, detailXml: '<contact callsign="OP North"/>');

  test('a package of map items is laid out the way ATAK lays one out', () {
    final pkg = DataPackage.ofEvents('Patrol "Brief"', [marker], remarks: '#alpha');
    final zip = ZipDecoder().decodeBytes(pkg.toZip());
    expect(zip.files.map((f) => f.name).toSet(), {'MANIFEST/manifest.xml', 'a1b2-uid/a1b2-uid.cot'});
    final manifest = pkg.manifestXml;
    expect(manifest, contains('<MissionPackageManifest version="2">'));
    expect(manifest, contains('<Parameter name="uid" value="${pkg.uid}"/>'));
    expect(manifest, contains('<Parameter name="name" value="Patrol &quot;Brief&quot;"/>'));
    expect(manifest, contains('<Content ignore="false" zipEntry="a1b2-uid/a1b2-uid.cot">'));
    expect(manifest, contains('<Parameter name="uid" value="a1b2-uid"/>'));
    expect(pkg.fileName, 'Patrol_Brief_.zip');

    final back = DataPackage.read(pkg.toZip());
    expect((back.uid, back.name, back.remarks), (pkg.uid, 'Patrol "Brief"', '#alpha'));
    final item = back.items.single;
    expect((item.kind, item.params['uid'], item.event?.callsign, item.event?.type),
        (PackageItemKind.mapItem, 'a1b2-uid', 'OP North', 'a-h-G'));
  });

  test('each kind of file is recognised, and ignored ones are left out', () {
    Archive zipOf(Map<String, List<int>> files) {
      final a = Archive();
      files.forEach((name, bytes) => a.addFile(ArchiveFile.bytes(name, bytes)));
      return a;
    }

    const manifest = '''<?xml version="1.0" encoding="UTF-8"?>
<MissionPackageManifest version="2">
  <Configuration>
    <Parameter name="uid" value="pkg-1"/>
    <Parameter name="name" value="Mixed"/>
    <Parameter name="onReceiveDelete" value="true"/>
  </Configuration>
  <Contents>
    <Content ignore="false" zipEntry="m/m.cot"><Parameter name="uid" value="a1b2-uid"/></Content>
    <Content ignore="true" zipEntry="x/skip.cot"/>
    <Content ignore="false" zipEntry="h1\\photo.jpg"><Parameter name="uid" value="a1b2-uid"/></Content>
  </Contents>
</MissionPackageManifest>''';
    final inner = ZipEncoder().encodeBytes(zipOf({'server.pref': utf8.encode('<preferences/>')}));
    // Zipped on a desktop with a folder around everything.
    final bytes = ZipEncoder().encodeBytes(zipOf({
      'Mixed/MANIFEST/manifest.xml': utf8.encode(manifest),
      'Mixed/m/m.cot': utf8.encode(marker.toXml()),
      'Mixed/x/skip.cot': utf8.encode(marker.toXml()),
      'Mixed/h1/photo.jpg': [0xFF, 0xD8, 0xFF],
      'Mixed/maps/topo.xml': utf8.encode('<customMapSource><name>T</name><url>http://x/{z}/{x}/{y}</url></customMapSource>'),
      'Mixed/maps/area.sqlite': [...'SQLite format 3'.codeUnits, 0, 1, 2],
      'Mixed/certs/truststore.p12': [1, 2, 3],
      'Mixed/server.pref': utf8.encode('<?xml version="1.0"?><preferences></preferences>'),
      'Mixed/inner/config.zip': inner,
    }));
    final pkg = DataPackage.read(bytes);
    expect((pkg.uid, pkg.name, pkg.settings['onReceiveDelete']), ('pkg-1', 'Mixed', 'true'));
    final kinds = {for (final i in pkg.items) i.fileName: i.kind};
    expect(kinds, {
      'm.cot': PackageItemKind.mapItem,
      'skip.cot': PackageItemKind.mapItem,
      'photo.jpg': PackageItemKind.file,
      'topo.xml': PackageItemKind.mapSource,
      'area.sqlite': PackageItemKind.mapFile,
      'truststore.p12': PackageItemKind.certificate,
      'server.pref': PackageItemKind.serverSettings,
      'config.zip': PackageItemKind.package,
    });
    expect(pkg.active.map((i) => i.fileName), isNot(contains('skip.cot')));
    expect(pkg.items.firstWhere((i) => i.fileName == 'photo.jpg').params['uid'], 'a1b2-uid');
    expect(pkg.counts[PackageItemKind.mapItem], 1);

    // A plain zip with no manifest is a package of what is in it.
    final plain = DataPackage.read(ZipEncoder().encodeBytes(zipOf({'m.cot': utf8.encode(marker.toXml())})),
        fallbackName: 'loose');
    expect((plain.name, plain.items.single.kind), ('loose', PackageItemKind.mapItem));
    expect(() => DataPackage.read([1, 2, 3]), throwsFormatException);
  });

  test('a file offer and its answer carry what ATAK expects', () {
    final share = FileShare(
        fileName: 'Patrol-Brief.zip',
        url: 'https://10.0.0.5:8443/Marti/sync/content?hash=72fb&x=1',
        size: 1814,
        sha256: '72fb',
        senderUid: 'ANDROID-abc',
        senderCallsign: 'GEMINI',
        name: 'Patrol-Brief');
    final offer = share.toEvent(toCallsigns: ['JDOG'], ackUid: 'ack-1');
    expect((offer.type, offer.how), ('b-f-t-r', 'h-e'));
    expect(offer.stale.difference(offer.time).inSeconds, 10);
    expect(offer.detailXml, contains('senderUrl="https://10.0.0.5:8443/Marti/sync/content?hash=72fb&amp;x=1"'));
    expect(offer.detailXml, contains('<ackrequest uid="ack-1" ackrequested="true" tag="Patrol-Brief"/>'));
    expect(offer.detailXml, contains('<marti><dest callsign="JDOG"/></marti>'));

    // As it comes back in off the wire.
    final heard = FileShare.fromEvent(CotEvent.tryParse(offer.toXml())!)!;
    expect((heard.fileName, heard.url, heard.size, heard.sha256, heard.senderUid, heard.senderCallsign, heard.name),
        ('Patrol-Brief.zip', share.url, 1814, '72fb', 'ANDROID-abc', 'GEMINI', 'Patrol-Brief'));
    expect((heard.ackUid, heard.ackTag, heard.onServer, heard.peerHosted), ('ack-1', 'Patrol-Brief', true, false));

    final ack = heard.ack(selfUid: 'ANDROID-me', success: true, reason: 'File transferred successfully')!;
    expect((ack.type, ack.how, ack.uid), ('b-f-t-a', 'm-g', 'ANDROID-me'));
    expect(ack.detailXml, contains('<marti><dest callsign="GEMINI"/></marti>'));
    final answer = FileShareAck.fromEvent(CotEvent.tryParse(ack.toXml())!)!;
    expect((answer.ackUid, answer.fromUid, answer.success, answer.reason),
        ('ack-1', 'ANDROID-me', true, 'File transferred successfully'));

    // An offer missing a part the download needs is not one.
    final broken = CotEvent(uid: 'u', type: 'b-f-t-r', lat: 0, lon: 0, detailXml: '<fileshare filename="a.zip"/>');
    expect(FileShare.fromEvent(broken), isNull);
    // A device hosting the file itself.
    final peer = CotEvent(
        uid: 'u',
        type: 'b-f-t-r',
        lat: 0,
        lon: 0,
        detailXml: '<fileshare filename="a.zip" senderUrl="http://192.168.1.5:8080/getfile?file=0&amp;sender=x" '
            'sizeInBytes="5" sha256="AB" senderUid="s" senderCallsign="S" name="a" peerHosted="true" httpsPort="8443"/>');
    final p = FileShare.fromEvent(peer)!;
    expect((p.onServer, p.peerHosted, p.httpsPort, p.sha256, p.ackUid), (false, true, 8443, 'ab', null));
    expect(p.ack(selfUid: 'me', success: true, reason: ''), isNull);
  });

  test('the upload body is one form part named assetfile', () {
    final (body, type) = packageUploadBody('Patrol-Brief.zip', [1, 2, 3]);
    final boundary = type.split('boundary=').last;
    expect(type, startsWith('multipart/form-data; boundary='));
    final text = latin1.decode(body);
    expect(text, startsWith('--$boundary\r\nContent-Disposition: form-data; name="assetfile"; filename="Patrol-Brief.zip"\r\n'));
    expect(text, contains('Content-Type: application/x-zip-compressed\r\n\r\n\x01\x02\x03\r\n--$boundary--\r\n'));
  });

  test('a server\'s list of packages is read, newest first and without repeats', () {
    final list = ServerPackage.listFromResponse({
      'resultCount': 3,
      'results': [
        {'UID': 'u1', 'Name': 'Old.zip', 'Hash': 'AA11', 'Size': '2048', 'SubmissionUser': 'admin',
          'SubmissionDateTime': '2026-11-01T10:00:00.000Z', 'Keywords': ['missionpackage']},
        {'UID': 'u2', 'Name': 'New.zip', 'Hash': 'bb22', 'Size': 512, 'SubmissionDateTime': '2026-12-01T10:00:00.000Z'},
        {'UID': 'u3', 'Name': 'Again.zip', 'Hash': 'aa11'},
        {'UID': 'u4', 'Name': 'No hash'},
      ],
    });
    expect(list.map((p) => p.name), ['New.zip', 'Old.zip']);
    expect((list.last.hash, list.last.size, list.last.user, list.first.size), ('aa11', 2048, 'admin', 512));
    expect(ServerPackage.listFromResponse(null), isEmpty);
    expect(ServerPackage.listFromResponse({'resultCount': 0}), isEmpty);
  });

  test('a record survives being saved, and a result reads as a sentence', () {
    final r = PackageRecord(
        id: 'pkg-1', name: 'Mixed', fileName: 'Mixed.zip', size: 10, sha256: 'ab', origin: PackageRecord.received,
        summary: '1 map item', from: 'GEMINI', sentTo: {'JDOG': 'received'});
    final back = PackageRecord.listFromJson(PackageRecord.listToJson([r])).single;
    expect((back.id, back.name, back.origin, back.from, back.sentTo['JDOG']), ('pkg-1', 'Mixed', 'received', 'GEMINI', 'received'));
    final result = PackageImport('x')
      ..mapItems = 3
      ..maps = 1;
    expect(result.summary, '3 map items, 1 map');
    expect(PackageImport('x').summary, 'nothing this app can use');
  });
}
