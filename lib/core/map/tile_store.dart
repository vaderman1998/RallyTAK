import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'map_source.dart';
import 'offline_formats.dart';

/// Reads tiles from MBTiles files and keeps an on-device cache of every
/// online tile that has been viewed or downloaded, so maps keep working
/// without a connection. Each online source's cache is itself a standard
/// MBTiles file.
class TileStore {
  TileStore._(this._root);

  static const String userAgent = 'RallyTAK/0.11 (TAK client)';

  final Directory _root;
  final Map<String, Future<Database>> _dbs = {};
  final http.Client _http = http.Client();

  static Future<TileStore> open() async {
    final docs = await getApplicationDocumentsDirectory();
    final root = Directory(p.join(docs.path, 'tilecache'));
    await root.create(recursive: true);
    await Directory(p.join(docs.path, 'maps')).create(recursive: true);
    return TileStore._(root);
  }

  /// Folder that imported MBTiles files are copied into.
  static Future<String> mapsDir() async => p.join((await getApplicationDocumentsDirectory()).path, 'maps');

  String _cachePath(MapSource s) => p.join(_root.path, '${s.id}.mbtiles');

  Future<Database> _db(MapSource s) {
    return _dbs.putIfAbsent(s.id, () async {
      if (s.type == MapSourceType.mbtiles) {
        return openDatabase(s.filePath!, readOnly: true, singleInstance: false);
      }
      return openDatabase(
        _cachePath(s),
        version: 1,
        singleInstance: false,
        onCreate: (db, _) async {
          await db.execute('CREATE TABLE metadata (name TEXT PRIMARY KEY, value TEXT)');
          await db.execute('CREATE TABLE tiles (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, '
              'tile_data BLOB, PRIMARY KEY (zoom_level, tile_column, tile_row))');
          await db.insert('metadata', {'name': 'name', 'value': s.name});
          await db.insert('metadata', {'name': 'format', 'value': 'png'});
          await db.insert('metadata', {'name': 'type', 'value': 'baselayer'});
        },
      );
    });
  }

  /// MBTiles rows are numbered from the bottom (TMS).
  static int _tmsRow(int z, int y) => (1 << z) - 1 - y;

  static String _quoted(String table) => '"${table.replaceAll('"', '""')}"';

  /// The query that finds one tile in [s]'s file, or null where the file
  /// has nothing at that zoom.
  static (String, List<Object>)? _lookup(MapSource s, int z, int x, int y) {
    switch (s.fileKind) {
      case OfflineKind.osmdroid:
        return ('SELECT tile AS d FROM tiles WHERE key = ? LIMIT 1', [osmdroidKey(z, x, y)]);
      case OfflineKind.rmaps:
        return ('SELECT image AS d FROM tiles WHERE x = ? AND y = ? AND z = ? LIMIT 1', [x, y, z]);
      case OfflineKind.bigPlanet:
        return ('SELECT image AS d FROM tiles WHERE x = ? AND y = ? AND z = ? LIMIT 1', [x, y, 17 - z]);
      case OfflineKind.geoPackage:
        final g = s.grid[z];
        if (g == null) return null;
        return (
          'SELECT tile_data AS d FROM ${_quoted(s.fileTable)} '
              'WHERE zoom_level = ? AND tile_column = ? AND tile_row = ? LIMIT 1',
          [g[0], x - g[1], y - g[2]]
        );
      default:
        return (
          'SELECT tile_data AS d FROM tiles WHERE zoom_level = ? AND tile_column = ? AND tile_row = ? LIMIT 1',
          [z, x, _tmsRow(z, y)]
        );
    }
  }

  // Tiles fetched but not yet written to the cache file. Writing each one
  // as it arrives makes every other tile wait its turn at the database
  // while the map is being dragged, so they are written together shortly
  // afterwards and served from here until then.
  final Map<String, Map<int, Uint8List>> _unsaved = {};
  final Map<String, MapSource> _unsavedSources = {};
  Timer? _saveTimer;

  static int _tileKey(int z, int x, int y) => (z << 50) | (x << 25) | y;

  void _queueWrite(MapSource s, int z, int x, int y, Uint8List data) {
    (_unsaved[s.id] ??= {})[_tileKey(z, x, y)] = data;
    _unsavedSources[s.id] = s;
    _saveTimer ??= Timer(const Duration(milliseconds: 400), _saveQueued);
  }

