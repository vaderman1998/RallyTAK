import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import '../cot/shapes.dart' show GeoPoint;

enum KmlGeometry { point, line, polygon }

/// One drawable thing from a KML file: a point, a line or an area.
class KmlPlacemark {
  KmlPlacemark({required this.name, required this.geometry, required this.points, this.description = '', this.colorArgb});

  final String name;
  final String description;
  final KmlGeometry geometry;

  /// One point, the line's points in order, or the area's outer boundary.
  final List<GeoPoint> points;

  /// Opaque colour from the placemark's style, when it has one.
  final int? colorArgb;
}

/// A picture laid over the map (KML `GroundOverlay`): where three of its
/// corners sit, and where its image is.
class KmlGroundOverlay {
  KmlGroundOverlay({
    required this.name,
    required this.href,
    required this.topLeft,
    required this.bottomLeft,
    required this.bottomRight,
    this.opacity = 1,
  });

  final String name;
  final String href;
  final GeoPoint topLeft;
  final GeoPoint bottomLeft;
  final GeoPoint bottomRight;
  final double opacity;

  bool get isRemote => href.startsWith('http://') || href.startsWith('https://');
}

/// What a KML or KMZ file holds that this app can show.
class KmlFile {
  KmlFile._(this.name, this.placemarks, this.overlays, this._images);

  final String name;
  final List<KmlPlacemark> placemarks;
  final List<KmlGroundOverlay> overlays;
  final Uint8List? Function(String href) _images;

  /// The bytes of an overlay's picture, or null when the file does not
  /// carry it.
  Uint8List? image(String href) => _images(href);

  static String _norm(String path) =>
      Uri.decodeComponent(path.replaceAll('\\', '/')).replaceFirst(RegExp(r'^(\./|/)+'), '').toLowerCase();

  static bool _isZip(List<int> b) => b.length > 3 && b[0] == 0x50 && b[1] == 0x4B;

  /// Whether a file should be read as KML rather than as a data package.
  static bool looksLike(List<int> bytes, String fileName) {
    final lower = fileName.toLowerCase();
    if (lower.endsWith('.kml') || lower.endsWith('.kmz')) return true;
    if (_isZip(bytes)) return false;
    final start = utf8.decode(bytes.length > 2000 ? bytes.sublist(0, 2000) : bytes, allowMalformed: true);
    return start.contains('<kml') || start.contains('<Placemark') || start.contains('<GroundOverlay');
  }

  /// Reads a `.kml` file, or a `.kmz` (a zip of a KML file and its
  /// pictures). [resolve] finds pictures kept beside a bare `.kml`, as in a
  /// data package. Throws [FormatException] when there is no KML in it.
  static KmlFile read(List<int> bytes, {required String fileName, Uint8List? Function(String href)? resolve}) {
    var xmlBytes = bytes;
    var folder = '';
    Uint8List? Function(String href) images = resolve ?? (_) => null;
    if (_isZip(bytes)) {
      final Archive archive;
      try {
        archive = ZipDecoder().decodeBytes(bytes);
      } catch (_) {
        throw const FormatException('That KMZ file is damaged');
      }
      final files = {
        for (final f in archive.files.where((f) => f.isFile)) _norm(f.name): f,
      };
      final kmls = files.keys.where((k) => k.endsWith('.kml')).toList()
        ..sort((a, b) => a.split('/').length.compareTo(b.split('/').length));
      final entry = files.containsKey('doc.kml') ? 'doc.kml' : kmls.firstOrNull;
      if (entry == null) throw const FormatException('There is no KML file inside that KMZ');
      xmlBytes = files[entry]!.content as List<int>;
      folder = entry.contains('/') ? entry.substring(0, entry.lastIndexOf('/') + 1) : '';
      images = (href) {
        final key = _norm(href);
        final f = files['$folder$key'] ?? files[key];
        return f == null ? null : Uint8List.fromList(f.content as List<int>);
      };
    }

    final XmlElement root;
    try {
      root = XmlDocument.parse(utf8.decode(xmlBytes, allowMalformed: true)).rootElement;
    } catch (_) {
      throw const FormatException('That file is not valid KML');
    }
    final hasKml = root.name.local == 'kml' ||
        root.descendantElements.any((e) => e.name.local == 'Placemark' || e.name.local == 'GroundOverlay');
    if (!hasKml && root.name.local != 'Document' && root.name.local != 'Folder') {
      throw const FormatException('That file is not KML');
    }

    final styles = _styles(root);
    final placemarks = <KmlPlacemark>[];
    final overlays = <KmlGroundOverlay>[];
    for (final e in [root, ...root.descendantElements]) {
      if (e.name.local == 'Placemark') {
        final name = _text(e, 'name');
        final description = _plain(_text(e, 'description'));
        final style = _styleOf(e, styles);
        for (final g in _geometries(e)) {
          final colour = switch (g.$1) {
            KmlGeometry.point => style.icon,
            KmlGeometry.line => style.line,
            KmlGeometry.polygon => style.line ?? style.poly,
          };
          placemarks.add(KmlPlacemark(
            name: name,
            description: description,
            geometry: g.$1,
            points: g.$2,
            colorArgb: colour == null ? null : (colour | 0xFF000000),
          ));
        }
      } else if (e.name.local == 'GroundOverlay') {
        final o = _overlay(e);
        if (o != null) overlays.add(o);
      }
    }
    final title = root.descendantElements
        .where((e) => e.name.local == 'Document' || e.name.local == 'Folder')
        .map((e) => _text(e, 'name'))
        .where((n) => n.isNotEmpty)
        .firstOrNull;
    final base = fileName.replaceFirst(RegExp(r'\.(kml|kmz)$', caseSensitive: false), '');
    return KmlFile._(title ?? base, placemarks, overlays, images);
  }

