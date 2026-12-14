import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../settings.dart';
import 'data_package.dart';
import 'tak_http.dart';

/// A data package held on a TAK Server for anyone there to fetch.
class ServerPackage {
  ServerPackage({required this.name, required this.hash, this.size = 0, this.user = '', this.time});
  final String name;

  /// SHA-256 of the file, which is also how the server finds it.
  final String hash;
  final int size;

  /// Who put it there.
  final String user;
  final DateTime? time;

  static ServerPackage? fromJson(Object? j) {
    if (j is! Map) return null;
    String? s(String key) {
      final v = j[key];
      return v == null || '$v'.isEmpty ? null : '$v';
    }

    final hash = s('Hash');
    if (hash == null) return null;
    return ServerPackage(
      name: s('Name') ?? s('UID') ?? 'Package',
      hash: hash.toLowerCase(),
      size: int.tryParse(s('Size') ?? '') ?? 0,
      user: s('SubmissionUser') ?? '',
      time: DateTime.tryParse(s('SubmissionDateTime') ?? ''),
    );
  }

  /// Reads the server's answer to a package search.
  static List<ServerPackage> listFromResponse(Object? j) {
    final results = j is Map ? j['results'] : null;
    final out = <String, ServerPackage>{};
    for (final r in results is List ? results : const []) {
      final p = fromJson(r);
      if (p != null) out.putIfAbsent(p.hash, () => p);
    }
    return out.values.toList()
      ..sort((a, b) => (b.time ?? DateTime(0)).compareTo(a.time ?? DateTime(0)));
  }
}

/// Moving data packages through a TAK Server, and fetching ones offered by
/// contacts.
class PackageClient {
  static const _long = Duration(minutes: 5);

  /// The packages posted on the server for everyone, newest first.
  static Future<List<ServerPackage>> list(ServerConfig c) async {
    final res = await TakHttp.send(
        c, 'GET', TakHttp.uri(c, '/Marti/sync/search', {'keywords': 'missionpackage', 'tool': 'public'}));
    if (res.status != 200) {
      throw TakApiException(
          res.status == 401 || res.status == 403
              ? 'The server did not allow listing its packages'
              : 'The server could not list its packages (error ${res.status})',
          status: res.status);
    }
    return ServerPackage.listFromResponse(res.json);
  }

  /// Fetches a package the server holds, by its hash.
  static Future<Uint8List> fetch(ServerConfig c, String hash) async {
    final res =
        await TakHttp.send(c, 'GET', TakHttp.uri(c, '/Marti/sync/content', {'hash': hash}), within: _long);
    if (res.status != 200) {
      throw TakApiException('The server did not hand over the package (error ${res.status})', status: res.status);
    }
    return res.bytes;
  }

  /// Puts [zip] on the server, unless it is already there, and returns the
  /// address recipients download it from.
  /// With [public] it is posted for everyone on the server to find; without,
  /// it is only for the people it is then offered to.
  static Future<String> upload(ServerConfig c, String fileName, Uint8List zip, String creatorUid,
      {bool public = false}) async {
    final hash = DataPackage.sha256Of(zip);
    String? url;
    // The server may already hold this exact file.
    final have = await TakHttp.send(c, 'GET', TakHttp.uri(c, '/Marti/sync/missionquery', {'hash': hash}));
    if (have.status == 200) {
      url = have.text.trim();
    } else if (have.status == 401 || have.status == 403) {
      throw TakApiException(
          'The server did not accept this device for data packages (error ${have.status}). '
          'Its admin may need to allow them for your account',
          status: have.status);
    } else if (have.status != 404) {
      throw TakApiException('The server could not be asked about the package (error ${have.status})',
          status: have.status);
    }
    if (url == null || url.isEmpty) {
      final (body, type) = packageUploadBody(fileName, zip);
      final res = await TakHttp.send(
          c,
          'POST',
          TakHttp.uri(c, '/Marti/sync/missionupload', {'hash': hash, 'filename': fileName, 'creatorUid': creatorUid}),
          body: body,
          contentType: type,
          within: _long);
      if (res.status != 200) {
        throw TakApiException(
            res.status == 401 || res.status == 403
                ? 'The server did not allow the upload'
                : 'The server refused the package (error ${res.status})',
            status: res.status);
      }
      url = res.text.trim();
    }
    if (!url.contains('://')) {
      // An answer that is not an address: fall back to where such files live.
      url = TakHttp.uri(c, '/Marti/sync/content', {'hash': hash}).toString();
    }
    // Says whether it is for everyone or for named people.
    try {
      final res = await TakHttp.send(c, 'PUT', TakHttp.uri(c, '/Marti/api/sync/metadata/$hash/tool'),
          body: (public ? 'public' : 'private').codeUnits, contentType: 'text/plain');
      if (public && res.status != 200) {
        throw TakApiException('The package was uploaded but the server would not list it (error ${res.status})');
      }
    } on TakApiException {
      // A package for named people is still delivered without this.
      if (public) rethrow;
    }
    return url;
  }

  /// Fetches the file a contact offered. [via] is the server the offer came
  /// through, whose certificates a server download needs.
  static Future<Uint8List> download(FileShare share, {ServerConfig? via, required String receiverCallsign}) async {
    final given = Uri.parse(share.url);
    final query = {...given.queryParameters, 'receiver': receiverCallsign};
    if (share.onServer && via != null && via.tls) {
      // The server names itself by an address that may not be the one this
      // device reaches it on; the connection settings decide that.
      final port = given.scheme == 'https' && given.hasPort ? given.port : via.apiPort;
      final uri = Uri(scheme: 'https', host: via.host, port: port, path: given.path, queryParameters: query);
      final res = await TakHttp.send(via, 'GET', uri, within: _long);
      if (res.status == 200) return res.bytes;
      if (given.scheme == 'https') throw TakApiException('The server did not hand over the file (error ${res.status})');
    }
    // A plain address, or a file held on the sender's own device. A sender
    // that names a secure port is fetched from there.
    var uri = given.replace(queryParameters: query);
    if (share.peerHosted && share.httpsPort != null && uri.scheme == 'http') {
      uri = uri.replace(scheme: 'https', port: share.httpsPort);
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 30);
    // Devices sharing directly present certificates they made themselves.
    if (share.peerHosted) client.badCertificateCallback = (_, _, _) => true;
    try {
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 30));
      final res = await req.close().timeout(_long);
      if (res.statusCode != 200) throw TakApiException('The file could not be fetched (error ${res.statusCode})');
      final out = BytesBuilder(copy: false);
      await res.forEach(out.add).timeout(_long);
      return out.takeBytes();
    } on TakApiException {
      rethrow;
    } catch (e) {
      throw TakApiException(TakHttp.describe(e));
    } finally {
      client.close(force: true);
    }
  }
}