  Future<void> _saveQueued() async {
    _saveTimer = null;
    for (final id in _unsaved.keys.toList()) {
      final s = _unsavedSources[id];
      final tiles = Map.of(_unsaved[id] ?? const <int, Uint8List>{});
      if (s == null || tiles.isEmpty) continue;
      try {
        final batch = (await _db(s)).batch();
        tiles.forEach((key, data) {
          final z = key >> 50, x = (key >> 25) & 0x1FFFFFF, y = key & 0x1FFFFFF;
          batch.rawInsert(
              'INSERT OR REPLACE INTO tiles (zoom_level, tile_column, tile_row, tile_data) VALUES (?, ?, ?, ?)',
              [z, x, _tmsRow(z, y), data]);
        });
        await batch.commit(noResult: true);
      } catch (_) {
        // The tiles stay viewable this session; they are fetched again later.
      }
      // Only what was written goes; tiles that arrived meanwhile wait for the next round.
      final left = _unsaved[id];
      if (left != null) {
        tiles.forEach((key, data) {
          if (identical(left[key], data)) left.remove(key);
        });
        if (left.isEmpty) {
          _unsaved.remove(id);
          _unsavedSources.remove(id);
        }
      }
    }
    if (_unsaved.isNotEmpty) _saveTimer ??= Timer(const Duration(milliseconds: 400), _saveQueued);
  }

  Future<Uint8List?> read(MapSource s, int z, int x, int y) async {
    final waiting = _unsaved[s.id]?[_tileKey(z, x, y)];
    if (waiting != null) return waiting;
    try {
      final q = _lookup(s, z, x, y);
      if (q == null) return null;
      final db = await _db(s);
      final rows = await db.rawQuery(q.$1, q.$2);
      if (rows.isEmpty) return null;
      return rows.first['d'] as Uint8List?;
    } catch (_) {
      return null;
    }
  }

  Future<bool> has(MapSource s, int z, int x, int y) async {
    if (_unsaved[s.id]?.containsKey(_tileKey(z, x, y)) ?? false) return true;
    try {
      final db = await _db(s);
      final rows = await db.rawQuery(
          'SELECT 1 FROM tiles WHERE zoom_level = ? AND tile_column = ? AND tile_row = ? LIMIT 1',
          [z, x, _tmsRow(z, y)]);
      return rows.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Returns the tile from local storage, falling back to the network for
  /// online sources (and caching what it fetches). Null when unavailable.
  Future<Uint8List?> fetch(MapSource s, int z, int x, int y, {bool cacheOnly = false}) async {
    final local = await read(s, z, x, y);
    if (local != null || s.isOffline || cacheOnly) return local;
    return download(s, z, x, y);
  }

  /// Fetches one tile from the network into the cache.
  Future<Uint8List?> download(MapSource s, int z, int x, int y) async {
    try {
      final res = await _http.get(Uri.parse(s.tileUrl(z, x, y)), headers: {'User-Agent': userAgent}).timeout(
          const Duration(seconds: 20));
      if (res.statusCode != 200 || res.bodyBytes.isEmpty) return null;
      final type = res.headers['content-type'] ?? '';
      // WMS servers report errors as XML with a 200 status.
      if (type.contains('xml') || type.contains('html') || type.contains('json')) return null;
      _queueWrite(s, z, x, y, res.bodyBytes);
      return res.bodyBytes;
    } catch (_) {
      return null;
    }
  }

  /// Number of tiles and bytes held for [s].
  Future<(int, int)> stats(MapSource s) async {
    try {
      final db = await _db(s);
      final count =
          Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM ${_quoted(s.isOffline ? s.fileTable : 'tiles')}')) ??
              0;
      final path = s.type == MapSourceType.mbtiles ? s.filePath! : _cachePath(s);
      final size = await File(path).exists() ? await File(path).length() : 0;
      return (count, size);
    } catch (_) {
      return (0, 0);
    }
  }

  Future<void> close(MapSource s) async {
    _unsaved.remove(s.id);
    _unsavedSources.remove(s.id);
    final db = _dbs.remove(s.id);
    if (db != null) await (await db).close();
  }

  /// Deletes every cached tile for an online source.
  Future<void> clearCache(MapSource s) async {
    if (s.isOffline) return;
    await close(s);
    final f = File(_cachePath(s));
    if (await f.exists()) await f.delete();
  }

  static String _fileId(String path, [String extra = '']) {
    final file = p.basenameWithoutExtension(path);
    return 'file-${file.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-')}-'
        '${'$path$extra'.hashCode.toUnsigned(20).toRadixString(16)}';
  }

