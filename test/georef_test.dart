import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/georef.dart';

GcpSample _p(double x, double y, double e, double n) =>
    (x: x, y: y, e: e, n: n);

void main() {
  test('two points give a rotating, scaling similarity fit', () {
    final fit = solveGeoref([_p(-1, 0, 0, -2), _p(1, 0, 0, 2)])!;
    expect(fit.affine, false);
    expect(fit.m21, closeTo(2, 1e-9));
    expect(fit.rms, closeTo(0, 1e-9));
  });

  test('three non-collinear points use affine', () {
    final fit = solveGeoref([
      _p(-10, -5, -20, -10.2),
      _p(10, -5, 20, -10.2),
      _p(0, 10, 0, 20.4),
    ])!;
    expect(fit.affine, true);
    expect(fit.m22, closeTo(2.04, 1e-9));
    expect(fit.rms, closeTo(0, 1e-9));
  });

  test('collinear points fall back to similarity', () {
    final fit =
        solveGeoref([_p(-1, -1, -1, -1), _p(0, 0, 0, 0), _p(1, 1, 1, 1)])!;
    expect(fit.affine, false);
  });

  test('mirrored control points are never accepted as affine', () {
    final fit =
        solveGeoref([_p(-1, -1, 1, -1), _p(1, -1, -1, -1), _p(0, 2, 0, 2)]);
    expect(fit?.affine ?? false, false);
    expect(fit == null || fit.rms > math.sqrt(0.5), true);
  });

  test('coincident points are rejected', () {
    expect(solveGeoref([_p(0, 0, 0, 0), _p(0, 0, 0, 0)]), isNull);
  });
}
