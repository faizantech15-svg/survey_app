import 'dart:math' as math;

import 'data_safety.dart';

/// One control pair. Source coordinates are in the plan's native coordinate
/// system; target coordinates are local ground metres around their mean.
typedef GcpSample = ({double x, double y, double e, double n});

typedef GeorefSolution = ({
  double m11,
  double m12,
  double m21,
  double m22,
  bool affine,
  double rms,
});

enum GeorefModel { helmert, affine, polynomial1, polynomial2, thinPlateSpline }

/// Immutable fitted transform. Coordinates passed to [transform] must use the
/// same source origin and target origin used while fitting.
class GeorefTransform {
  const GeorefTransform._({
    required this.model,
    required this.rms,
    required this.sourceOriginX,
    required this.sourceOriginY,
    required this.targetOriginE,
    required this.targetOriginN,
    required List<double> east,
    required List<double> north,
    List<(double, double)> tpsX = const [],
    List<(double, double)> tpsY = const [],
  })  : _east = east,
        _north = north,
        _tpsX = tpsX,
        _tpsY = tpsY;

  final GeorefModel model;
  final double rms;
  final double sourceOriginX;
  final double sourceOriginY;
  final double targetOriginE;
  final double targetOriginN;
  final List<double> _east;
  final List<double> _north;
  final List<(double, double)> _tpsX;
  final List<(double, double)> _tpsY;

  (double, double) transform(double x, double y) {
    final px = x - sourceOriginX;
    final py = y - sourceOriginY;
    if (model == GeorefModel.thinPlateSpline) {
      final e = _tpsValue(px, py, _tpsX, _east) + targetOriginE;
      final n = _tpsValue(px, py, _tpsY, _north) + targetOriginN;
      return (e, n);
    }
    final basis = model == GeorefModel.polynomial2
        ? <double>[1, px, py, px * px, px * py, py * py]
        : <double>[1, px, py];
    var e = 0.0;
    var n = 0.0;
    for (var i = 0; i < basis.length; i++) {
      e += _east[i] * basis[i];
      n += _north[i] * basis[i];
    }
    return (e + targetOriginE, n + targetOriginN);
  }

  double _tpsValue(double x, double y, List<(double, double)> controls, List<double> coeff) {
    var v = coeff[0] + coeff[1] * x + coeff[2] * y;
    for (var i = 0; i < controls.length; i++) {
      final dx = x - controls[i].$1;
      final dy = y - controls[i].$2;
      final r2 = dx * dx + dy * dy;
      if (r2 > 1e-24) v += coeff[i + 3] * r2 * math.log(r2);
    }
    return v;
  }
}

