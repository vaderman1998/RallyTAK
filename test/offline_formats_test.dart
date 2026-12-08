import 'package:flutter_test/flutter_test.dart';
import 'package:tandemtak/core/map/map_source.dart';
import 'package:tandemtak/core/map/offline_formats.dart';

void main() {
  test('an osmdroid key names one tile, and gives its zoom back', () {
    // osmdroid: key = ((z << z) + x << z) + y
    expect(osmdroidKey(0, 0, 0), 0);
    expect(osmdroidKey(1, 1, 0), 6);
    expect(osmdroidKey(3, 5, 2), ((3 << 3) + 5 << 3) + 2);
    for (var z = 0; z <= 22; z++) {
      final last = (1 << z) - 1;
      for (final (x, y) in [(0, 0), (last, last), (last ~/ 2, last ~/ 3)]) {
        expect(osmdroidZoom(osmdroidKey(z, x, y)), z, reason: '$z/$x/$y');
      }
    }
    // Keys grow with zoom, so the smallest and largest in a file bound it.
    expect(osmdroidKey(5, 31, 31) < osmdroidKey(6, 0, 0), isTrue);
  });

  test('a GeoPackage level is placed on the web grid, or refused', () {
    const world = mercatorHalfWorld;
    // The whole world at zoom 3, 256-pixel tiles.
    final whole = geoPackageLevel(minX: -world, maxY: world, pixelSize: 2 * world / 8 / 256, tileSize: 256)!;
    expect((whole.zoom, whole.column, whole.row), (3, 0, 0));
    // A set that starts 5 tiles in and 2 down at zoom 10.
    final span = 2 * world / 1024;
    final part =
        geoPackageLevel(minX: -world + 5 * span, maxY: world - 2 * span, pixelSize: span / 256, tileSize: 256)!;
    expect((part.zoom, part.column, part.row), (10, 5, 2));
    // 512-pixel tiles cover the same ground at the same zoom.
    expect(geoPackageLevel(minX: -world, maxY: world, pixelSize: span / 512, tileSize: 512)!.zoom, 10);
    // Degrees (EPSG:4326), a size between zooms, and a corner off the grid.
    expect(geoPackageLevel(minX: -180, maxY: 90, pixelSize: 0.703125, tileSize: 256), isNull);
    expect(geoPackageLevel(minX: -world, maxY: world, pixelSize: span * 1.3 / 256, tileSize: 256), isNull);
    expect(geoPackageLevel(minX: -world + span / 2, maxY: world, pixelSize: span / 256, tileSize: 256), isNull);
  });

  test('an offline source keeps its layout when saved and loaded', () {
    final s = MapSource(
        id: 'file-x',
        name: 'Area',
        type: MapSourceType.mbtiles,
        filePath: '/maps/area.gpkg',
        fileKind: OfflineKind.geoPackage,
        fileTable: 'imagery',
        grid: {
          10: [0, 5, 2],
          11: [1, 10, 4],
        },
        minZoom: 10,
        maxZoom: 11);
    final back = MapSource.listFromJson(MapSource.listToJson([s])).single;
    expect((back.fileKind, back.fileTable, back.isOffline), ('gpkg', 'imagery', true));
    expect(back.grid[11], [1, 10, 4]);
    expect(back.grid[10], [0, 5, 2]);
    // Sources saved before file kinds existed are MBTiles.
    final old = MapSource.fromJson({'id': 'a', 'name': 'Old', 'type': 'mbtiles', 'filePath': '/m.mbtiles'});
    expect((old.fileKind, old.fileTable), ('mbtiles', 'tiles'));
    expect(old.grid, isEmpty);
  });
}
