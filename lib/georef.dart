import 'dart:math' as math;

import 'data_safety.dart';

/// One control pair: source plan units (x, y) to local ground metres (e, n),
/// both already centred on their means.
typedef GcpSample = ({double x, double y, double e, double n});

/// east = m11*x + m12*y, north = m21*x + m22*y.
typedef GeorefSolution = ({
  double m11,
  double m12,
  double m21,
  double m22,
  bool affine,
  double rms,
});

/// Affine for 3+ non-collinear pairs that pass the shear/mirror guard,
/// otherwise a similarity fit. Returns null when no safe fit exists.
GeorefSolution? solveGeoref(List<GcpSample> pts) {
  if (pts.length < 2) return null;
  var sxx = 0.0, sxy = 0.0, syy = 0.0;
  var sxe = 0.0, sye = 0.0, sxn = 0.0, syn = 0.0;
  for (final p in pts) {
    sxx += p.x * p.x;
    sxy += p.x * p.y;
    syy += p.y * p.y;
    sxe += p.x * p.e;
    sye += p.y * p.e;
    sxn += p.x * p.n;
    syn += p.y * p.n;
  }
  final spread = sxx + syy;
  if (!spread.isFinite || spread <= 1e-12) return null;

  double rmsOf(double a, double b, double c, double d) {
    var sum = 0.0;
    for (final p in pts) {
      final de = a * p.x + b * p.y - p.e;
      final dn = c * p.x + d * p.y - p.n;
      sum += de * de + dn * dn;
    }
    return math.sqrt(sum / pts.length);
  }

  final det = sxx * syy - sxy * sxy;
  if (pts.length >= 3 && det > 0.001 * spread * spread) {
    final m11 = (sxe * syy - sye * sxy) / det;
    final m12 = (sye * sxx - sxe * sxy) / det;
    final m21 = (sxn * syy - syn * sxy) / det;
    final m22 = (syn * sxx - sxn * sxy) / det;
    if (affineAcceptable(m11, m12, m21, m22)) {
      final rms = rmsOf(m11, m12, m21, m22);
      return (m11: m11, m12: m12, m21: m21, m22: m22, affine: true, rms: rms);
    }
  }
  final a = (sxe + syn) / spread;
  final b = (sxn - sye) / spread;
  final scale = math.sqrt(a * a + b * b);
  if (!scale.isFinite || scale <= 1e-12) return null;
  final rms = rmsOf(a, -b, b, a);
  return (m11: a, m12: -b, m21: b, m22: a, affine: false, rms: rms);
}
