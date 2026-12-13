import 'dart:convert';
import 'dart:math' as math;

import 'package:xml/xml.dart';

import 'offline_formats.dart';

enum MapSourceType { xyz, wms, mbtiles }

/// A raster map layer: an online tile server (XYZ / TMS / quadkey), a WMS
/// server, or an offline map file (the `mbtiles` type, whatever the file's
/// own layout: see [fileKind]).
class MapSource {
  MapSource({
    required this.id,
    required this.name,
    required this.type,
    this.url = '',
    this.minZoom = 0,
    this.maxZoom = 19,
    this.invertY = false,
    this.serverParts = const [],
    this.wmsLayers = '',
    this.wmsStyles = '',
    this.wmsVersion = '1.1.1',
    this.wmsFormat = 'image/png',
    this.wmsExtra = '',
    this.filePath,
    this.fileKind = OfflineKind.mbtiles,
    this.fileTable = 'tiles',
    this.grid = const {},
    this.attribution = '',
    this.builtIn = false,
    this.bounds,
  });

  final String id;
  String name;
  final MapSourceType type;

  /// Tile URL template (xyz) or service base URL (wms). Tokens accepted:
  /// `{z}` `{x}` `{y}` `{q}` `{s}` and ATAK's `{$z}` `{$x}` `{$y}` `{$q}`
  /// `{$serverpart}`.
  final String url;
  final int minZoom;
  final int maxZoom;

  /// TMS row numbering (origin at the bottom).
  final bool invertY;
  final List<String> serverParts;

  final String wmsLayers;
  final String wmsStyles;
  final String wmsVersion;
  final String wmsFormat;
  final String wmsExtra;

  /// Absolute path of the offline map file.
  final String? filePath;

  /// How that file lays out its tiles; one of [OfflineKind].
  final String fileKind;

  /// The table the tiles are in. A GeoPackage can hold several tile sets.
  final String fileTable;

  /// For a GeoPackage: web zoom to the file's own zoom level, then how far
  /// its first column and row sit from the web grid's.
  final Map<int, List<int>> grid;
  final String attribution;
  final bool builtIn;

  /// West, south, east, north in degrees, when known.
  final List<double>? bounds;

  bool get isOffline => type == MapSourceType.mbtiles;

  static const double _originShift = 20037508.342789244;

  /// URL for one tile, in standard XYZ addressing (y from the top).
  String tileUrl(int z, int x, int y) {
    if (type == MapSourceType.wms) {
      final n = math.pow(2, z);
      final span = 2 * _originShift / n;
      final west = -_originShift + x * span;
      final east = west + span;
      final north = _originShift - y * span;
      final south = north - span;
      final is13 = wmsVersion.startsWith('1.3');
      final b = StringBuffer(url);
      if (!url.contains('?')) {
        b.write('?');
      } else if (!url.endsWith('?') && !url.endsWith('&')) {
        b.write('&');
      }
      b
        ..write('service=WMS&request=GetMap')
        ..write('&layers=${Uri.encodeQueryComponent(wmsLayers)}')
        ..write('&styles=${Uri.encodeQueryComponent(wmsStyles)}')
        ..write('&${is13 ? 'crs' : 'srs'}=EPSG:3857')
        ..write('&format=${Uri.encodeQueryComponent(wmsFormat)}')
        ..write('&width=256&height=256&version=$wmsVersion');
      if (wmsExtra.isNotEmpty) b.write(wmsExtra.startsWith('&') ? wmsExtra : '&$wmsExtra');
      b.write('&bbox=$west,$south,$east,$north');
      return b.toString();
    }
    final row = invertY ? (1 << z) - 1 - y : y;
    final part = serverParts.isEmpty ? '' : serverParts[(x + y) % serverParts.length];
    String quadkey() {
      final q = StringBuffer();
      for (var i = z; i > 0; i--) {
        final mask = 1 << (i - 1);
        q.write((x & mask != 0 ? 1 : 0) + (y & mask != 0 ? 2 : 0));
      }
      return q.toString();
    }

    return url.replaceAllMapped(RegExp(r'\{\$?(\w+)\}'), (m) {
      switch (m.group(1)!.toLowerCase()) {
        case 'z':
          return '$z';
        case 'x':
          return '$x';
        case 'y':
          return '$row';
        case 'q':
          return quadkey();
        case 's':
        case 'serverpart':
          return part;
      }
      return m.group(0)!;
    });
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'type': type.name,
        'url': url,
        'minZoom': minZoom,
        'maxZoom': maxZoom,
        'invertY': invertY,
        'serverParts': serverParts,
        'wmsLayers': wmsLayers,
        'wmsStyles': wmsStyles,
        'wmsVersion': wmsVersion,
        'wmsFormat': wmsFormat,
        'wmsExtra': wmsExtra,
        'filePath': filePath,
        'fileKind': fileKind,
        'fileTable': fileTable,
        'grid': {for (final e in grid.entries) '${e.key}': e.value},
        'attribution': attribution,
        'bounds': bounds,
      };