/// Fits the automatically selected model: 2 GCPs = Helmert, 3-5 = affine,
/// 6+ = second-order polynomial. TPS can be explicitly requested. Degenerate
/// or ill-conditioned inputs return null instead of producing bad geometry.
GeorefTransform? fitGeorefTransform(
  List<GcpSample> points, {
  GeorefModel? model,
  bool enforceShapeGuard = true,
}) {
  if (points.length < 2 || points.any((p) =>
      !p.x.isFinite || !p.y.isFinite || !p.e.isFinite || !p.n.isFinite)) {
    return null;
  }
  final sx = _mean(points.map((p) => p.x));
  final sy = _mean(points.map((p) => p.y));
  final te = _mean(points.map((p) => p.e));
  final tn = _mean(points.map((p) => p.n));
  if ([sx, sy, te, tn].any((v) => v == null)) return null;
  // Automatic never bends: a guarded Affine, otherwise Helmert, at any count.
  if (model == null) {
    final affine = points.length < 3
        ? null
        : fitGeorefTransform(points, model: GeorefModel.affine);
    return affine ?? fitGeorefTransform(points, model: GeorefModel.helmert);
  }
  final chosen = model;
  if (chosen == GeorefModel.helmert && points.length < 2) return null;
  if ((chosen == GeorefModel.affine || chosen == GeorefModel.polynomial1) && points.length < 3) return null;
  if (chosen == GeorefModel.polynomial2 && points.length < 6) return null;
  if (chosen == GeorefModel.thinPlateSpline && points.length < 3) return null;

  final sxv = sx!, syv = sy!, tev = te!, tnv = tn!;
  final samples = [
    for (final p in points) (p.x - sxv, p.y - syv, p.e - tev, p.n - tnv)
  ];
  List<double>? ce;
  List<double>? cn;
  List<(double, double)> tx = const [], ty = const [];
  if (chosen == GeorefModel.thinPlateSpline) {
    tx = [for (final p in samples) (p.$1, p.$2)];
    ty = tx;
    ce = _fitTps(samples, true);
    cn = _fitTps(samples, false);
  } else if (chosen == GeorefModel.helmert) {
    final spread = samples.fold<double>(0, (s, p) => s + p.$1 * p.$1 + p.$2 * p.$2);
    if (spread <= 1e-12) return null;
    var aNum = 0.0, bNum = 0.0;
    for (final p in samples) {
      aNum += p.$1 * p.$3 + p.$2 * p.$4;
      bNum += p.$1 * p.$4 - p.$2 * p.$3;
    }
    final a = aNum / spread, b = bNum / spread;
    // Coefficients are represented as [constant, x, y].
    ce = [0, a, -b];
    cn = [0, b, a];
  } else {
    final rows = <List<double>>[];
    final ev = <double>[];
    final nv = <double>[];
    for (final p in samples) {
      final x = p.$1, y = p.$2;
      rows.add(chosen == GeorefModel.polynomial2
          ? [1, x, y, x * x, x * y, y * y]
          : [1, x, y]);
      ev.add(p.$3);
      nv.add(p.$4);
    }
    ce = _leastSquares(rows, ev);
    cn = _leastSquares(rows, nv);
    if ((chosen == GeorefModel.affine || chosen == GeorefModel.polynomial1) && ce != null && cn != null) {
      final det = ce[1] * cn[2] - ce[2] * cn[1];
      if (!det.isFinite || det <= 1e-12) return null;
      if (enforceShapeGuard &&
          !affineAcceptable(ce[1], ce[2], cn[1], cn[2])) {
        return null;
      }
    }
  }
  if (ce == null || cn == null || ce.any((v) => !v.isFinite) || cn.any((v) => !v.isFinite)) return null;
  final provisional = GeorefTransform._(
    model: chosen, rms: 0, sourceOriginX: sxv, sourceOriginY: syv,
    targetOriginE: tev, targetOriginN: tnv, east: ce, north: cn,
    tpsX: tx, tpsY: ty,
  );
  // Curved models must keep true shape locally at every control point.
  if (enforceShapeGuard &&
      (chosen == GeorefModel.polynomial2 ||
          chosen == GeorefModel.thinPlateSpline)) {
    var spread = 0.0;
    for (final p in samples) {
      spread += p.$1 * p.$1 + p.$2 * p.$2;
    }
    final h = math.sqrt(spread / samples.length) * 1e-4;
    if (!(h > 0)) return null;
    for (final p in points) {
      final xa = provisional.transform(p.x - h, p.y);
      final xb = provisional.transform(p.x + h, p.y);
      final ya = provisional.transform(p.x, p.y - h);
      final yb = provisional.transform(p.x, p.y + h);
      if (!affineAcceptable(
          (xb.$1 - xa.$1) / (2 * h),
          (yb.$1 - ya.$1) / (2 * h),
          (xb.$2 - xa.$2) / (2 * h),
          (yb.$2 - ya.$2) / (2 * h))) {
        return null;
      }
    }
  }
  var sum = 0.0;
  for (final p in points) {
    final q = provisional.transform(p.x, p.y);
    final de = q.$1 - p.e, dn = q.$2 - p.n;
    sum += de * de + dn * dn;
  }
  final rms = math.sqrt(sum / points.length);
  return GeorefTransform._(
    model: chosen, rms: rms, sourceOriginX: sxv, sourceOriginY: syv,
    targetOriginE: tev, targetOriginN: tnv, east: ce, north: cn,
    tpsX: tx, tpsY: ty,
  );
}

