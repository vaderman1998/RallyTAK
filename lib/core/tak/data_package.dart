import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';
import 'package:xml/xml.dart';

import '../cot/cot_event.dart';

/// What one file in a data package is, which decides what importing does
/// with it.
enum PackageItemKind {
  /// A CoT event: a marker, route or shape.
  mapItem,

  /// ATAK map source XML: an online map to add.
  mapSource,

  /// An offline map file (MBTiles, SQLite tiles or GeoPackage).
  mapFile,

  /// Server connection settings (`.pref`) and the certificates they use.
  serverSettings,
  certificate,

  /// Another package inside this one.
  package,

  /// A KML or KMZ file: points, lines, areas and pictures laid over the map.
  kml,

  /// Anything else: kept with the package, not imported anywhere.
  file,
}

/// One file in a data package.
class PackageItem {
  PackageItem(this.path, this.bytes, {this.params = const {}, this.ignore = false});

  /// Where it sits in the zip, with forward slashes.
  final String path;
  final Uint8List bytes;

  /// The manifest's parameters for this file, such as the `uid` of the
  /// marker an attachment belongs to.
  final Map<String, String> params;

  /// Marked in the manifest as not to be imported.
  final bool ignore;

  String get fileName => path.split('/').last;

  String get _extension {
    final dot = fileName.lastIndexOf('.');
    return dot < 0 ? '' : fileName.substring(dot + 1).toLowerCase();
  }

  String get _start => utf8.decode(bytes.length > 600 ? Uint8List.sublistView(bytes, 0, 600) : bytes, allowMalformed: true);

  PackageItemKind get kind {
    final ext = _extension;
    if (bytes.length > 15 && String.fromCharCodes(bytes.sublist(0, 15)) == 'SQLite format 3') {
      return PackageItemKind.mapFile;
    }
    if (bytes.length > 3 && bytes[0] == 0x50 && bytes[1] == 0x4B && (ext == 'zip' || ext == 'dpk')) {
      return PackageItemKind.package;
    }
    if (ext == 'kml' || ext == 'kmz') return PackageItemKind.kml;
    if (ext == 'pref') return PackageItemKind.serverSettings;
    if (ext == 'p12' || ext == 'pem' || ext == 'crt') return PackageItemKind.certificate;
    if (ext == 'cot' || ext == 'xml') {
      final start = _start;
      if (start.contains('<event')) return PackageItemKind.mapItem;
      if (start.contains('customMapSource') ||
          start.contains('customWmsMapSource') ||
          start.contains('customMultiLayerMapSource')) {
        return PackageItemKind.mapSource;
      }
      if (start.contains('<preferences')) return PackageItemKind.serverSettings;
    }
    return PackageItemKind.file;
  }

  /// The CoT event in a [PackageItemKind.mapItem] file.
  CotEvent? get event => CotEvent.tryParse(utf8.decode(bytes, allowMalformed: true), source: CotSource.local);
}

/// A TAK data package (ATAK calls it a mission package): a zip holding map
/// items and files, with a manifest at `MANIFEST/manifest.xml` listing them.
class DataPackage {
  DataPackage({String? uid, required this.name, this.remarks = '', List<PackageItem>? items, Map<String, String>? settings})
      : uid = uid ?? const Uuid().v4(),
        items = items ?? [],
        settings = settings ?? {};

  static const String manifestPath = 'MANIFEST/manifest.xml';

  final String uid;
  final String name;
  final String remarks;
  final List<PackageItem> items;

  /// The manifest's own parameters, beyond the uid and name.
  final Map<String, String> settings;

  /// The files importing would act on.
  Iterable<PackageItem> get active => items.where((i) => !i.ignore);

  /// How many files of each kind there are, for a summary line.
  Map<PackageItemKind, int> get counts {
    final out = <PackageItemKind, int>{};
    for (final i in active) {
      out[i.kind] = (out[i.kind] ?? 0) + 1;
    }
    return out;
  }

  static String _norm(String path) => path.replaceAll('\\', '/').replaceFirst(RegExp(r'^\./'), '');

  static Map<String, String> _params(XmlElement? el) => {
        for (final p in el?.childElements.where((c) => c.name.local == 'Parameter') ?? const <XmlElement>[])
          if (p.getAttribute('name') != null) p.getAttribute('name')!: p.getAttribute('value') ?? '',
      };

