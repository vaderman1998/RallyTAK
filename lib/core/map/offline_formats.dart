import 'dart:math' as math;

/// How an offline map file lays out its tiles. All are SQLite files.
class OfflineKind {
  /// MBTiles: `tiles(zoom_level, tile_column, tile_row, tile_data)`, rows
  /// numbered from the bottom.
  static const String mbtiles = 'mbtiles';

  /// osmdroid, as ATAK and MOBAC write it: `tiles(key, provider, tile)`.
  static const String osmdroid = 'osmdroid';

  /// RMaps / OsmAnd with plain zoom numbers: `tiles(x, y, z, s, image)`.
  static const String rmaps = 'rmaps';

  /// The same table with zoom stored as 17 minus the zoom ("BigPlanet").
  static const String bigPlanet = 'bigplanet';

  /// GeoPackage: one table per tile set, described by `gpkg_tile_matrix`.
  static const String geoPackage = 'gpkg';
}

/// Half the width of the Web Mercator world, in metres.
const double mercatorHalfWorld = 20037508.342789244;

/// The single number an osmdroid file files a tile under.
int osmdroidKey(int z, int x, int y) => (((z << z) + x) << z) + y;

/// The zoom level an osmdroid key belongs to, or null if it is not one.
int? osmdroidZoom(int key) {
  for (var z = 0; z < 30; z++) {
    if (key >> (2 * z) == z) return z;
  }
  return null;
}

/// Where one level of a GeoPackage tile set sits on the usual web map grid:
/// the web zoom it matches, and how far its first column and row are from
/// the grid's. Null when the level does not line up with that grid, as with
/// tiles in another projection.
({int zoom, int column, int row})? geoPackageLevel({
  required double minX,
  required double maxY,
  required double pixelSize,
  required int tileSize,
}) {
  final span = pixelSize * tileSize;
  if (!(span > 0) || !minX.isFinite || !maxY.isFinite) return null;
  final exact = math.log(2 * mercatorHalfWorld / span) / math.ln2;
  final zoom = exact.round();
  if (zoom < 0 || zoom > 24 || (exact - zoom).abs() > 0.02) return null;
  final column = (minX + mercatorHalfWorld) / span;
  final row = (mercatorHalfWorld - maxY) / span;
  // The corner must fall on a tile boundary.
  if ((column - column.round()).abs() > 0.02 || (row - row.round()).abs() > 0.02) return null;
  return (zoom: zoom, column: column.round(), row: row.round());
}