  /// Works out what kind of offline map file [path] is and builds a source
  /// for each tile set in it: MBTiles, osmdroid or RMaps/OsmAnd SQLite (as
  /// ATAK and MOBAC write them), or GeoPackage. Throws [FormatException]
  /// with a readable message when it is none of those.
  static Future<List<MapSource>> describeFile(String path) async {
    Database db;
    try {
      db = await openDatabase(path, readOnly: true, singleInstance: false);
    } catch (_) {
      throw const FormatException('Not a map file this app can read');
    }
    final String kind;
    try {
      final tables = {
        for (final r in await db.rawQuery("SELECT name FROM sqlite_master WHERE type IN ('table', 'view')"))
          '${r['name']}'.toLowerCase(),
      };
      if (tables.contains('gpkg_contents')) {
        return await _describeGeoPackage(db, path);
      }
      if (!tables.contains('tiles')) throw const FormatException('This file has no map tiles in it');
      final columns = {for (final r in await db.rawQuery('PRAGMA table_info(tiles)')) '${r['name']}'.toLowerCase()};
      if (columns.containsAll(['zoom_level', 'tile_column', 'tile_row', 'tile_data'])) {
        kind = OfflineKind.mbtiles;
      } else if (columns.containsAll(['key', 'tile'])) {
        return [await _describeOsmdroid(db, path)];
      } else if (columns.containsAll(['x', 'y', 'z', 'image'])) {
        return [await _describeRmaps(db, path, tables.contains('info'))];
      } else {
        throw const FormatException('The tiles in this file are laid out in a way this app does not know');
      }
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('Not a map file this app can read');
    } finally {
      await db.close();
    }
    assert(kind == OfflineKind.mbtiles);
    return [await describeMbtiles(path)];
  }

  static Future<MapSource> _describeOsmdroid(Database db, String path) async {
    final range = await db.rawQuery('SELECT MIN(key) AS lo, MAX(key) AS hi FROM tiles');
    final lo = range.first['lo'] as int?, hi = range.first['hi'] as int?;
    final minZ = lo == null ? null : osmdroidZoom(lo), maxZ = hi == null ? null : osmdroidZoom(hi);
    if (minZ == null || maxZ == null) throw const FormatException('This map file contains no tiles');
    return MapSource(
      id: _fileId(path),
      name: p.basenameWithoutExtension(path),
      type: MapSourceType.mbtiles,
      filePath: path,
      fileKind: OfflineKind.osmdroid,
      minZoom: minZ,
      maxZoom: maxZ,
    );
  }

  static Future<MapSource> _describeRmaps(Database db, String path, bool hasInfo) async {
    // OsmAnd says which numbering it used; RMaps and MOBAC always store
    // 17 minus the zoom.
    var inverted = true;
    if (hasInfo) {
      final info = {for (final r in await db.rawQuery('PRAGMA table_info(info)')) '${r['name']}'.toLowerCase()};
      if (info.contains('tilenumbering')) {
        final rows = await db.rawQuery('SELECT tilenumbering FROM info LIMIT 1');
        inverted = rows.isEmpty || '${rows.first['tilenumbering']}'.toLowerCase() == 'bigplanet';
      }
    }
    final range = await db.rawQuery('SELECT MIN(z) AS lo, MAX(z) AS hi FROM tiles');
    final lo = range.first['lo'] as int?, hi = range.first['hi'] as int?;
    if (lo == null || hi == null) throw const FormatException('This map file contains no tiles');
    return MapSource(
      id: _fileId(path),
      name: p.basenameWithoutExtension(path),
      type: MapSourceType.mbtiles,
      filePath: path,
      fileKind: inverted ? OfflineKind.bigPlanet : OfflineKind.rmaps,
      minZoom: (inverted ? 17 - hi : lo).clamp(0, 24),
      maxZoom: (inverted ? 17 - lo : hi).clamp(0, 24),
    );
  }