  /// Reads a package from the bytes of its zip. A zip with no manifest is
  /// taken as a package of everything in it, named [fallbackName]. Throws
  /// [FormatException] when the bytes are not a zip.
  static DataPackage read(List<int> zipBytes, {String fallbackName = 'Data package'}) {
    const notZip = FormatException('That file is not a data package (not a zip file)');
    // The zip reader takes anything and reports it empty, so check first.
    if (zipBytes.length < 4 || zipBytes[0] != 0x50 || zipBytes[1] != 0x4B) throw notZip;
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(zipBytes);
    } catch (_) {
      throw notZip;
    }
    final files = {
      for (final f in archive.files.where((f) => f.isFile)) _norm(f.name): Uint8List.fromList(f.content as List<int>),
    };
    // A package zipped with a wrapping folder has its manifest, and every
    // entry the manifest names, under that folder.
    final manifestKey = files.keys.where((k) => k.toLowerCase().endsWith(manifestPath.toLowerCase())).firstOrNull;
    final base = manifestKey == null ? '' : manifestKey.substring(0, manifestKey.length - manifestPath.length);
    XmlElement? root;
    if (manifestKey != null) {
      try {
        root = XmlDocument.parse(utf8.decode(files[manifestKey]!, allowMalformed: true)).rootElement;
      } catch (_) {
        // A damaged manifest: fall back to taking every file.
      }
    }
    final settings = _params(root?.getElement('Configuration'));
    final listed = <String, XmlElement>{
      for (final c in root?.getElement('Contents')?.childElements.where((c) => c.name.local == 'Content') ??
          const <XmlElement>[])
        if (c.getAttribute('zipEntry') != null) '$base${_norm(c.getAttribute('zipEntry')!)}': c,
    };
    final items = <PackageItem>[
      for (final e in files.entries)
        if (e.key != manifestKey)
          PackageItem(
            e.key,
            e.value,
            params: _params(listed[e.key]),
            ignore: listed[e.key]?.getAttribute('ignore')?.toLowerCase() == 'true',
          ),
    ];
    final uid = settings.remove('uid');
    final name = settings.remove('name');
    return DataPackage(
      uid: uid == null || uid.isEmpty ? null : uid,
      name: name == null || name.isEmpty ? fallbackName : name,
      remarks: settings.remove('remarks') ?? '',
      items: items,
      settings: settings,
    );
  }

  /// A package of map items, each filed the way ATAK does: `<uid>/<uid>.cot`.
  factory DataPackage.ofEvents(String name, Iterable<CotEvent> events, {String remarks = ''}) => DataPackage(
        name: name,
        remarks: remarks,
        items: [
          for (final e in events)
            PackageItem('${_fileSafe(e.uid)}/${_fileSafe(e.uid)}.cot', Uint8List.fromList(utf8.encode(e.toXml())),
                params: {'uid': e.uid}),
        ],
      );

  static String _fileSafe(String s) => s.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');

  static String _attr(String v) => const HtmlEscape(HtmlEscapeMode.attribute).convert(v);

  String get manifestXml {
    final b = StringBuffer('<MissionPackageManifest version="2">\n  <Configuration>\n')
      ..write('    <Parameter name="uid" value="${_attr(uid)}"/>\n')
      ..write('    <Parameter name="name" value="${_attr(name)}"/>\n');
    if (remarks.isNotEmpty) b.write('    <Parameter name="remarks" value="${_attr(remarks)}"/>\n');
    settings.forEach((k, v) => b.write('    <Parameter name="${_attr(k)}" value="${_attr(v)}"/>\n'));
    b.write('  </Configuration>\n  <Contents>\n');
    for (final i in items) {
      b.write('    <Content ignore="${i.ignore}" zipEntry="${_attr(i.path)}"');
      if (i.params.isEmpty) {
        b.write('/>\n');
      } else {
        b.write('>\n');
        i.params.forEach((k, v) => b.write('      <Parameter name="${_attr(k)}" value="${_attr(v)}"/>\n'));
        b.write('    </Content>\n');
      }
    }
    b.write('  </Contents>\n</MissionPackageManifest>\n');
    return b.toString();
  }

  /// The package as the bytes of its zip.
  Uint8List toZip() {
    final archive = Archive()..addFile(ArchiveFile.bytes(manifestPath, utf8.encode(manifestXml)));
    for (final i in items) {
      archive.addFile(ArchiveFile.bytes(i.path, i.bytes));
    }
    return ZipEncoder().encodeBytes(archive);
  }

  /// A file name for the zip, from the package's name.
  String get fileName => '${_fileSafe(name).isEmpty ? 'package' : _fileSafe(name)}.zip';

  static String sha256Of(List<int> bytes) => sha256.convert(bytes).toString();
}

/// A contact's offer of a file, usually a data package: the `fileshare`
/// detail of a `b-f-t-r` event.
class FileShare {
  FileShare({
    required this.fileName,
    required this.url,
    required this.size,
    required this.sha256,
    required this.senderUid,
    required this.senderCallsign,
    required this.name,
    this.peerHosted = false,
    this.httpsPort,
    this.ackUid,
    this.ackTag,
  });

  static const String requestType = 'b-f-t-r';
  static const String ackType = 'b-f-t-a';

  final String fileName;

  /// Where to fetch it: on a TAK Server (a `/Marti/` address), or on the
  /// sender's own device when [peerHosted].
  final String url;
  final int size;
  final String sha256;
  final String senderUid;
  final String senderCallsign;
  final String name;
  final bool peerHosted;
  final int? httpsPort;

  /// The id to quote when acknowledging, if the sender asked for that.
  final String? ackUid;
  final String? ackTag;

  bool get onServer => url.contains('/Marti/');

