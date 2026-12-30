import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/dxf.dart';
import 'package:survey_app/vector_engine.dart';
import 'package:survey_app/vector_glyph_ocr.dart';

CompactVectorDataset _dataset({int vertexCount = 2}) {
  final vertices = Float64List(vertexCount * 2);
  for (var i = 0; i < vertexCount; i++) {
    vertices[i * 2] = i * 0.001;
    vertices[i * 2 + 1] = i * 0.001;
  }

  final bounds = Float64List.fromList([0, 0, 1, 1]);
  final labelBounds = Float64List(0);

  return CompactVectorDataset(
    styles: const [VectorStyle(argb: 0xFFFFFFFF)],
    styleIds: Uint16List.fromList([0]),
    closedFlags: Uint8List.fromList([0]),
    lod0: VectorLodTier(
      vertices: vertices,
      lineStarts: Int32List.fromList([0, vertexCount]),
    ),
    lod1: VectorLodTier(
      vertices: Float64List(0),
      lineStarts: Int32List.fromList([0]),
    ),
    lod2: VectorLodTier(
      vertices: Float64List(0),
      lineStarts: Int32List.fromList([0]),
    ),
    lineBounds: bounds,
    lineIndex: SpatialBoundsIndex.fromBounds(bounds),
    pointCoords: Float64List(0),
    pointStyleIds: Uint16List(0),
    labelCoords: Float64List(0),
    labelTexts: const [],
    labelColors: Int32List(0),
    labelIndex: SpatialBoundsIndex.fromBounds(labelBounds),
    minX: 0,
    minY: 0,
    maxX: 1,
    maxY: 1,
    isLocal: true,
    coordSystem: 'LOCAL',
    rawVertexCount: vertexCount,
  );
}

void main() {
  group('VectorGlyphOcr content-aware cache', () {
    test('fingerprint changes after in-place geometry mutation', () {
      final ds = _dataset();
      final before = VectorGlyphOcr.fingerprintForTesting(ds);

      ds.lod0.vertices[0] = 12.345;

      expect(
        VectorGlyphOcr.fingerprintForTesting(ds),
        isNot(before),
      );
    });

    test('sync extraction replaces cache after source mutation', () {
      final ds = _dataset();

      VectorGlyphOcr.extractLocalHitsFromDataset(ds);
      final cachedBefore = VectorGlyphOcr.cachedFingerprintForTesting(ds);
      expect(cachedBefore, isNotNull);

      ds.lod0.vertices[0] = 25.0;
      VectorGlyphOcr.extractLocalHitsFromDataset(ds);

      expect(
        VectorGlyphOcr.cachedFingerprintForTesting(ds),
        VectorGlyphOcr.fingerprintForTesting(ds),
      );
      expect(
        VectorGlyphOcr.cachedFingerprintForTesting(ds),
        isNot(cachedBefore),
      );
    });

    test('async extraction does not cache stale result after mutation',
        () async {
      final ds = _dataset(vertexCount: 180000);
      final pending = VectorGlyphOcr.extractLocalHitsAsync(ds);

      // Mutation occurs after the initial fingerprint and isolate dispatch.
      ds.lod0.vertices[0] = 99.0;

      await pending;

      expect(
        VectorGlyphOcr.cachedFingerprintForTesting(ds),
        isNull,
      );
    });
  });
}
