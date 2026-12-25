import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/data_safety.dart';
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

  test('automatic model never bends, even with six or more points', () {
    final fit = fitGeorefTransform([
      for (final x in [-10.0, 0.0, 10.0])
        for (final y in [-5.0, 5.0]) _p(x, y, x + 0.01 * x * x, y),
    ])!;
    expect(fit.model, isNot(GeorefModel.polynomial2));
  });

  test('a stretched affine is rejected and automatic keeps true shape', () {
    final points = [
      _p(-10, -5, -12, -5),
      _p(10, -5, 12, -5),
      _p(0, 10, 0, 10),
    ];
    expect(fitGeorefTransform(points, model: GeorefModel.affine), isNull);
    expect(fitGeorefTransform(points)!.model, GeorefModel.helmert);
  });

  test('backup point validation', () {
    expect(hasValidPointRecords(<Object>[]), false);
    expect(
        hasValidPointRecords([
          {'lat': 25.8, 'lon': 86.6}
        ]),
        true);
    expect(
        hasValidPointRecords([
          {'lat': 25.8}
        ]),
        false);
  });

  test('coincident points are rejected', () {
    expect(solveGeoref([_p(0, 0, 0, 0), _p(0, 0, 0, 0)]), isNull);
  });
}
