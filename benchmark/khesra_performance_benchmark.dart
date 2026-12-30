// ignore_for_file: invalid_use_of_visible_for_testing_member
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/dxf.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:survey_app/khesra_search.dart';
import 'package:survey_app/map_page.dart';
import 'package:survey_app/vector_engine.dart';

CompactVectorDataset makeDataset(int vertexCount) {
  final lineCount = (vertexCount / 50).ceil();
  final vertices = Float64List(vertexCount * 2);
  final starts = Int32List(lineCount + 1);
  final bounds = Float64List(lineCount * 4);
  final styles = Uint16List(lineCount);
  final closed = Uint8List(lineCount);

  for (var i = 0; i < vertexCount; i++) {
    vertices[i * 2] = 86.0 + (i % 1000) * 0.00001;
    vertices[i * 2 + 1] = 25.0 + (i % 700) * 0.00001;
  }

  var cursor = 0;
  for (var i = 0; i < lineCount; i++) {
    starts[i] = cursor;
    final end = (cursor + 50).clamp(0, vertexCount);
    bounds[i * 4] = 86.0 + i * 0.00001;
    bounds[i * 4 + 1] = 25.0;
    bounds[i * 4 + 2] = 86.1;
    bounds[i * 4 + 3] = 25.1;
    styles[i] = i % 4;
    closed[i] = i % 3 == 0 ? 1 : 0;
    cursor = end;
  }
  starts[lineCount] = vertexCount;

  VectorLodTier tier(int count) {
    final v = Float64List(count * 2);
    for (var i = 0; i < count; i++) {
      v[i * 2] = vertices[(i * 2) * vertexCount ~/ count];
      v[i * 2 + 1] = vertices[(i * 2 + 1) * vertexCount ~/ count];
    }

    final lineStarts = <int>[0];
    for (var i = 50; i < count; i += 50) {
      lineStarts.add(i);
    }
    if (lineStarts.last != count) lineStarts.add(count);

    return VectorLodTier(
      vertices: v,
      lineStarts: Int32List.fromList(lineStarts),
    );
  }

  final lod0 = VectorLodTier(
    vertices: vertices,
    lineStarts: starts,
  );
  final lod1 = tier((vertexCount * 0.5).floor());
  final lod2 = tier((vertexCount * 0.2).floor());

  final labelCount = (vertexCount / 500).ceil();
  final labelCoords = Float64List(labelCount * 2);
  final labelTexts = <String>[];
  final labelColors = Int32List(labelCount);

  for (var i = 0; i < labelCount; i++) {
    labelCoords[i * 2] = 86.0 + i * 0.00001;
    labelCoords[i * 2 + 1] = 25.0 + i * 0.00001;
    labelTexts.add('Khesra ${1000 + i}');
    labelColors[i] = 0xFFFFFFFF;
  }

  final labelBounds = Float64List(labelCount * 4);
  for (var i = 0; i < labelCount; i++) {
    labelBounds[i * 4] = labelCoords[i * 2];
    labelBounds[i * 4 + 1] = labelCoords[i * 2 + 1];
    labelBounds[i * 4 + 2] = labelCoords[i * 2];
    labelBounds[i * 4 + 3] = labelCoords[i * 2 + 1];
  }

  final pointCount = (vertexCount / 1000).ceil();
  return CompactVectorDataset(
    styles: const [
      VectorStyle(argb: 0xFFFFFFFF),
      VectorStyle(argb: 0xFF00FF00),
      VectorStyle(argb: 0xFFFF0000),
      VectorStyle(argb: 0xFF0000FF),
    ],
    styleIds: styles,
    closedFlags: closed,
    lod0: lod0,
    lod1: lod1,
    lod2: lod2,
    lineBounds: bounds,
    lineIndex: SpatialBoundsIndex.fromBounds(bounds),
    pointCoords: Float64List(pointCount * 2),
    pointStyleIds: Uint16List(pointCount),
    labelCoords: labelCoords,
    labelTexts: labelTexts,
    labelColors: labelColors,
    labelIndex: SpatialBoundsIndex.fromBounds(labelBounds),
    minX: 86,
    minY: 25,
    maxX: 87,
    maxY: 26,
    isLocal: false,
    coordSystem: 'WGS84',
    rawVertexCount: vertexCount,
  );
}

MapLayer makeLayer(int count, int id) => MapLayer(
      id: id,
      name: 'benchmark-$count-$id',
      kind: LayerKind.vector,
    )..compactDataset = makeDataset(count);

Future<double> measure(
  Future<void> Function() action, {
  int rounds = 3,
}) async {
  final values = <double>[];
  for (var i = 0; i < rounds; i++) {
    final watch = Stopwatch()..start();
    await action();
    watch.stop();
    values.add(watch.elapsedMicroseconds / 1000);
  }
  values.sort();
  return values[values.length ~/ 2];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('realistic multi-LOD Khesra indexing benchmark', () async {
    for (final count in [10000, 100000, 500000]) {
      final layer = makeLayer(count, count);
      final layers = [layer];

      // Warm-up
      await KhesraSearchEngine.layersSignatureForTesting(layers);

      final fingerprint = await measure(() async {
        await KhesraSearchEngine.layersSignatureForTesting(layers);
      });

      await KhesraSearchEngine.indexAllKhesrasAsync(layers);

      final cacheHit = await measure(() async {
        await KhesraSearchEngine.indexAllKhesrasAsync(layers);
      });

      // Exclude dataset construction from cache-miss timing.
      final missTimes = <double>[];
      for (var i = 0; i < 3; i++) {
        final fresh = makeLayer(count, count + i + 1);
        final watch = Stopwatch()..start();
        await KhesraSearchEngine.indexAllKhesrasAsync([fresh]);
        watch.stop();
        missTimes.add(watch.elapsedMicroseconds / 1000);
      }
      missTimes.sort();
      final cacheMiss = missTimes[missTimes.length ~/ 2];

      print(
        'VERTICES=$count '
        'LOD0=$count '
        'LOD1=${(count * 0.5).floor()} '
        'LOD2=${(count * 0.2).floor()} '
        'LABELS=${(count / 500).ceil()} '
        'FINGERPRINT=${fingerprint.toStringAsFixed(2)}ms '
        'CACHE_HIT=${cacheHit.toStringAsFixed(2)}ms '
        'CACHE_MISS=${cacheMiss.toStringAsFixed(2)}ms',
      );
    }
  });
}
