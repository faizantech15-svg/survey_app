import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/georef.dart';

typedef Field = (double, double) Function(double x, double y);

(double, double) similar(double x, double y) =>
    (500000 + 1.7 * x - 1.0 * y, 2900000 + 1.0 * x + 1.7 * y);
(double, double) affine(double x, double y) =>
    (500000 + 1.01 * x + 0.01 * y, 2900000 + 0.99 * y);
(double, double) quad(double x, double y) =>
    (500000 + x + 0.001 * x * x + 0.002 * x * y, 2900000 + y + 0.001 * y * y);

List<GcpSample> samples(Field f, List<(double, double)> at) => [
      for (final (x, y) in at) (x: x, y: y, e: f(x, y).$1, n: f(x, y).$2),
    ];

void expectField(GeorefTransform t, Field f, double x, double y) {
  expect(t.transform(x, y).$1, closeTo(f(x, y).$1, 1e-4));
  expect(t.transform(x, y).$2, closeTo(f(x, y).$2, 1e-4));
}

const corners = [(-100.0, -80.0), (100.0, -80.0), (100.0, 80.0), (-90.0, 90.0)];
const grid = [
  (-100.0, -100.0), (0.0, -100.0), (100.0, -100.0), //
  (-100.0, 0.0), (0.0, 0.0), (100.0, 0.0),
  (-100.0, 100.0), (0.0, 100.0), (100.0, 100.0),
];

void main() {
  test('two points fit Helmert', () {
    final t = fitGeorefTransform(samples(similar, corners.sublist(0, 2)))!;
    expect(t.model, GeorefModel.helmert);
    expectField(t, similar, 35, 60);
  });

  test('four points fit affine', () {
    final t = fitGeorefTransform(samples(affine, corners))!;
    expect(t.model, GeorefModel.affine);
    expectField(t, affine, 25, -40);
  });

  test('automatic fit falls back to Helmert when affine is rejected', () {
    const List<GcpSample> pins = [
      (x: 0, y: 0, e: 0, n: 0),
      (x: 100, y: 0, e: 100, n: 0),
      (x: 0, y: 100, e: 0, n: 120),
    ];
    final t = fitGeorefTransform(pins)!;
    expect(t.model, GeorefModel.helmert);
    expect(t.rms, greaterThan(1));
    expect(fitGeorefTransform(pins, model: GeorefModel.affine), isNull);
  });

  test('automatic fit handles pins on a straight line', () {
    const List<GcpSample> pins = [
      (x: 0, y: 0, e: 0, n: 0),
      (x: 50, y: 0, e: 50, n: 0),
      (x: 100, y: 0, e: 100, n: 0),
    ];
    expect(fitGeorefTransform(pins)!.model, GeorefModel.helmert);
  });

  test('grid fits second order polynomial when requested', () {
    final t = fitGeorefTransform(samples(quad, grid),
        model: GeorefModel.polynomial2)!;
    expect(t.model, GeorefModel.polynomial2);
    expectField(t, quad, 30, -40);
  });

  test('thin plate spline passes through its control points', () {
    final t = fitGeorefTransform(samples(quad, grid),
        model: GeorefModel.thinPlateSpline)!;
    for (final (x, y) in grid) {
      expectField(t, quad, x, y);
    }
  });
}
