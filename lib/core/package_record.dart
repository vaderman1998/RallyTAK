import 'dart:convert';

/// A data package kept on this device: where it came from and what was in
/// it. The zip itself is a file named after [id].
class PackageRecord {
  PackageRecord({
    required this.id,
    required this.name,
    required this.fileName,
    required this.size,
    required this.sha256,
    required this.origin,
    required this.summary,
    this.from = '',
    DateTime? time,
    Map<String, String>? sentTo,
  })  : time = time ?? DateTime.now(),
        sentTo = sentTo ?? {};

  static const String imported = 'imported';
  static const String received = 'received';
  static const String created = 'created';
  static const String server = 'server';

  final String id;
  final String name;
  final String fileName;
  final int size;
  final String sha256;

  /// One of [imported], [received], [created] or [server].
  final String origin;

  /// Who sent it, for a received package; the server, for one fetched.
  final String from;
  final DateTime time;

  /// What it held, in a line: "3 map items, 1 offline map".
  final String summary;

  /// For each person it was sent to: "sent", "received", or why it failed.
  final Map<String, String> sentTo;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'fileName': fileName,
        'size': size,
        'sha256': sha256,
        'origin': origin,
        'from': from,
        'time': time.toIso8601String(),
        'summary': summary,
        'sentTo': sentTo,
      };

  static PackageRecord fromJson(Map<String, dynamic> j) => PackageRecord(
        id: j['id'] as String,
        name: j['name'] as String? ?? 'Data package',
        fileName: j['fileName'] as String? ?? 'package.zip',
        size: j['size'] as int? ?? 0,
        sha256: j['sha256'] as String? ?? '',
        origin: j['origin'] as String? ?? imported,
        from: j['from'] as String? ?? '',
        time: DateTime.tryParse(j['time'] as String? ?? ''),
        summary: j['summary'] as String? ?? '',
        sentTo: (j['sentTo'] as Map?)?.map((k, v) => MapEntry('$k', '$v')),
      );

  static List<PackageRecord> listFromJson(String raw) {
    try {
      return (jsonDecode(raw) as List).map((e) => fromJson(e as Map<String, dynamic>)).toList();
    } catch (_) {
      return [];
    }
  }

  static String listToJson(List<PackageRecord> list) => jsonEncode(list.map((r) => r.toJson()).toList());
}

/// What importing a package did.
class PackageImport {
  PackageImport(this.name);
  final String name;
  int mapItems = 0;
  int maps = 0;
  int servers = 0;
  int files = 0;

  /// Pictures laid over the map, from KML ground overlays.
  int overlays = 0;
  final List<String> problems = [];
  PackageRecord? record;

  /// Somewhere to look to see what was brought in.
  ({double lat, double lon})? at;

  bool get nothing => mapItems + maps + servers + files + overlays == 0;

  String get summary {
    String n(int count, String one, String many) => '$count ${count == 1 ? one : many}';
    final parts = [
      if (mapItems > 0) n(mapItems, 'map item', 'map items'),
      if (overlays > 0) n(overlays, 'image overlay', 'image overlays'),
      if (maps > 0) n(maps, 'map', 'maps'),
      if (servers > 0) n(servers, 'server connection', 'server connections'),
      if (files > 0) n(files, 'other file', 'other files'),
    ];
    return parts.isEmpty ? 'nothing this app can use' : parts.join(', ');
  }
}
