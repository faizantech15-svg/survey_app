import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:survey_app/data_safety.dart';
import 'package:survey_app/georef.dart';
import 'package:survey_app/georef_preview.dart';
import 'package:survey_app/map_page.dart';
import 'package:survey_app/vector_engine.dart';

GcpSample pin(double x, double y) =>
    (x: x, y: y, e: x + 0.0002 * x * x, n: y + 0.0001 * x * y);

final grid = [
  for (final x in [0.0, 100.0, 200.0])
    for (final y in [0.0, 100.0, 200.0]) pin(x, y),
];

const controlLocations = <(double, double)>[
  (0, 0),
  (100, 0),
  (0, 100),
  (100, 100),
  (45, 25),
  (20, 70),
  (80, 35),
  (35, 90),
  (120, 65),
  (-20, 40),
  (60, -30),
  (140, -20),
  (-40, -35),
  (75, 130),
  (155, 110),
  (-60, 120),
  (30, -80),
  (125, -100),
  (-100, -10),
  (15, 150),
];

GcpSample _sample((double, double) point) {
  final x = point.$1, y = point.$2;
  return (
    x: x,
    y: y,
    e: 500000 + x + 0.0002 * x * x + 0.0001 * x * y,
    n: 2900000 + y + 0.0001 * y * y,
  );
}

String _sourceDxf() {
  final pairs = <Object>[0, 'SECTION', 2, 'ENTITIES'];
  for (var i = 0; i < controlLocations.length; i++) {
    final a = controlLocations[i];
    final b = controlLocations[(i + 1) % controlLocations.length];
    pairs.addAll([
      0,
      'LINE',
      10,
      a.$1,
      20,
      a.$2,
      11,
      b.$1,
      21,
      b.$2,
    ]);
  }
  pairs.addAll([0, 'ENDSEC', 0, 'EOF']);
  return '${pairs.join('\n')}\n';
}

void _expectSameGroundVertices(CompactVectorDataset a, CompactVectorDataset b) {
  expect(a.lod0.vertices.length, b.lod0.vertices.length);
  for (var i = 0; i < a.lod0.vertices.length; i += 2) {
    final latitude = (a.lod0.vertices[i + 1] + b.lod0.vertices[i + 1]) / 2;
    final dx = (a.lod0.vertices[i] - b.lod0.vertices[i]) *
        111320 *
        math.cos(latitude * math.pi / 180);
    final dy = (a.lod0.vertices[i + 1] - b.lod0.vertices[i + 1]) * 111320;
    expect(math.sqrt(dx * dx + dy * dy), lessThan(1e-6));
  }
}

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

  test('affine accepts scan skew and scale variation but rejects reflection',
      () {
    const m11 = 1.0;
    const m12 = 0.12;
    const m21 = 0.08;
    const m22 = 1.1;
    expect(affineAcceptable(m11, m12, m21, m22), isTrue);

    final controls = [
      for (final (x, y) in [(0.0, 0.0), (100.0, 0.0), (0.0, 100.0)])
        (
          x: x,
          y: y,
          e: 500000 + m11 * x + m12 * y,
          n: 2900000 + m21 * x + m22 * y,
        ),
    ];
    expect(
      fitGeorefTransform(controls, model: GeorefModel.affine),
      isNotNull,
    );
    expect(affineAcceptable(1, 0, 0, -1), isFalse);
    expect(affineAcceptable(1, 0, 0, 0), isFalse);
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

  testWidgets(
      'preview, apply, and project reopen preserve transformed vertices for supported GCP counts',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => const SizedBox(
          key: ValueKey('restore-host'),
        ),
      ),
    ));
    final context = tester.element(find.byKey(const ValueKey('restore-host')));
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('mf_georef_roundtrip_');
      try {
        final file = File('${dir.path}/source.dxf');
        await file.writeAsString(_sourceDxf());
        final source =
            await parseVectorPathIsolate(path: file.path, extension: 'dxf');
        expect(source.isLocal, isTrue);
        const origin = LatLng(26, 86);
        final reopenCounts = <GeorefModel, int>{
          GeorefModel.helmert: 2,
          GeorefModel.affine: 3,
          GeorefModel.polynomial1: 3,
          GeorefModel.polynomial2: 6,
          GeorefModel.thinPlateSpline: 3,
        };
        for (final count in [2, 3, 4, 6, 10, 20]) {
          for (final model in GeorefModel.values) {
            final minimum = model == GeorefModel.helmert
                ? 2
                : model == GeorefModel.polynomial2
                    ? 6
                    : 3;
            if (count < minimum) continue;
            final samples = [
              for (final location in controlLocations.take(count))
                _sample(location)
            ];
            final pairs = [
              for (final sample in samples)
                DxfControlPair(
                  source: Offset(sample.x, sample.y),
                  target: offsetByMetres(
                    origin,
                    Offset(sample.e - 500000, sample.n - 2900000),
                  ),
                ),
            ];
            final layer =
                MapLayer(id: count, name: 'source.dxf', kind: LayerKind.vector)
                  ..sourcePath = file.path
                  ..compactDataset = source
                  ..isLocalDxf = true
                  ..dxfTransformModel = model;
            layer.dxfControlPairs.addAll(pairs);
            final xform = layerGeorefMapper(layer)!;
            final preview = georefVectorDataset(source, xform);
            final applied = georefVectorDataset(source, xform);
            _expectSameGroundVertices(preview, applied);

            if (count == reopenCounts[model]) {
              layer
                ..compactDataset = applied
                ..isLocalDxf = false
                ..dxfGeoreferenced = true
                ..coordSystem = 'GEOREF';
              final saved = mapLayerToProjectJson(layer)!;
              final reopened = await mapLayerFromProjectJson(
                context,
                LayerManager(),
                saved,
              );
              expect(reopened, isNotNull, reason: model.name);
              _expectSameGroundVertices(
                preview,
                reopened!.compactDataset!,
              );
            }
          }
        }
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });

  test('polynomial 1 reports RMS and individual noisy-control residuals', () {
    const locations = <(double, double)>[
      (0, 0),
      (100, 0),
      (0, 100),
      (100, 100),
      (15, 22),
      (38, 71),
      (86, 13),
      (7, 94),
      (79, 83),
    ];
    final samples = [
      for (var i = 0; i < locations.length; i++)
        (
          x: locations[i].$1,
          y: locations[i].$2,
          e: 500000 +
              locations[i].$1 +
              0.02 * locations[i].$2 +
              (i == 8 ? 1.5 : 0.0),
          n: 2900000 +
              locations[i].$2 -
              0.01 * locations[i].$1 +
              (i == 8 ? -0.8 : 0.0),
        )
    ];
    final fit = fitGeorefTransform(samples, model: GeorefModel.polynomial1)!;
    expect(fit.residuals, hasLength(samples.length));
    expect(fit.residuals.every((value) => value.isFinite), isTrue);
    final maxResidual = fit.residuals
        .fold<double>(0, (max, value) => value > max ? value : max);
    expect(fit.maxResidual, closeTo(maxResidual, 1e-12));
    final rms = math.sqrt(
      fit.residuals.fold<double>(0, (sum, value) => sum + value * value) /
          samples.length,
    );
    expect(fit.rms, closeTo(rms, 1e-12));
    expect(fit.maxResidual, greaterThan(fit.rms));
    expect(fit.maxResidual, greaterThan(0.1));
  });
}