List<double>? _fitTps(List<(double, double, double, double)> pts, bool east) {
  final n = pts.length;
  final a = List.generate(n + 3, (_) => List<double>.filled(n + 3, 0));
  final b = List<double>.filled(n + 3, 0);
  for (var i = 0; i < n; i++) {
    for (var j = 0; j < n; j++) {
      final dx = pts[i].$1 - pts[j].$1;
      final dy = pts[i].$2 - pts[j].$2;
      final r2 = dx * dx + dy * dy;
      a[i][j] = r2 <= 1e-24 ? 0 : r2 * math.log(r2);
    }
    a[i][n] = 1; a[i][n + 1] = pts[i].$1; a[i][n + 2] = pts[i].$2;
    a[n][i] = 1; a[n + 1][i] = pts[i].$1; a[n + 2][i] = pts[i].$2;
    b[i] = east ? pts[i].$3 : pts[i].$4;
  }
  return _solve(a, b);
}

List<double>? _leastSquares(List<List<double>> rows, List<double> values) {
  final m = rows.first.length;
  final ata = List.generate(m, (_) => List<double>.filled(m, 0));
  final atb = List<double>.filled(m, 0);
  for (var r = 0; r < rows.length; r++) {
    for (var i = 0; i < m; i++) {
      atb[i] += rows[r][i] * values[r];
      for (var j = 0; j < m; j++) ata[i][j] += rows[r][i] * rows[r][j];
    }
  }
  return _solve(ata, atb);
}

List<double>? _solve(List<List<double>> input, List<double> rhs) {
  final n = rhs.length;
  final a = [for (var i = 0; i < n; i++) [...input[i], rhs[i]]];
  for (var c = 0; c < n; c++) {
    var pivot = c;
    for (var r = c + 1; r < n; r++) {
      if (a[r][c].abs() > a[pivot][c].abs()) pivot = r;
    }
    if (a[pivot][c].abs() < 1e-12) return null;
    final tmp = a[c]; a[c] = a[pivot]; a[pivot] = tmp;
    final d = a[c][c];
    for (var j = c; j <= n; j++) a[c][j] /= d;
    for (var r = 0; r < n; r++) {
      if (r == c) continue;
      final f = a[r][c];
      for (var j = c; j <= n; j++) a[r][j] -= f * a[c][j];
    }
  }
  final out = [for (var i = 0; i < n; i++) a[i][n]];
  return out.every((v) => v.isFinite) ? out : null;
}

double? _mean(Iterable<double> values) {
  var sum = 0.0, count = 0;
  for (final v in values) { if (!v.isFinite) return null; sum += v; count++; }
  if (count == 0) return null;
  return sum / count;
}

/// Backward-compatible legacy solver. Existing callers/tests retain the
/// original Helmert/affine behaviour and return shape.
GeorefSolution? solveGeoref(List<GcpSample> pts) {
  if (pts.length < 2) return null;
  var sxx = 0.0, sxy = 0.0, syy = 0.0;
  var sxe = 0.0, sye = 0.0, sxn = 0.0, syn = 0.0;
  for (final p in pts) {
    sxx += p.x * p.x; sxy += p.x * p.y; syy += p.y * p.y;
    sxe += p.x * p.e; sye += p.y * p.e;
    sxn += p.x * p.n; syn += p.y * p.n;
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
      return (m11: m11, m12: m12, m21: m21, m22: m22,
        affine: true, rms: rmsOf(m11, m12, m21, m22));
    }
  }
  final a = (sxe + syn) / spread;
  final b = (sxn - sye) / spread;
  final scale = math.sqrt(a * a + b * b);
  if (!scale.isFinite || scale <= 1e-12) return null;
  return (m11: a, m12: -b, m21: b, m22: a,
    affine: false, rms: rmsOf(a, -b, b, a));
}