  factory MapSource.fromJson(Map<String, dynamic> j) => MapSource(
        id: j['id'] as String,
        name: j['name'] as String? ?? 'Map',
        type: MapSourceType.values.firstWhere((t) => t.name == j['type'], orElse: () => MapSourceType.xyz),
        url: j['url'] as String? ?? '',
        minZoom: j['minZoom'] as int? ?? 0,
        maxZoom: j['maxZoom'] as int? ?? 19,
        invertY: j['invertY'] as bool? ?? false,
        serverParts: (j['serverParts'] as List?)?.cast<String>() ?? const [],
        wmsLayers: j['wmsLayers'] as String? ?? '',
        wmsStyles: j['wmsStyles'] as String? ?? '',
        wmsVersion: j['wmsVersion'] as String? ?? '1.1.1',
        wmsFormat: j['wmsFormat'] as String? ?? 'image/png',
        wmsExtra: j['wmsExtra'] as String? ?? '',
        filePath: j['filePath'] as String?,
        fileKind: j['fileKind'] as String? ?? OfflineKind.mbtiles,
        fileTable: j['fileTable'] as String? ?? 'tiles',
        grid: {
          for (final e in (j['grid'] as Map<String, dynamic>? ?? const {}).entries)
            int.parse(e.key): (e.value as List).cast<int>(),
        },
        attribution: j['attribution'] as String? ?? '',
        bounds: (j['bounds'] as List?)?.map((e) => (e as num).toDouble()).toList(),
      );

  static List<MapSource> listFromJson(String raw) {
    try {
      return (jsonDecode(raw) as List).map((e) => MapSource.fromJson(e as Map<String, dynamic>)).toList();
    } catch (_) {
      return [];
    }
  }

  /// The same source reading its tiles from [path].
  MapSource withFilePath(String path) => MapSource.fromJson({...toJson(), 'filePath': path});

  static String listToJson(List<MapSource> list) => jsonEncode(list.map((e) => e.toJson()).toList());