  static Future<List<MapSource>> _describeGeoPackage(Database db, String path) async {
    double? number(Object? v) => v is num ? v.toDouble() : double.tryParse('$v');
    final sets = await db.rawQuery("SELECT table_name, identifier FROM gpkg_contents WHERE data_type = 'tiles'");
    if (sets.isEmpty) {
      throw const FormatException('This GeoPackage holds no map tiles (it may hold only shapes)');
    }
    final out = <MapSource>[];
    for (final set in sets) {
      final table = '${set['table_name']}';
      final frame = await db.rawQuery('SELECT min_x, max_y FROM gpkg_tile_matrix_set WHERE table_name = ?', [table]);
      if (frame.isEmpty) continue;
      final minX = number(frame.first['min_x']), maxY = number(frame.first['max_y']);
      if (minX == null || maxY == null) continue;
      final grid = <int, List<int>>{};
      for (final level in await db.rawQuery(
          'SELECT zoom_level, tile_width, pixel_x_size FROM gpkg_tile_matrix WHERE table_name = ?', [table])) {
        final pixel = number(level['pixel_x_size']);
        final size = level['tile_width'] as int?;
        final own = level['zoom_level'] as int?;
        if (pixel == null || size == null || own == null) continue;
        final at = geoPackageLevel(minX: minX, maxY: maxY, pixelSize: pixel, tileSize: size);
        if (at != null) grid[at.zoom] = [own, at.column, at.row];
      }
      if (grid.isEmpty) continue;
      final zooms = grid.keys.toList()..sort();
      final label = '${set['identifier'] ?? ''}'.trim();
      final file = p.basenameWithoutExtension(path);
      out.add(MapSource(
        id: _fileId(path, table),
        name: sets.length == 1 ? file : '$file / ${label.isEmpty ? table : label}',
        type: MapSourceType.mbtiles,
        filePath: path,
        fileKind: OfflineKind.geoPackage,
        fileTable: table,
        grid: grid,
        minZoom: zooms.first,
        maxZoom: zooms.last,
      ));
    }
    if (out.isEmpty) {
      throw const FormatException(
          'The tiles in this GeoPackage are not on the standard web map grid, so they cannot be shown');
    }
    return out;
  }

