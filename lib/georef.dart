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

/// Models offered for a layer. Rasters are drawn from three corners, so only
/// transforms that keep straight lines straight and parallel are safe there.
List<GeorefModel> georefModelsFor({required bool raster}) => raster
    ? const [GeorefModel.helmert, GeorefModel.affine]
    : GeorefModel.values;

/// Immutable fitted transform. Coordinates passed to [transform] must use the
/// same source origin and target origin used while fitting.
class GeorefTransform {
  const GeorefTransform._({
    required this.model,
    required this.rms,
    required this.maxResidual,
    required List<double> residuals,
    required this.sourceOriginX,
    required this.sourceOriginY,
    required this.targetOriginE,
    required this.targetOriginN,
    required this.sourceScale,
    required List<double> east,
    required List<double> north,
    List<(double, double)> tpsX = const [],
    List<(double, double)> tpsY = const [],
  })  : residuals = List<double>.unmodifiable(residuals),
        _east = east,
        _north = north,
        _tpsX = tpsX,
        _tpsY = tpsY;

  final GeorefModel model;
  final double rms;
  final double maxResidual;
  final List<double> residuals;
  final double sourceOriginX;
  final double sourceOriginY;
  final double targetOriginE;
  final double targetOriginN;

  /// Source units per fitting unit (RMS radius of the control points).
  final double sourceScale;
  final List<double> _east;
  final List<double> _north;
  final List<(double, double)> _tpsX;
  final List<(double, double)> _tpsY;

