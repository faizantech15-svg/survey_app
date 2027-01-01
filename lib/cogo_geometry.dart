import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import 'survey_settings.dart';
import 'units.dart';

/// Shared, defensive geometry helpers for COGO and map area calculations.
/// Coordinates are converted to the app's configured UTM grid before planar
/// operations; reported areas use SurveySettings' ground-scale correction.
class CogoGeometry {
  CogoGeometry._();

  static const double duplicateToleranceMeters = 0.02;
  static const double _orientationEpsilon = 1e-8;

  static List<LatLng> normalizeRing(List<LatLng> input) {
    final out = <LatLng>[];
    for (final p in input) {
      if (!p.latitude.isFinite ||
          !p.longitude.isFinite ||
          p.latitude < -80 ||
          p.latitude > 84 ||
          p.longitude < -180 ||
          p.longitude > 180) {
        return const [];
      }
      if (out.isEmpty) {
        out.add(p);
      } else {
        final d = SurveyUnits.utmDistanceMeters(
            out.last.latitude, out.last.longitude, p.latitude, p.longitude);
        if (d >= duplicateToleranceMeters) out.add(p);
      }
    }
    while (out.length > 1) {
      final d = SurveyUnits.utmDistanceMeters(out.first.latitude,
          out.first.longitude, out.last.latitude, out.last.longitude);
      if (d >= duplicateToleranceMeters) break;
      out.removeLast();
    }
    return out;
  }

  static List<(double, double)> _project(List<LatLng> ring) {
    final projected = <(double, double)>[];
    for (final p in ring) {
      final utm = SurveyUnits.latLonToUtm(p.latitude, p.longitude); // [N, E]
      projected.add((utm[1], utm[0]));
    }
    return projected;
  }

  static double gridAreaSqM(List<LatLng> input) {
    final ring = normalizeRing(input);
    if (ring.length < 3) return 0;
    final xy = _project(ring);
    final origin = xy.first;
    var twice = 0.0;
    for (var i = 0; i < xy.length; i++) {
      final rawA = xy[i], rawB = xy[(i + 1) % xy.length];
      final a = (rawA.$1 - origin.$1, rawA.$2 - origin.$2);
      final b = (rawB.$1 - origin.$1, rawB.$2 - origin.$2);
      twice += a.$1 * b.$2 - b.$1 * a.$2;
    }
    final area = twice.abs() / 2;
    return area.isFinite ? area : 0;
  }

  static double groundAreaSqM(List<LatLng> input,
      {bool requireSimple = false}) {
    final ring = normalizeRing(input);
    if (ring.length < 3 || (requireSimple && !isSimpleRing(ring))) return 0;
    final area = SurveySettings.polygonAreaSqM(ring);
    return area.isFinite && area > 0 ? area : 0;
  }

  static bool isSimpleRing(List<LatLng> input) {
    final ring = normalizeRing(input);
    if (ring.length < 3) return false;
    late final List<(double, double)> xy;
    try {
      xy = _project(ring);
    } on ArgumentError {
      return false;
    }
    final n = xy.length;
    for (var i = 0; i < n; i++) {
      final a = xy[i], b = xy[(i + 1) % n];
      final dx = b.$1 - a.$1, dy = b.$2 - a.$2;
      if (math.sqrt(dx * dx + dy * dy) < duplicateToleranceMeters) {
        return false;
      }
      for (var j = i + 1; j < n; j++) {
        if (j == i || j == (i + 1) % n || (j + 1) % n == i) continue;
        final c = xy[j], d = xy[(j + 1) % n];
        if (_segmentsIntersect(a, b, c, d)) return false;
      }
    }
    return true;
  }

  static double _orient(
          (double, double) a, (double, double) b, (double, double) c) =>
      (b.$1 - a.$1) * (c.$2 - a.$2) - (b.$2 - a.$2) * (c.$1 - a.$1);

  static bool _onSegment(
          (double, double) a, (double, double) b, (double, double) p) =>
      p.$1 >= math.min(a.$1, b.$1) - _orientationEpsilon &&
      p.$1 <= math.max(a.$1, b.$1) + _orientationEpsilon &&
      p.$2 >= math.min(a.$2, b.$2) - _orientationEpsilon &&
      p.$2 <= math.max(a.$2, b.$2) + _orientationEpsilon;

  static bool _segmentsIntersect((double, double) a, (double, double) b,
      (double, double) c, (double, double) d) {
    final o1 = _orient(a, b, c), o2 = _orient(a, b, d);
    final o3 = _orient(c, d, a), o4 = _orient(c, d, b);
    if (((o1 > _orientationEpsilon && o2 < -_orientationEpsilon) ||
            (o1 < -_orientationEpsilon && o2 > _orientationEpsilon)) &&
        ((o3 > _orientationEpsilon && o4 < -_orientationEpsilon) ||
            (o3 < -_orientationEpsilon && o4 > _orientationEpsilon))) {
      return true;
    }
    if (o1.abs() <= _orientationEpsilon && _onSegment(a, b, c)) return true;
    if (o2.abs() <= _orientationEpsilon && _onSegment(a, b, d)) return true;
    if (o3.abs() <= _orientationEpsilon && _onSegment(c, d, a)) return true;
    if (o4.abs() <= _orientationEpsilon && _onSegment(c, d, b)) return true;
    return false;
  }
}
