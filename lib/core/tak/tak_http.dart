import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../app_log.dart';
import '../settings.dart';
import 'tak_connection.dart';

/// A failed call to a TAK Server's HTTPS API, with a message fit to show.
class TakApiException implements Exception {
  TakApiException(this.message, {this.status});
  final String message;
  final int? status;

  @override
  String toString() => message;
}

/// One answer from the server.
class TakResponse {
  TakResponse(this.status, this.bytes);
  final int status;
  final Uint8List bytes;

  String get text => utf8.decode(bytes, allowMalformed: true);

  /// The decoded JSON body, or null when it is empty or not JSON.
  Object? get json {
    try {
      return bytes.isEmpty ? null : jsonDecode(text);
    } catch (_) {
      return null;
    }
  }
}

/// Calls to a TAK Server's HTTPS API (port 8443 by default). It authenticates
/// the way the streaming connection does: the same client certificate and
/// truststore.
class TakHttp {
  static const timeout = Duration(seconds: 30);

  static HttpClient _client(ServerConfig config) => HttpClient()
    ..connectionTimeout = timeout
    // The connection is made here rather than by HttpClient so it gets the
    // server's configured certificates and the same name checking as the
    // streaming connection.
    ..connectionFactory = (uri, _, _) async =>
        ConnectionTask.fromSocket<Socket>(TakConnection.openTls(config, uri.port), () {});

  /// Builds an API address. [path] starts with `/Marti/`.
  static Uri uri(ServerConfig config, String path, [Map<String, dynamic>? query]) => Uri(
      scheme: 'https',
      host: config.host,
      port: config.apiPort,
      path: path,
      queryParameters: query == null || query.isEmpty ? null : query);

  /// Sends one request and returns the answer whatever its status.
  static Future<TakResponse> send(
    ServerConfig config,
    String method,
    Uri uri, {
    List<int>? body,
    String? contentType,
    Map<String, String> headers = const {},
    Duration? within,
  }) async {
    if (!config.tls) throw TakApiException('This needs an encrypted (TLS) server connection');
    final limit = within ?? timeout;
    final client = _client(config);
    try {
      final req = await client.openUrl(method, uri).timeout(limit);
      headers.forEach(req.headers.set);
      if (body != null) {
        req.headers.set(HttpHeaders.contentTypeHeader, contentType ?? 'application/json; charset=utf-8');
        req.contentLength = body.length;
        req.add(body);
      }
      final res = await req.close().timeout(limit);
      final out = BytesBuilder(copy: false);
      await res.forEach(out.add).timeout(limit);
      final bytes = out.takeBytes();
      // A refusal usually says why in its first line.
      final why = res.statusCode >= 400
          ? ': ${utf8.decode(bytes.take(160).toList(), allowMalformed: true).replaceAll(RegExp(r'\s+'), ' ')}'
          : '';
      // What a server that turned the request away wants instead.
      final asks = res.headers.value(HttpHeaders.wwwAuthenticateHeader);
      AppLog.add('api', '$method ${uri.host}:${uri.port}${uri.path} -> ${res.statusCode} '
          '(${bytes.length} bytes)${asks == null ? '' : ' [server asks for: $asks]'}$why');
      return TakResponse(res.statusCode, bytes);
    } on TakApiException {
      rethrow;
    } catch (e) {
      AppLog.add('api', '$method ${uri.host}:${uri.port}${uri.path} failed: ${TakConnection.describeError(e)}');
      throw TakApiException(TakConnection.describeError(e));
    } finally {
      client.close(force: true);
    }
  }

  /// A short reason for a failed call, for showing to the user.
  static String describe(Object e) =>
      e is TakApiException ? e.message : (e is FormatException ? e.message : TakConnection.describeError(e));
}