  (double, double) transform(double x, double y) {
    final px = (x - sourceOriginX) / sourceScale;
    final py = (y - sourceOriginY) / sourceScale;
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

  double _tpsValue(
      double x, double y, List<(double, double)> controls, List<double> coeff) {
    final n = controls.length;
    var v = coeff[n] + coeff[n + 1] * x + coeff[n + 2] * y;
    for (var i = 0; i < n; i++) {
      final dx = x - controls[i].$1;
      final dy = y - controls[i].$2;
      final r2 = dx * dx + dy * dy;
      if (r2 > 1e-24) v += coeff[i] * r2 * math.log(r2);
    }
    return v;
  }
}

/// Fits the automatically selected model: 2 GCPs = Helmert, 3+ = affine.
/// Polynomial and TPS apply only when requested. With [strict], duplicate,
/// collinear or ill-conditioned control points return null. Pass
/// `strict: false` only to rebuild a saved project, so that a layer which was
/// accepted before still opens.
GeorefTransform? fitGeorefTransform(
  List<GcpSample> points, {
  GeorefModel? model,
  bool strict = true,
}) {
  final fit = _fitModel(points, model, strict);
  if (fit != null || model != null) return fit;
  // Automatic mode: if affine is rejected, fall back to Helmert.
  return _fitModel(points, GeorefModel.helmert, strict);
}

/// True when two points are (nearly) the same. [radius] is the RMS radius.
bool _hasDuplicate(List<(double, double)> pts, double radius) {
  final limit = radius * radius * 1e-6; // 0.1 % of the radius
  for (var i = 0; i < pts.length; i++) {
    for (var j = i + 1; j < pts.length; j++) {
      final dx = pts[i].$1 - pts[j].$1, dy = pts[i].$2 - pts[j].$2;
      if (dx * dx + dy * dy <= limit) return true;
    }
  }
  return false;
}

double _rmsRadius(List<(double, double)> centred) =>
    math.sqrt(centred.fold<double>(0, (s, p) => s + p.$1 * p.$1 + p.$2 * p.$2) /
        centred.length);

/// True when centred points lie on (nearly) one line.
bool _collinear(List<(double, double)> centred) {
  var xx = 0.0, xy = 0.0, yy = 0.0;
  for (final p in centred) {
    xx += p.$1 * p.$1;
    xy += p.$1 * p.$2;
    yy += p.$2 * p.$2;
  }
  final half = (xx + yy) / 2;
  final root = math.sqrt((xx - yy) * (xx - yy) / 4 + xy * xy);
  return half - root <= (half + root) * 1e-4; // width under 1 % of length
}

GeorefTransform? _fitModel(
    List<GcpSample> points, GeorefModel? model, bool strict) {
  if (points.length < 2 ||
      points.any((p) =>
          !p.x.isFinite || !p.y.isFinite || !p.e.isFinite || !p.n.isFinite)) {
    return null;
  }
  final sx = _mean(points.map((p) => p.x));
  final sy = _mean(points.map((p) => p.y));
  final te = _mean(points.map((p) => p.e));
  final tn = _mean(points.map((p) => p.n));
  if ([sx, sy, te, tn].any((v) => v == null)) return null;
  final chosen =
      model ?? (points.length < 3 ? GeorefModel.helmert : GeorefModel.affine);
  if (chosen == GeorefModel.helmert && points.length < 2) return null;
  if ((chosen == GeorefModel.affine || chosen == GeorefModel.polynomial1) &&
      points.length < 3) return null;
  if (chosen == GeorefModel.polynomial2 && points.length < 6) return null;
  if (chosen == GeorefModel.thinPlateSpline && points.length < 3) return null;

  final sxv = sx!, syv = sy!, tev = te!, tnv = tn!;
  final centred = [for (final p in points) (p.x - sxv, p.y - syv)];
  final scale = _rmsRadius(centred);
  if (!scale.isFinite || scale <= 1e-9) return null;
  final unit = [for (final p in centred) (p.$1 / scale, p.$2 / scale)];
  if (strict) {
    final target = [for (final p in points) (p.e - tev, p.n - tnv)];
    final targetRadius = _rmsRadius(target);
    if (targetRadius <= 1e-9 ||
        _hasDuplicate(unit, 1) ||
        _hasDuplicate(target, targetRadius)) {
      return null;
    }
    // Helmert is well defined on a line; with 2-3 pins it stays usable, but
    // many pins along one line are rejected as a poor survey layout.
    if ((chosen != GeorefModel.helmert || points.length > 3) &&
        _collinear(unit)) {
      return null;
    }
  }
  final samples = [
    for (var i = 0; i < points.length; i++)
      (unit[i].$1, unit[i].$2, points[i].e - tev, points[i].n - tnv)
  ];
  List<double>? ce;
  List<double>? cn;
  List<(double, double)> tx = const [], ty = const [];
  if (chosen == GeorefModel.thinPlateSpline) {
    tx = [for (final p in samples) (p.$1, p.$2)];
    ty = tx;
    // Same smoothing as in source units, whatever the normalisation.
    final lambda = 1e-9 / (scale * scale);
    ce = _fitTps(samples, true, lambda);
    cn = _fitTps(samples, false, lambda);
  } else if (chosen == GeorefModel.helmert) {
    final spread =
        samples.fold<double>(0, (s, p) => s + p.$1 * p.$1 + p.$2 * p.$2);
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
    final tolerance = strict ? 1e-8 : 1e-12;
    ce = _leastSquares(rows, ev, tolerance);
    cn = _leastSquares(rows, nv, tolerance);
    if ((chosen == GeorefModel.affine || chosen == GeorefModel.polynomial1) &&
        ce != null &&
        cn != null) {
      final det = (ce[1] * cn[2] - ce[2] * cn[1]) / (scale * scale);
      if (!det.isFinite || det <= 1e-12) return null;
      if (chosen == GeorefModel.affine &&
          !affineAcceptable(
              ce[1] / scale, ce[2] / scale, cn[1] / scale, cn[2] / scale))
        return null;
    }
  }
  if (ce == null ||
      cn == null ||
      ce.any((v) => !v.isFinite) ||
      cn.any((v) => !v.isFinite)) return null;
  final provisional = GeorefTransform._(
    model: chosen,
    rms: 0,
    maxResidual: 0,
    residuals: const [],
    sourceOriginX: sxv,
    sourceOriginY: syv,
    targetOriginE: tev,
    targetOriginN: tnv,
    sourceScale: scale,
    east: ce,
    north: cn,
    tpsX: tx,
    tpsY: ty,
  );
  var sum = 0.0;
  var maxResidual = 0.0;
  final residuals = <double>[];
  for (final p in points) {
    final q = provisional.transform(p.x, p.y);
    final de = q.$1 - p.e, dn = q.$2 - p.n;
    final residual = math.sqrt(de * de + dn * dn);
    residuals.add(residual);
    sum += residual * residual;
    if (residual > maxResidual) maxResidual = residual;
  }
  final rms = math.sqrt(sum / points.length);
  return GeorefTransform._(
    model: chosen,
    rms: rms,
    maxResidual: maxResidual,
    residuals: residuals,
    sourceOriginX: sxv,
    sourceOriginY: syv,
    targetOriginE: tev,
    targetOriginN: tnv,
    sourceScale: scale,
    east: ce,
    north: cn,
    tpsX: tx,
    tpsY: ty,
  );
}

List<double>? _fitTps(
    List<(double, double, double, double)> pts, bool east, double lambda) {
  final n = pts.length;
  final a = List.generate(n + 3, (_) => List<double>.filled(n + 3, 0));
  final b = List<double>.filled(n + 3, 0);
  for (var i = 0; i < n; i++) {
    for (var j = 0; j < n; j++) {
      final dx = pts[i].$1 - pts[j].$1;
      final dy = pts[i].$2 - pts[j].$2;
      final r2 = dx * dx + dy * dy;
      a[i][j] = i == j ? lambda : (r2 <= 1e-24 ? 0 : r2 * math.log(r2));
    }
    a[i][n] = 1;
    a[i][n + 1] = pts[i].$1;
    a[i][n + 2] = pts[i].$2;
    a[n][i] = 1;
    a[n + 1][i] = pts[i].$1;
    a[n + 2][i] = pts[i].$2;
    b[i] = east ? pts[i].$3 : pts[i].$4;
  }
  return _solve(a, b);
}

List<double>? _leastSquares(
    List<List<double>> rows, List<double> values, double tolerance) {
  final m = rows.first.length;
  final ata = List.generate(m, (_) => List<double>.filled(m, 0));
  final atb = List<double>.filled(m, 0);
  for (var r = 0; r < rows.length; r++) {
    for (var i = 0; i < m; i++) {
      atb[i] += rows[r][i] * values[r];
      for (var j = 0; j < m; j++) ata[i][j] += rows[r][i] * rows[r][j];
    }
  }
  return _solve(ata, atb, tolerance);
}

List<double>? _solve(List<List<double>> input, List<double> rhs,
    [double tolerance = 1e-12]) {
  final n = rhs.length;
  final a = [
    for (var i = 0; i < n; i++) [...input[i], rhs[i]]
  ];
  final scale = List<double>.filled(n, 0);
  for (var i = 0; i < n; i++) {
    var mx = 0.0;
    for (var j = 0; j < n; j++) {
      final v = a[i][j].abs();
      if (v > mx) mx = v;
    }
    scale[i] = mx;
  }
  for (var c = 0; c < n; c++) {
    var pivot = c;
    var best = 0.0;
    for (var r = c; r < n; r++) {
      final s = scale[r];
      if (s == 0) continue;
      final ratio = a[r][c].abs() / s;
      if (ratio > best) {
        best = ratio;
        pivot = r;
      }
    }
    if (a[pivot][c].abs() < tolerance) return null;
    final tmp = a[c];
    a[c] = a[pivot];
    a[pivot] = tmp;
    final ts = scale[c];
    scale[c] = scale[pivot];
    scale[pivot] = ts;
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
  for (final v in values) {
    if (!v.isFinite) return null;
    sum += v;
    count++;
  }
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
      return (
        m11: m11,
        m12: m12,
        m21: m21,
        m22: m22,
        affine: true,
        rms: rmsOf(m11, m12, m21, m22)
      );
    }
  }
  final a = (sxe + syn) / spread;
  final b = (sxn - sye) / spread;
  final scale = math.sqrt(a * a + b * b);
  if (!scale.isFinite || scale <= 1e-12) return null;
  return (
    m11: a,
    m12: -b,
    m21: b,
    m22: a,
    affine: false,
    rms: rmsOf(a, -b, b, a)
  );
}