  /// Reads the metadata table of an MBTiles file and builds a source for it.
  /// Throws [FormatException] when the file is not a raster MBTiles file.
  static Future<MapSource> describeMbtiles(String path) async {
    Database db;
    try {
      db = await openDatabase(path, readOnly: true, singleInstance: false);
    } catch (_) {
      throw const FormatException('Not an MBTiles file');
    }
    try {
      final meta = <String, String>{};
      try {
        for (final row in await db.rawQuery('SELECT name, value FROM metadata')) {
          meta['${row['name']}'] = '${row['value']}';
        }
      } catch (_) {}
      final format = (meta['format'] ?? '').toLowerCase();
      if (format == 'pbf' || format == 'mvt') {
        throw const FormatException('Vector MBTiles are not supported; use a raster (PNG/JPEG) MBTiles file');
      }
      final List<Map<String, Object?>> range;
      try {
        range = await db.rawQuery('SELECT MIN(zoom_level) AS lo, MAX(zoom_level) AS hi FROM tiles');
      } catch (_) {
        throw const FormatException('Not an MBTiles file (no tiles table)');
      }
      final lo = range.first['lo'] as int?;
      final hi = range.first['hi'] as int?;
      if (lo == null || hi == null) throw const FormatException('This MBTiles file contains no tiles');
      final bounds = (meta['bounds'] ?? '').split(',').map((v) => double.tryParse(v.trim())).toList();
      final file = p.basenameWithoutExtension(path);
      return MapSource(
        id: 'mbtiles-${file.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-')}-${path.hashCode.toUnsigned(20).toRadixString(16)}',
        name: (meta['name'] ?? '').isNotEmpty ? meta['name']! : file,
        type: MapSourceType.mbtiles,
        filePath: path,
        minZoom: int.tryParse(meta['minzoom'] ?? '') ?? lo,
        maxZoom: int.tryParse(meta['maxzoom'] ?? '') ?? hi,
        attribution: meta['attribution'] ?? '',
        bounds: bounds.length == 4 && !bounds.contains(null) ? bounds.cast<double>() : null,
      );
    } finally {
      await db.close();
    }
  }

  // ---- region download ----------------------------------------------------

  static int lonToX(double lon, int z) => (((lon + 180) / 360) * (1 << z)).floor().clamp(0, (1 << z) - 1);

  static int latToY(double lat, int z) {
    final r = lat.clamp(-85.0511, 85.0511) * math.pi / 180;
    return ((1 - math.log(math.tan(r) + 1 / math.cos(r)) / math.pi) / 2 * (1 << z)).floor().clamp(0, (1 << z) - 1);
  }

  /// How many tiles cover the box across the zoom range.
  static int countTiles(double west, double south, double east, double north, int minZ, int maxZ) {
    var total = 0;
    for (var z = minZ; z <= maxZ; z++) {
      final w = lonToX(west, z), e = lonToX(east, z);
      final n = latToY(north, z), s = latToY(south, z);
      total += (e - w + 1) * (s - n + 1);
    }
    return total;
  }

  /// Downloads every tile of an online source inside the box, yielding
  /// progress as it goes. Tiles already held are skipped. Set
  /// [cancel].value to true to stop.
  Stream<DownloadProgress> downloadRegion(
    MapSource s, {
    required double west,
    required double south,
    required double east,
    required double north,
    required int minZ,
    required int maxZ,
    required ValueNotifier<bool> cancel,
  }) async* {
    final total = countTiles(west, south, east, north, minZ, maxZ);
    var done = 0, failed = 0;
    final pending = <Future<void>>[];
    Future<void> one(int z, int x, int y) async {
      if (!await has(s, z, x, y)) {
        if (await download(s, z, x, y) == null) failed++;
      }
      done++;
    }

    for (var z = minZ; z <= maxZ; z++) {
      final w = lonToX(west, z), e = lonToX(east, z);
      final n = latToY(north, z), so = latToY(south, z);
      for (var x = w; x <= e; x++) {
        for (var y = n; y <= so; y++) {
          if (cancel.value) {
            await Future.wait(pending);
            yield DownloadProgress(done, total, failed, finished: true, cancelled: true);
            return;
          }
          pending.add(one(z, x, y));
          if (pending.length >= 4) {
            await Future.wait(pending);
            pending.clear();
            yield DownloadProgress(done, total, failed);
          }
        }
      }
    }
    await Future.wait(pending);
    yield DownloadProgress(done, total, failed, finished: true);
  }
}

class DownloadProgress {
  DownloadProgress(this.done, this.total, this.failed, {this.finished = false, this.cancelled = false});
  final int done;
  final int total;
  final int failed;
  final bool finished;
  final bool cancelled;
}

/// flutter_map tile provider backed by [TileStore].
class StoreTileProvider extends TileProvider {
  StoreTileProvider(this.source, this.store);

  final MapSource source;
  final TileStore store;

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) =>
      StoreTileImage(source, store, coordinates.z, coordinates.x, coordinates.y);
}

class StoreTileImage extends ImageProvider<StoreTileImage> {
  const StoreTileImage(this.source, this.store, this.z, this.x, this.y);

  final MapSource source;
  final TileStore store;
  final int z;
  final int x;
  final int y;

  // 1x1 transparent PNG, shown where an offline file has no coverage.
  static final Uint8List _blank = Uint8List.fromList(const [
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, //
    0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, //
    0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00, //
    0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, //
    0x42, 0x60, 0x82,
  ]);

  @override
  Future<StoreTileImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(StoreTileImage key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(codec: _load(decode), scale: 1);

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    final max = 1 << z;
    final wx = ((x % max) + max) % max; // wrap across the antimeridian
    var bytes = (y < 0 || y >= max) ? null : await store.fetch(source, z, wx, y);
    if (bytes == null) {
      if (!source.isOffline) throw StateError('Tile $z/$x/$y unavailable');
      bytes = _blank;
    }
    return decode(await ui.ImmutableBuffer.fromUint8List(bytes));
  }

  @override
  bool operator ==(Object other) =>
      other is StoreTileImage && other.source.id == source.id && other.z == z && other.x == x && other.y == y;

  @override
  int get hashCode => Object.hash(source.id, z, x, y);
}
