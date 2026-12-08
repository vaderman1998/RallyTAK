import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../settings.dart';
import 'tak_connection.dart';

/// One TAK Server channel (the server calls them groups). Each channel has
/// an inbound and an outbound half; like other TAK clients, this app shows
/// the outbound half and switches both together.
class ServerGroup {
  ServerGroup({
    required this.name,
    required this.direction,
    required this.type,
    required this.created,
    required this.bitpos,
    required this.active,
    this.description,
    this.distinguishedName,
  });

  final String name;

  /// `IN` or `OUT`.
  final String direction;
  final String type;

  /// As the server sent it: a `yyyy-MM-dd` date or a number of milliseconds.
  final Object? created;
  final int bitpos;
  bool active;
  final String? description;
  final String? distinguishedName;

  bool get isOut => direction.toUpperCase() == 'OUT';

  static ServerGroup? fromJson(Object? j) {
    if (j is! Map) return null;
    final name = j['name'];
    final direction = j['direction'];
    if (name is! String || name.isEmpty || direction is! String) return null;
    final bitpos = j['bitpos'];
    return ServerGroup(
      name: name,
      direction: direction,
      type: j['type'] as String? ?? 'SYSTEM',
      created: j['created'],
      bitpos: bitpos is int ? bitpos : -1,
      active: j['active'] as bool? ?? true,
      description: j['description'] as String?,
      distinguishedName: j['distinguishedName'] as String?,
    );
  }

  /// Parses the body of `GET /Marti/api/groups/all`.
  static List<ServerGroup> listFromResponse(String body) {
    final Object? j;
    try {
      j = jsonDecode(body);
    } catch (_) {
      throw const FormatException('The server did not send a channel list');
    }
    final data = j is Map ? j['data'] : j;
    if (data is! List) throw const FormatException('The server did not send a channel list');
    return data.map(ServerGroup.fromJson).whereType<ServerGroup>().toList();
  }

  int get _createdMillis {
    final c = created;
    if (c is int) return c;
    if (c is String) return DateTime.tryParse(c)?.millisecondsSinceEpoch ?? int.tryParse(c) ?? 0;
    return 0;
  }

  Map<String, Object?> _toJson(String direction) => {
        'name': name,
        if (distinguishedName != null) 'distinguishedName': distinguishedName,
        'direction': direction,
        'created': _createdMillis,
        'type': type,
        'bitpos': bitpos,
        'active': active,
      };

  /// Body for `PUT /Marti/api/groups/active`: the whole list, each channel's
  /// two halves carrying the same setting.
  static String activeRequestBody(Iterable<ServerGroup> groups) => jsonEncode([
        for (final g in groups.where((g) => g.isOut)) ...[g._toJson('OUT'), g._toJson('IN')],
      ]);
}

/// Talks to the channel part of a TAK Server's HTTPS API. It authenticates
/// the way the streaming connection does: the same client certificate and
/// truststore.
class ServerGroupsClient {
  static const _timeout = Duration(seconds: 20);

  static HttpClient _client(ServerConfig config) => HttpClient()
    ..connectionTimeout = _timeout
    // The connection is made here rather than by HttpClient so it gets the
    // server's configured certificates and the same name checking as the
    // streaming connection.
    ..connectionFactory = (uri, _, _) async =>
        ConnectionTask.fromSocket<Socket>(TakConnection.openTls(config, uri.port), () {});

  static Uri _uri(ServerConfig config, String path, Map<String, String> query) =>
      Uri(scheme: 'https', host: config.host, port: config.apiPort, path: '/Marti/api/groups/$path', queryParameters: query);

  static Future<String> _send(ServerConfig config, String method, Uri uri, {String? body}) async {
    if (!config.tls) throw const FormatException('Channels need an encrypted (TLS) server connection');
    final client = _client(config);
    try {
      final req = await client.openUrl(method, uri).timeout(_timeout);
      if (body != null) {
        req.headers.contentType = ContentType('application', 'json', charset: 'utf-8');
        req.add(utf8.encode(body));
      }
      final res = await req.close().timeout(_timeout);
      final text = await res.transform(utf8.decoder).join().timeout(_timeout);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw FormatException(switch (res.statusCode) {
          401 || 403 => 'The server refused this device\'s certificate for channels',
          404 => 'This server does not offer channels',
          _ => 'The server answered with error ${res.statusCode}',
        });
      }
      return text;
    } finally {
      client.close(force: true);
    }
  }

  /// The channels this device's account belongs to (outbound halves only).
  /// [sendLatestSa] asks the server to send everyone's current position again.
  static Future<List<ServerGroup>> fetch(ServerConfig config, {bool sendLatestSa = false}) async {
    final body = await _send(
        config, 'GET', _uri(config, 'all', {'useCache': 'true', if (sendLatestSa) 'sendLatestSA': 'true'}));
    final all = ServerGroup.listFromResponse(body);
    return all.where((g) => g.isOut && g.bitpos >= 0).toList()..sort((a, b) => a.name.compareTo(b.name));
  }

  /// Tells the server which of [groups] this device wants switched on.
  static Future<void> setActive(ServerConfig config, String clientUid, List<ServerGroup> groups) =>
      _send(config, 'PUT', _uri(config, 'active', {'clientUid': clientUid}), body: ServerGroup.activeRequestBody(groups));

  /// A short reason for a failed call, for showing to the user.
  static String describe(Object e) => e is FormatException ? e.message : TakConnection.describeError(e);
}
