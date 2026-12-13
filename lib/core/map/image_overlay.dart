import 'dart:convert';

import '../cot/shapes.dart' show GeoPoint;

/// A picture laid over the map, such as a site plan or a scanned chart
/// from a KMZ file.
class ImageOverlay {
  ImageOverlay({
    required this.id,
    required this.name,
    required this.file,
    required this.topLeft,
    required this.bottomLeft,
    required this.bottomRight,
    this.opacity = 1,
    this.visible = true,
    this.from = '',
  });

  final String id;
  final String name;

  /// The picture's file name in the overlays folder. Only the name is kept,
  /// since the folder itself can move when the app is updated.
  final String file;
  final GeoPoint topLeft;
  final GeoPoint bottomLeft;
  final GeoPoint bottomRight;
  double opacity;
  bool visible;

  /// The file it was imported from.
  final String from;

  /// The middle of the picture, for showing it on the map.
  GeoPoint get centre =>
      (lat: (topLeft.lat + bottomRight.lat) / 2, lon: (topLeft.lon + bottomRight.lon) / 2);

  static Map<String, double> _p(GeoPoint p) => {'lat': p.lat, 'lon': p.lon};
  static GeoPoint _q(Object? j) => (lat: ((j as Map)['lat'] as num).toDouble(), lon: (j['lon'] as num).toDouble());

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'file': file,
        'topLeft': _p(topLeft),
        'bottomLeft': _p(bottomLeft),
        'bottomRight': _p(bottomRight),
        'opacity': opacity,
        'visible': visible,
        'from': from,
      };

  static ImageOverlay fromJson(Map<String, dynamic> j) => ImageOverlay(
        id: j['id'] as String,
        name: j['name'] as String? ?? 'Overlay',
        file: j['file'] as String,
        topLeft: _q(j['topLeft']),
        bottomLeft: _q(j['bottomLeft']),
        bottomRight: _q(j['bottomRight']),
        opacity: (j['opacity'] as num?)?.toDouble() ?? 1,
        visible: j['visible'] as bool? ?? true,
        from: j['from'] as String? ?? '',
      );

  static List<ImageOverlay> listFromJson(String raw) {
    final out = <ImageOverlay>[];
    try {
      for (final e in jsonDecode(raw) as List) {
        try {
          out.add(fromJson(e as Map<String, dynamic>));
        } catch (_) {
          // One damaged entry does not lose the rest.
        }
      }
    } catch (_) {}
    return out;
  }

  static String listToJson(List<ImageOverlay> list) => jsonEncode(list.map((o) => o.toJson()).toList());
}