  static String _slug(String name) =>
      'user-${name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-')}-${name.hashCode.toUnsigned(20).toRadixString(16)}';

  /// Builds a source from a plain tile URL typed by the user.
  factory MapSource.fromUrl(String name, String url, {int maxZoom = 19, bool tms = false}) => MapSource(
        id: _slug('$name$url'),
        name: name,
        type: MapSourceType.xyz,
        url: url.trim(),
        maxZoom: maxZoom,
        invertY: tms,
        serverParts: url.contains('{s}') ? const ['a', 'b', 'c'] : const [],
      );

  /// Parses ATAK / MOBAC map source XML (`customMapSource`,
  /// `customWmsMapSource`, `customMultiLayerMapSource`). Multi-layer files
  /// yield one source per layer. Throws [FormatException] with a readable
  /// message when the file is not a usable map source.
  static List<MapSource> parseAtakXml(String xml) {
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(xml);
    } catch (_) {
      throw const FormatException('Not a valid XML file');
    }
    final out = <MapSource>[];
    void visit(XmlElement el, String? parentName) {
      String? text(String name) {
        final v = el.getElement(name)?.innerText.trim();
        return v == null || v.isEmpty ? null : v;
      }

      switch (el.name.local) {
        case 'customMultiLayerMapSource':
          final name = text('name');
          for (final layer in el.getElement('layers')?.childElements ?? const <XmlElement>[]) {
            visit(layer, name);
          }
        case 'customMapSource':
          final name = text('name');
          final url = text('url');
          if (name == null || url == null) throw const FormatException('Map source is missing <name> or <url>');
          final display = parentName == null ? name : '$parentName / $name';
          out.add(MapSource(
            id: _slug('$display$url'),
            name: display,
            type: MapSourceType.xyz,
            url: url,
            minZoom: int.tryParse(text('minZoom') ?? '') ?? 0,
            maxZoom: int.tryParse(text('maxZoom') ?? '') ?? 19,
            invertY: text('invertYCoordinate')?.toLowerCase() == 'true',
            serverParts: (text('serverParts') ?? '').split(RegExp(r'\s+')).where((s) => s.isNotEmpty).toList(),
          ));
        case 'customWmsMapSource':
          final name = text('name');
          final url = text('url');
          final layers = text('layers');
          if (name == null || url == null || layers == null) {
            throw const FormatException('WMS source is missing <name>, <url> or <layers>');
          }
          final tileType = (text('tileType') ?? 'png').toLowerCase();
          final display = parentName == null ? name : '$parentName / $name';
          final minZoom = int.tryParse(text('minZoom') ?? '') ?? 0;
          out.add(MapSource(
            id: _slug('$display$url$layers'),
            name: display,
            type: MapSourceType.wms,
            url: url,
            minZoom: minZoom < 0 ? 0 : minZoom,
            maxZoom: int.tryParse(text('maxZoom') ?? '') ?? 19,
            wmsLayers: layers,
            wmsStyles: text('styles') ?? '',
            wmsVersion: text('version') ?? '1.1.1',
            wmsFormat: tileType.contains('/') ? tileType : 'image/${tileType == 'jpg' ? 'jpeg' : tileType}',
            wmsExtra: text('additionalparameters') ?? text('aditionalparameters') ?? '',
          ));
      }
    }

    visit(doc.rootElement, null);
    if (out.isEmpty) throw const FormatException('No map source found in this file');
    return out;
  }
}

/// Sources that ship with the app. All are free to use without an API key.
final List<MapSource> builtInMapSources = [
  MapSource(
    id: 'osm',
    name: 'OpenStreetMap',
    type: MapSourceType.xyz,
    url: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
    maxZoom: 19,
    attribution: '© OpenStreetMap contributors',
    builtIn: true,
  ),
  MapSource(
    id: 'opentopo',
    name: 'OpenTopoMap',
    type: MapSourceType.xyz,
    url: 'https://{s}.tile.opentopomap.org/{z}/{x}/{y}.png',
    serverParts: const ['a', 'b', 'c'],
    maxZoom: 17,
    attribution: '© OpenStreetMap contributors, SRTM | © OpenTopoMap (CC-BY-SA)',
    builtIn: true,
  ),
  MapSource(
    id: 'esri-imagery',
    name: 'Esri World Imagery',
    type: MapSourceType.xyz,
    url: 'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}',
    maxZoom: 19,
    attribution: 'Esri, Maxar, Earthstar Geographics',
    builtIn: true,
  ),
  MapSource(
    id: 'usgs-topo',
    name: 'USGS Topo (US)',
    type: MapSourceType.xyz,
    url: 'https://basemap.nationalmap.gov/arcgis/rest/services/USGSTopo/MapServer/tile/{z}/{y}/{x}',
    maxZoom: 16,
    attribution: 'USGS The National Map',
    builtIn: true,
  ),
  MapSource(
    id: 'usgs-imagery',
    name: 'USGS Imagery (US)',
    type: MapSourceType.xyz,
    url: 'https://basemap.nationalmap.gov/arcgis/rest/services/USGSImageryOnly/MapServer/tile/{z}/{y}/{x}',
    maxZoom: 16,
    attribution: 'USGS The National Map',
    builtIn: true,
  ),
];