  /// Reads the offer in [e], or null when it is not one or lacks a part the
  /// download needs.
  static FileShare? fromEvent(CotEvent e) {
    String? a(String name) {
      final v = e.attr('fileshare', name);
      return v == null || v.isEmpty ? null : v;
    }

    final fileName = a('filename'), url = a('senderUrl'), hash = a('sha256'), name = a('name');
    final senderUid = a('senderUid'), senderCallsign = a('senderCallsign');
    final size = int.tryParse(a('sizeInBytes') ?? '');
    if (fileName == null ||
        url == null ||
        hash == null ||
        name == null ||
        senderUid == null ||
        senderCallsign == null ||
        size == null) {
      return null;
    }
    final wantsAck = e.attr('ackrequest', 'ackrequested')?.toLowerCase() == 'true';
    return FileShare(
      fileName: fileName,
      url: url,
      size: size,
      sha256: hash.toLowerCase(),
      senderUid: senderUid,
      senderCallsign: senderCallsign,
      name: name,
      peerHosted: a('peerHosted')?.toLowerCase() == 'true',
      httpsPort: int.tryParse(a('httpsPort') ?? ''),
      ackUid: wantsAck ? e.attr('ackrequest', 'uid') : null,
      ackTag: e.attr('ackrequest', 'tag'),
    );
  }

  /// The event that offers this file to [toCallsigns] through a TAK Server.
  /// [ackUid] comes back in each recipient's acknowledgement.
  CotEvent toEvent({required List<String> toCallsigns, required String ackUid, double lat = 0, double lon = 0}) {
    final e = CotEvent.escape;
    final now = DateTime.now().toUtc();
    final d = StringBuffer()
      ..write('<fileshare filename="${e(fileName)}" senderUrl="${e(url)}" sizeInBytes="$size" sha256="$sha256"')
      ..write(' senderUid="${e(senderUid)}" senderCallsign="${e(senderCallsign)}" name="${e(name)}"')
      // Held on this device, not on a server; the secure port is where a
      // recipient that prefers one fetches it instead.
      ..write(peerHosted ? ' peerHosted="true"${httpsPort == null ? '' : ' httpsPort="$httpsPort"'}/>' : '/>')
      ..write('<ackrequest uid="${e(ackUid)}" ackrequested="true" tag="${e(name)}"/>');
    if (toCallsigns.isNotEmpty) {
      d.write('<marti>');
      for (final c in toCallsigns) {
        d.write('<dest callsign="${e(c)}"/>');
      }
      d.write('</marti>');
    }
    return CotEvent(
      uid: const Uuid().v4(),
      type: requestType,
      how: 'h-e',
      lat: lat,
      lon: lon,
      time: now,
      start: now,
      stale: now.add(const Duration(seconds: 10)),
      detailXml: d.toString(),
    );
  }

  /// The answer to the sender once the file has, or has not, been fetched.
  /// Null when no acknowledgement was asked for.
  CotEvent? ack({
    required String selfUid,
    required bool success,
    required String reason,
    double lat = 0,
    double lon = 0,
  }) {
    final id = ackUid;
    if (id == null || id.isEmpty) return null;
    final e = CotEvent.escape;
    final now = DateTime.now().toUtc();
    return CotEvent(
      uid: selfUid,
      type: ackType,
      how: 'm-g',
      lat: lat,
      lon: lon,
      time: now,
      start: now,
      stale: now.add(const Duration(seconds: 10)),
      detailXml: '<ackresponse uid="${e(id)}" senderUid="${e(selfUid)}" success="$success"'
          ' tag="${e(ackTag ?? name)}" reason="${e(reason)}" sha256="$sha256" sizeInBytes="$size"/>'
          '<marti><dest callsign="${e(senderCallsign)}"/></marti>',
    );
  }
}

/// A recipient's answer to a file offer: the `ackresponse` detail of a
/// `b-f-t-a` event.
class FileShareAck {
  FileShareAck(this.ackUid, this.fromUid, this.success, this.reason);
  final String ackUid;
  final String fromUid;
  final bool success;
  final String reason;

  static FileShareAck? fromEvent(CotEvent e) {
    final id = e.attr('ackresponse', 'uid');
    if (id == null || id.isEmpty) return null;
    return FileShareAck(
      id,
      e.attr('ackresponse', 'senderUid') ?? e.uid,
      e.attr('ackresponse', 'success')?.toLowerCase() == 'true',
      e.attr('ackresponse', 'reason') ?? '',
    );
  }
}

/// The body of the upload a TAK Server expects for a package: one form part
/// named `assetfile`. Returns the body and its content type.
(Uint8List, String) packageUploadBody(String fileName, List<int> zip) {
  final boundary = '----rallytak${const Uuid().v4().replaceAll('-', '')}';
  final safe = fileName.replaceAll('"', '_');
  final b = BytesBuilder()
    ..add(utf8.encode('--$boundary\r\n'
        'Content-Disposition: form-data; name="assetfile"; filename="$safe"\r\n'
        'Content-Type: application/x-zip-compressed\r\n\r\n'))
    ..add(zip)
    ..add(utf8.encode('\r\n--$boundary--\r\n'));
  return (b.takeBytes(), 'multipart/form-data; boundary=$boundary');
}
