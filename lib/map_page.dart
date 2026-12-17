import 'dart:math';

class SurveyUnits {
  static String formatAcc(double? meters) {
    if (meters == null) return '-';
    final feet = meters * 3.280839895;
    final inches = feet * 12.0;
    return '${meters.toStringAsFixed(3)} m | ${feet.toStringAsFixed(2)} ft | ${inches.toStringAsFixed(1)} in';
  }

  static double haversineMeters(
      double lat1, double lon1, double lat2, double lon2) {
    const r = 6371000.0;
    final dLat = (lat2 - lat1) * pi / 180.0;
    final dLon = (lon2 - lon1) * pi / 180.0;
    final a = sin(dLat / 2) * sin(dLat / 2) +
        cos(lat1 * pi / 180.0) *
            cos(lat2 * pi / 180.0) *
            sin(dLon / 2) *
            sin(dLon / 2);
    return 2 * r * atan2(sqrt(a), sqrt(1 - a));
  }

  static double bearingDeg(
      double lat1, double lon1, double lat2, double lon2) {
    final p1 = lat1 * pi / 180.0;
    final p2 = lat2 * pi / 180.0;
    final dl = (lon2 - lon1) * pi / 180.0;
    final y = sin(dl) * cos(p2);
    final x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl);
    return (atan2(y, x) * 180.0 / pi + 360.0) % 360.0;
  }

  static List<double> latLonToUtm45N(double lat, double lon) {
    const a = 6378137.0;
    const f = 1 / 298.257223563;
    const k0 = 0.9996;
    const lon0 = 87.0 * pi / 180.0; // UTM Zone 45N Central Meridian (Bihar)
    final e2 = f * (2 - f);
    final ep2 = e2 / (1 - e2);
    final phi = lat * pi / 180.0;
    final lam = lon * pi / 180.0;
    final n = a / sqrt(1 - e2 * sin(phi) * sin(phi));
    final t = tan(phi) * tan(phi);
    final c = ep2 * cos(phi) * cos(phi);
    final A = cos(phi) * (lam - lon0);
    final M = a *
        ((1 - e2 / 4 - 3 * e2 * e2 / 64 - 5 * e2 * e2 * e2 / 256) * phi -
            (3 * e2 / 8 + 3 * e2 * e2 / 32 + 45 * e2 * e2 * e2 / 1024) *
                sin(2 * phi) +
            (15 * e2 * e2 / 256 + 45 * e2 * e2 * e2 / 1024) * sin(4 * phi) -
            (35 * e2 * e2 * e2 / 3072) * sin(6 * phi));
    final easting = k0 *
            n *
            (A +
                (1 - t + c) * pow(A, 3) / 6 +
                (5 - 18 * t + t * t + 72 * c - 58 * ep2) * pow(A, 5) / 120) +
        500000.0;
    final northing = k0 *
        (M +
            n *
                tan(phi) *
                (A * A / 2 +
                    (5 - t + 9 * c + 4 * c * c) * pow(A, 4) / 24 +
                    (61 - 58 * t + t * t + 600 * c - 330 * ep2) *
                        pow(A, 6) /
                        720));
    return [northing, easting];
  }

  static List<double> utm45NToLatLon(double northing, double easting) {
    const a = 6378137.0;
    const f = 1 / 298.257223563;
    const k0 = 0.9996;
    const lon0 = 87.0 * pi / 180.0;
    final e2 = f * (2 - f);
    final e1 = (1 - sqrt(1 - e2)) / (1 + sqrt(1 - e2));
    final ep2 = e2 / (1 - e2);
    final x = easting - 500000.0;
    final y = northing;
    final M = y / k0;
    final mu =
        M / (a * (1 - e2 / 4 - 3 * e2 * e2 / 64 - 5 * e2 * e2 * e2 / 256));
    final phi1 = mu +
        (3 * e1 / 2 - 27 * pow(e1, 3) / 32) * sin(2 * mu) +
        (21 * e1 * e1 / 16 - 55 * pow(e1, 4) / 32) * sin(4 * mu) +
        (151 * pow(e1, 3) / 96) * sin(6 * mu) +
        (1097 * pow(e1, 4) / 512) * sin(8 * mu);
    final c1 = ep2 * cos(phi1) * cos(phi1);
    final t1 = tan(phi1) * tan(phi1);
    final n1 = a / sqrt(1 - e2 * sin(phi1) * sin(phi1));
    final r1 = a * (1 - e2) / pow(1 - e2 * sin(phi1) * sin(phi1), 1.5);
    final d = x / (n1 * k0);
    final latRad = phi1 -
        (n1 * tan(phi1) / r1) *
            (d * d / 2 -
                (5 + 3 * t1 + 10 * c1 - 4 * c1 * c1 - 9 * ep2) *
                    pow(d, 4) /
                    24 +
                (61 + 90 * t1 + 298 * c1 + 45 * t1 * t1 - 252 * ep2 - 3 * c1 * c1) *
                    pow(d, 6) /
                    720);
    final lonRad = lon0 +
        (d -
                (1 + 2 * t1 + c1) * pow(d, 3) / 6 +
                (5 - 2 * c1 + 28 * t1 - 3 * c1 * c1 + 8 * ep2 + 24 * t1 * t1) *
                    pow(d, 5) /
                    120) /
            cos(phi1);
    return [latRad * 180.0 / pi, lonRad * 180.0 / pi];
  }

  static String formatArea(double sqMeters, {double laggiHath = 5.5}) {
    final sqFeet = sqMeters * 10.7639104167;
    final decimal = sqFeet / 435.6;
    final kattha = decimal / 4.366;
    final dhur = kattha * 20.0;
    final dhurki = dhur * 20.0;
    final acre = decimal / 100.0;
    return '${sqFeet.toStringAsFixed(1)} sq.ft | ${decimal.toStringAsFixed(3)} डिसमिल | '
        '${kattha.toStringAsFixed(3)} कट्ठा | ${dhur.toStringAsFixed(2)} धुर | '
        '${dhurki.toStringAsFixed(1)} धुरकी | ${acre.toStringAsFixed(4)} एकड़';
  }
}
