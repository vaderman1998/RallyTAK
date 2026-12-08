import 'dart:math' as math;

import 'package:mgrs_dart/mgrs_dart.dart';

import 'settings.dart';

const double _earthRadiusM = 6371008.8;
double _rad(double d) => d * math.pi / 180;
double _deg(double r) => r * 180 / math.pi;

/// Great-circle distance in metres.
double distanceM(double lat1, double lon1, double lat2, double lon2) {
  final dLat = _rad(lat2 - lat1), dLon = _rad(lon2 - lon1);
  final a = math.pow(math.sin(dLat / 2), 2) +
      math.cos(_rad(lat1)) * math.cos(_rad(lat2)) * math.pow(math.sin(dLon / 2), 2);
  return 2 * _earthRadiusM * math.asin(math.min(1, math.sqrt(a)));
}

/// Initial true bearing from point 1 to point 2, 0-360 degrees.
double bearingDeg(double lat1, double lon1, double lat2, double lon2) {
  final p1 = _rad(lat1), p2 = _rad(lat2), dLon = _rad(lon2 - lon1);
  final y = math.sin(dLon) * math.cos(p2);
  final x = math.cos(p1) * math.sin(p2) - math.sin(p1) * math.cos(p2) * math.cos(dLon);
  return (_deg(math.atan2(y, x)) + 360) % 360;
}

String formatDistance(double metres, UnitSystem units) {
  switch (units) {
    case UnitSystem.metric:
      return metres < 1000 ? '${metres.round()} m' : '${(metres / 1000).toStringAsFixed(metres < 10000 ? 2 : 1)} km';
    case UnitSystem.imperial:
      final feet = metres * 3.28084;
      if (feet < 1000) return '${feet.round()} ft';
      final miles = metres / 1609.344;
      return '${miles.toStringAsFixed(miles < 10 ? 2 : 1)} mi';
    case UnitSystem.nautical:
      final nm = metres / 1852;
      return nm < 0.1 ? '${metres.round()} m' : '${nm.toStringAsFixed(nm < 10 ? 2 : 1)} NM';
  }
}

String formatSpeed(double mps, UnitSystem units) {
  switch (units) {
    case UnitSystem.metric:
      return '${(mps * 3.6).toStringAsFixed(0)} km/h';
    case UnitSystem.imperial:
      return '${(mps * 2.23694).toStringAsFixed(0)} mph';
    case UnitSystem.nautical:
      return '${(mps * 1.94384).toStringAsFixed(0)} kn';
  }
}

String formatAltitude(double metres, UnitSystem units) =>
    units == UnitSystem.metric ? '${metres.round()} m' : '${(metres * 3.28084).round()} ft';

String formatBearing(double deg) => '${deg.round().toString().padLeft(3, '0')}°';

String formatCoord(double lat, double lon, CoordFormat format) {
  switch (format) {
    case CoordFormat.mgrs:
      try {
        final raw = Mgrs.forward([lon, lat], 5);
        // Split "33UUP0500411234" into zone/band, square, easting, northing.
        final m = RegExp(r'^(\d{1,2}[A-Z])([A-Z]{2})(\d{5})(\d{5})$').firstMatch(raw);
        return m == null ? raw : '${m[1]} ${m[2]} ${m[3]} ${m[4]}';
      } catch (_) {
        return formatCoord(lat, lon, CoordFormat.dd); // outside MGRS coverage (poles)
      }
    case CoordFormat.dd:
      return '${lat.toStringAsFixed(5)}, ${lon.toStringAsFixed(5)}';
    case CoordFormat.dms:
      String one(double v, String pos, String neg) {
        final a = v.abs();
        final d = a.floor();
        final mFull = (a - d) * 60;
        final m = mFull.floor();
        final s = (mFull - m) * 60;
        return '$d°${m.toString().padLeft(2, '0')}\'${s.toStringAsFixed(1).padLeft(4, '0')}"${v >= 0 ? pos : neg}';
      }
      return '${one(lat, 'N', 'S')} ${one(lon, 'E', 'W')}';
  }
}

/// Parses "lat, lon" decimal degrees or an MGRS string. Returns (lat, lon).
(double, double)? parseCoord(String input) {
  final s = input.trim();
  final dd = RegExp(r'^(-?\d+(?:\.\d+)?)\s*[, ]\s*(-?\d+(?:\.\d+)?)$').firstMatch(s);
  if (dd != null) {
    final lat = double.parse(dd[1]!), lon = double.parse(dd[2]!);
    if (lat.abs() <= 90 && lon.abs() <= 180) return (lat, lon);
    return null;
  }
  try {
    final pt = Mgrs.toPoint(s.replaceAll(RegExp(r'\s+'), '').toUpperCase());
    return (pt[1], pt[0]);
  } catch (_) {
    return null;
  }
}

String formatAge(Duration d) {
  if (d.inSeconds < 60) return '${d.inSeconds}s';
  if (d.inMinutes < 60) return '${d.inMinutes}m';
  if (d.inHours < 24) return '${d.inHours}h ${d.inMinutes % 60}m';
  return '${d.inDays}d';
}
