import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/dxf.dart';
import 'package:survey_app/hybrid_khesra_ocr.dart';
import 'package:survey_app/vector_engine.dart';
import 'package:survey_app/vector_glyph_ocr.dart';

/// Four narrow strokes ("1111") with wide, slightly staggered spacing.
CompactVectorDataset widelySpaced() {
  final v = <double>[], b = <double>[];
  for (var i = 0; i < 4; i++) {
    final x = i * 3.3, y = i.isOdd ? 0.2 : 0.0;
    v.addAll([x, y, x + 0.1, y + 1.0, x + 0.2, y + 2.0]);
    b.addAll([x, y, x + 0.2, y + 2.0]);
  }
  final bounds = Float64List.fromList(b);
  VectorLodTier empty() => VectorLodTier(
      vertices: Float64List(0), lineStarts: Int32List.fromList([0]));
  return CompactVectorDataset(
    styles: const [VectorStyle(argb: 0xFFFFFFFF)],
    styleIds: Uint16List(4),
    closedFlags: Uint8List(4),
    lod0: VectorLodTier(
      vertices: Float64List.fromList(v),
      lineStarts: Int32List.fromList([0, 3, 6, 9, 12]),
    ),
    lod1: empty(),
    lod2: empty(),
    lineBounds: bounds,
    lineIndex: SpatialBoundsIndex.fromBounds(bounds),
    pointCoords: Float64List(0),
    pointStyleIds: Uint16List(0),
    labelCoords: Float64List(0),
    labelTexts: const [],
    labelColors: Int32List(0),
    labelIndex: SpatialBoundsIndex.fromBounds(Float64List(0)),
    minX: 0,
    minY: 0,
    maxX: 11,
    maxY: 3,
    isLocal: true,
    coordSystem: 'LOCAL',
    rawVertexCount: 12,
  );
}

void main() {
  test('four widely spaced glyphs stay one number', () {
    final hits = VectorGlyphOcr.extractLocalHitsFromDataset(widelySpaced(),
        metersPerLocalUnit: 1);
    expect(hits.map((h) => h.digits), ['1111']);
  });

  test('confident Devanagari reading corrects one digit', () {
    String? read(String? dev, double score) => resolveKhesraReading(
        vector: '1259',
        devanagari: dev,
        devanagariConfidence: score,
        latin: '9999');
    expect(read('1279', 0.9), '1279');
    expect(read('1279', 0.4), isNull);
    expect(read('1259', 0.1), '1259');
    expect(read('777', 0.9), isNull);
    expect(read(null, 0), isNull);
  });
}
