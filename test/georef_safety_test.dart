import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:survey_app/georef.dart';
import 'package:survey_app/georef_preview.dart';
import 'package:survey_app/vector_engine.dart';

GcpSample pin(double x, double y) =>
    (x: x, y: y, e: x + 0.0002 * x * x, n: y + 0.0001 * x * y);

final grid = [
  for (final x in [0.0, 100.0, 200.0])
    for (final y in [0.0, 100.0, 200.0]) pin(x, y),
];

void expectRejected(List<GcpSample> pins) {
  for (final model in GeorefModel.values) {
    expect(fitGeorefTransform(pins, model: model), isNull, reason: model.name);
  }
  expect(fitGeorefTransform(pins), isNull, reason: 'automatic');
}

void main() {
  test('duplicate and near-identical pins are rejected', () {
    expectRejected([...grid, grid.first]);
    expectRejected([...grid, pin(0.001, 0.001)]);
    expectRejected([pin(5, 5), pin(5, 5)]);
  });

  test('two source points on one ground point are rejected', () {
    final first = grid.first;
    expectRejected([...grid, (x: 50.0, y: 60.0, e: first.e, n: first.n)]);
  });

  test('six and seven collinear pins are rejected', () {
    for (final count in [6, 7]) {
      expectRejected([for (var i = 0; i < count; i++) pin(i * 40.0, i * 20.0)]);
    }
  });

  test('pins on a circle cannot fit a second order polynomial', () {
    final pins = [
      pin(100, 0),
      pin(50, 86.60254037844386),
      pin(-50, 86.60254037844386),
      pin(-100, 0),
      pin(-50, -86.60254037844386),
      pin(50, -86.60254037844386),
    ];
    expect(fitGeorefTransform(pins, model: GeorefModel.polynomial2), isNull);
  });

  test('saved fits are still rebuilt when not strict', () {
    expect(
      fitGeorefTransform([...grid, grid.first],
          model: GeorefModel.polynomial2, strict: false),
      isNotNull,
    );
  });

  test('automatic mode never picks polynomial or TPS', () {
    expect(fitGeorefTransform(grid)!.model, GeorefModel.affine);
    expect(georefModelsFor(raster: true),
        [GeorefModel.helmert, GeorefModel.affine]);
    expect(georefModelsFor(raster: false), GeorefModel.values);
  });

  test('vector preview and apply give the same curved vertices', () async {
    final dir = await Directory.systemTemp.createTemp('mf_georef_');
    try {
      final file = File('${dir.path}/plan.dxf');
      await file.writeAsString('0\nSECTION\n2\nENTITIES\n'
          '0\nLINE\n8\n0\n10\n1000\n20\n1000\n11\n1100\n21\n1100\n'
          '0\nLINE\n8\n0\n10\n1100\n20\n1100\n11\n1200\n21\n1200\n'
          '0\nENDSEC\n0\nEOF\n');
      final source =
          await parseVectorPathIsolate(path: file.path, extension: 'dxf');
      expect(source.isLocal, isTrue);
      final fit = fitGeorefTransform(
        [for (final p in grid) (x: p.x + 1000, y: p.y + 1000, e: p.e, n: p.n)],
        model: GeorefModel.thinPlateSpline,
      )!;
      LatLng xform(Offset s) {
        final q = fit.transform(s.dx, s.dy);
        return LatLng(26 + q.$2 / 111320, 86 + q.$1 / 100000);
      }

      final preview = georefVectorDataset(source, xform);
      final applied = georefVectorDataset(source, xform);
      expect(preview.lod0.vertices, applied.lod0.vertices);
      for (var i = 0; i < source.lod0.vertices.length; i += 2) {
        final want =
            xform(Offset(source.lod0.vertices[i], source.lod0.vertices[i + 1]));
        expect(preview.lod0.vertices[i], closeTo(want.longitude, 1e-12));
        expect(preview.lod0.vertices[i + 1], closeTo(want.latitude, 1e-12));
      }
      expect(georefNeedsVertexPreview(fit.model), isTrue);
    } finally {
      await dir.delete(recursive: true);
    }
  });
}