  static XmlElement? _child(XmlElement e, String local) =>
      e.childElements.where((c) => c.name.local == local).firstOrNull;

  static String _text(XmlElement e, String local) => _child(e, local)?.innerText.trim() ?? '';

  /// A description without its markup, short enough for a remarks field.
  static String _plain(String html) {
    final text = html
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'<[^>]*>'), ' ')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll(RegExp(r'[ \t]+'), ' ')
        .trim();
    return text.length > 500 ? '${text.substring(0, 500)}…' : text;
  }

  /// KML writes colours as `aabbggrr`.
  static int? _colour(String s) {
    final v = int.tryParse(s.trim().replaceFirst('#', ''), radix: 16);
    if (v == null || s.trim().replaceFirst('#', '').length != 8) return null;
    final a = (v >> 24) & 0xFF, b = (v >> 16) & 0xFF, g = (v >> 8) & 0xFF, r = v & 0xFF;
    return (a << 24) | (r << 16) | (g << 8) | b;
  }

  static _Style _readStyle(XmlElement style) {
    int? of(String part) {
      final el = _child(style, part);
      return el == null ? null : _colour(_text(el, 'color'));
    }

    return _Style(line: of('LineStyle'), poly: of('PolyStyle'), icon: of('IconStyle'));
  }

  static Map<String, _Style> _styles(XmlElement root) {
    final out = <String, _Style>{};
    final all = [root, ...root.descendantElements];
    for (final e in all) {
      final id = e.getAttribute('id');
      if (e.name.local == 'Style' && id != null) out[id] = _readStyle(e);
    }
    // A style map names the style to use normally and the one for when the
    // item is highlighted; only the first matters here.
    for (final e in all) {
      final id = e.getAttribute('id');
      if (e.name.local != 'StyleMap' || id == null) continue;
      for (final pair in e.childElements.where((c) => c.name.local == 'Pair')) {
        if (_text(pair, 'key') != 'normal') continue;
        final inline = _child(pair, 'Style');
        final url = _text(pair, 'styleUrl').replaceFirst('#', '');
        final style = inline != null ? _readStyle(inline) : out[url];
        if (style != null) out[id] = style;
      }
    }
    return out;
  }

  static _Style _styleOf(XmlElement placemark, Map<String, _Style> styles) {
    final inline = _child(placemark, 'Style');
    final shared = styles[_text(placemark, 'styleUrl').replaceFirst('#', '')];
    if (inline == null) return shared ?? const _Style();
    final own = _readStyle(inline);
    return _Style(line: own.line ?? shared?.line, poly: own.poly ?? shared?.poly, icon: own.icon ?? shared?.icon);
  }

  static GeoPoint? _point(String lon, String lat) {
    final la = double.tryParse(lat), lo = double.tryParse(lon);
    if (la == null || lo == null || la.abs() > 90 || lo.abs() > 180) return null;
    return (lat: la, lon: lo);
  }

  /// `lon,lat[,alt]` tuples separated by white space.
  static List<GeoPoint> _coords(String text) {
    final out = <GeoPoint>[];
    for (final tuple in text.trim().split(RegExp(r'\s+'))) {
      final parts = tuple.split(',');
      if (parts.length < 2) continue;
      final p = _point(parts[0], parts[1]);
      if (p != null) out.add(p);
    }
    return out;
  }

  static List<(KmlGeometry, List<GeoPoint>)> _geometries(XmlElement parent) {
    final out = <(KmlGeometry, List<GeoPoint>)>[];
    for (final g in parent.childElements) {
      switch (g.name.local) {
        case 'Point':
          final pts = _coords(_text(g, 'coordinates'));
          if (pts.isNotEmpty) out.add((KmlGeometry.point, [pts.first]));
        case 'LineString' || 'LinearRing':
          final pts = _coords(_text(g, 'coordinates'));
          if (pts.length >= 2) out.add((KmlGeometry.line, pts));
        case 'Polygon':
          final ring = _child(g, 'outerBoundaryIs')?.descendantElements.where((e) => e.name.local == 'coordinates').firstOrNull;
          final pts = ring == null ? <GeoPoint>[] : _coords(ring.innerText);
          if (pts.length > 1 && pts.first == pts.last) pts.removeLast();
          if (pts.length >= 3) out.add((KmlGeometry.polygon, pts));
        case 'Track':
          // A recorded path: one `lon lat alt` per fix.
          final pts = <GeoPoint>[];
          for (final c in g.childElements.where((c) => c.name.local == 'coord')) {
            final parts = c.innerText.trim().split(RegExp(r'\s+'));
            if (parts.length < 2) continue;
            final p = _point(parts[0], parts[1]);
            if (p != null) pts.add(p);
          }
          if (pts.length >= 2) out.add((KmlGeometry.line, pts));
        case 'MultiGeometry' || 'MultiTrack':
          out.addAll(_geometries(g));
      }
    }
    return out;
  }

  static KmlGroundOverlay? _overlay(XmlElement e) {
    final icon = _child(e, 'Icon');
    final href = icon == null ? '' : _text(icon, 'href');
    if (href.isEmpty) return null;
    final alpha = _colour(_text(e, 'color'));
    final opacity = alpha == null ? 1.0 : ((alpha >> 24) & 0xFF) / 255;
    final name = _text(e, 'name');

    final quad = _child(e, 'LatLonQuad');
    if (quad != null) {
      // Lower left, lower right, upper right, upper left.
      final c = _coords(_text(quad, 'coordinates'));
      if (c.length < 4) return null;
      return KmlGroundOverlay(
          name: name, href: href, topLeft: c[3], bottomLeft: c[0], bottomRight: c[1], opacity: opacity);
    }
    final box = _child(e, 'LatLonBox');
    if (box == null) return null;
    double? v(String n) => double.tryParse(_text(box, n));
    final north = v('north'), south = v('south'), east = v('east'), west = v('west');
    if (north == null || south == null || east == null || west == null || north <= south) return null;
    final turn = (v('rotation') ?? 0) * math.pi / 180;
    final cy = (north + south) / 2, cx = (east + west) / 2;
    final k = math.max(0.01, math.cos(cy * math.pi / 180));
    // Rotation is anticlockwise about the middle of the box.
    GeoPoint corner(double lat, double lon) {
      if (turn == 0) return (lat: lat, lon: lon);
      final dx = (lon - cx) * k, dy = lat - cy;
      final rx = dx * math.cos(turn) - dy * math.sin(turn);
      final ry = dx * math.sin(turn) + dy * math.cos(turn);
      return (lat: cy + ry, lon: cx + rx / k);
    }

    return KmlGroundOverlay(
      name: name,
      href: href,
      topLeft: corner(north, west),
      bottomLeft: corner(south, west),
      bottomRight: corner(south, east),
      opacity: opacity,
    );
  }
}

class _Style {
  const _Style({this.line, this.poly, this.icon});
  final int? line;
  final int? poly;
  final int? icon;
}
