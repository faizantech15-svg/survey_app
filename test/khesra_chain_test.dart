import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/ai_scan.dart';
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

  test('Bihar stroke shapes read as 7, 5, 8 and 9', () {
    const shapes = {
      '7': <double>[
        0.1,
        0.97,
        0.54,
        1.0,
        0.75,
        0.78,
        0.54,
        0.57,
        0.16,
        0.43,
        0.0,
        0.25,
        0.12,
        0.09,
        0.37,
        0.13,
        0.42,
        0.3,
        0.22,
        0.33,
        0.54,
        0.22,
        1.0,
        0.0
      ],
      '5': <double>[
        0.47,
        1.0,
        0.24,
        0.8,
        0.02,
        0.51,
        0.0,
        0.23,
        0.18,
        0.02,
        0.45,
        0.0,
        0.71,
        0.11,
        1.0,
        0.36
      ],
      '8': <double>[
        0.0,
        0.0,
        0.11,
        0.33,
        0.33,
        0.67,
        0.61,
        0.94,
        0.81,
        1.0,
        0.97,
        0.86,
        1.0,
        0.61
      ],
      '9': <double>[
        0.78,
        0.9,
        0.46,
        1.0,
        0.08,
        0.86,
        0.0,
        0.66,
        0.22,
        0.52,
        0.6,
        0.52,
        0.83,
        0.69,
        0.88,
        0.94,
        0.89,
        0.6,
        0.94,
        0.29,
        1.0,
        0.0
      ],
    };
    shapes.forEach((digit, xy) {
      final tall = [
        for (var i = 0; i < xy.length; i++) i.isEven ? xy[i] * 0.65 : xy[i]
      ];
      expect(VectorGlyphOcr.classifyStrokeForTesting(tall), digit);
    });
  });

  test('AI scan reply keeps only valid numbers', () {
    final hits = parseAiScan('ok [{"n":"१२७५","x":0.5,"y":0.25},'
        '{"n":"road","x":0.1,"y":0.1},{"n":"12","x":3,"y":0}]');
    expect(hits.map((h) => h.digits), ['1275']);
    expect(parseAiScan('no numbers'), isEmpty);
  });
}
