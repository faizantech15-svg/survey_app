import 'dart:math';
import 'dart:ui';

/// WGS84 lat/lon (deg) -> UTM Easting/Northing (m), northern hemisphere.
Offset toUtm(double lat, double lon, int zone) {
  const a = 6378137.0, f = 1 / 298.257223563, k0 = 0.9996;
  final e2 = f * (2 - f), ep2 = e2 / (1 - e2), e4 = e2 * e2, e6 = e4 * e2;
  final phi = lat * pi / 180, lam = lon * pi / 180;
  final lam0 = ((zone - 1) * 6 - 180 + 3) * pi / 180;
  final n = a / sqrt(1 - e2 * sin(phi) * sin(phi));
  final t = tan(phi) * tan(phi), c = ep2 * cos(phi) * cos(phi);
  final aa = cos(phi) * (lam - lam0);
  final m = a *
      ((1 - e2 / 4 - 3 * e4 / 64 - 5 * e6 / 256) * phi -
          (3 * e2 / 8 + 3 * e4 / 32 + 45 * e6 / 1024) * sin(2 * phi) +
          (15 * e4 / 256 + 45 * e6 / 1024) * sin(4 * phi) -
          (35 * e6 / 3072) * sin(6 * phi));
  final e = k0 * n *
          (aa + (1 - t + c) * pow(aa, 3) / 6 +
              (5 - 18 * t + t * t + 72 * c - 58 * ep2) * pow(aa, 5) / 120) +
      500000;
  final nn = k0 *
      (m + n * tan(phi) *
              (aa * aa / 2 + (5 - t + 9 * c + 4 * c * c) * pow(aa, 4) / 24 +
                  (61 - 58 * t + t * t + 600 * c - 330 * ep2) * pow(aa, 6) / 720));
  return Offset(e, nn);
}
