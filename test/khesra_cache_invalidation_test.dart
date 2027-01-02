import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:survey_app/dxf.dart';
import 'package:survey_app/khesra_search.dart';
import 'package:survey_app/map_page.dart';
import 'package:survey_app/vector_engine.dart';

CompactVectorDataset _dataset() {
  final lineBounds = Float64List.fromList([86, 25, 86.1, 25.1]);
  final labelBounds = Float64List.fromList([86, 25, 86, 25]);

  return CompactVectorDataset(
    styles: const [VectorStyle(argb: 0xFFFFFFFF)],
    styleIds: Uint16List.fromList([0]),
    closedFlags: Uint8List.fromList([0]),
    lod0: VectorLodTier(
      vertices: Float64List.fromList([86, 25, 86.1, 25.1]),
      lineStarts: Int32List.fromList([0, 2]),
    ),
    lod1: VectorLodTier(
      vertices: Float64List.fromList([86, 25, 86.1, 25.1]),
      lineStarts: Int32List.fromList([0, 2]),
    ),
    lod2: VectorLodTier(
      vertices: Float64List.fromList([86, 25, 86.1, 25.1]),
      lineStarts: Int32List.fromList([0, 2]),
    ),
    lineBounds: lineBounds,
    lineIndex: SpatialBoundsIndex.fromBounds(lineBounds),
    pointCoords: Float64List(0),
    pointStyleIds: Uint16List(0),
    labelCoords: Float64List.fromList([86, 25]),
    labelTexts: ['Khesra 123'],
    labelColors: Int32List.fromList([0xFFFFFFFF]),
    labelIndex: SpatialBoundsIndex.fromBounds(labelBounds),
    minX: 86,
    minY: 25,
    maxX: 86.1,
    maxY: 25.1,
    isLocal: false,
    coordSystem: 'WGS84',
    rawVertexCount: 2,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Khesra index cache invalidation', () {
    test('detects in-place CAD geometry mutation', () async {
      final layer = MapLayer(
        id: 9101,
        name: 'geometry-test',
        kind: LayerKind.vector,
      )..compactDataset = _dataset();

      final before =
          await KhesraSearchEngine.layersSignatureForTesting([layer]);

      layer.compactDataset!.lod0.vertices[0] = 86.0005;

      final after = await KhesraSearchEngine.layersSignatureForTesting([layer]);

      expect(after, isNot(before));
    });

    test('detects in-place compact label text mutation', () async {
      final layer = MapLayer(
        id: 9102,
        name: 'label-test',
        kind: LayerKind.vector,
      )..compactDataset = _dataset();

      final before =
          await KhesraSearchEngine.layersSignatureForTesting([layer]);

      layer.compactDataset!.labelTexts[0] = 'Khesra 124';

      final after = await KhesraSearchEngine.layersSignatureForTesting([layer]);

      expect(after, isNot(before));
    });

    test('detects DXF text, source geometry and preview scale changes',
        () async {
      final layer = MapLayer(
        id: 9103,
        name: 'dxf-test',
        kind: LayerKind.vector,
      );

      layer.dxfSourceTexts = [const DxfText(Offset(10, 20), 'Plot 123')];
      layer.dxfSourceLines = [
        [const Offset(0, 0), const Offset(10, 10)],
      ];

      final first = await KhesraSearchEngine.layersSignatureForTesting([layer]);

      layer.dxfSourceTexts[0] = const DxfText(Offset(10, 20), 'Plot 124');
      final second =
          await KhesraSearchEngine.layersSignatureForTesting([layer]);

      layer.dxfSourceLines[0][1] = const Offset(20, 20);
      final third = await KhesraSearchEngine.layersSignatureForTesting([layer]);

      layer.dxfPreviewMetersPerUnit = 2.0;
      final fourth =
          await KhesraSearchEngine.layersSignatureForTesting([layer]);

      expect(second, isNot(first));
      expect(third, isNot(second));
      expect(fourth, isNot(third));
    });

    test('retries when labels change during async indexing', () async {
      final layer = MapLayer(
        id: 9104,
        name: 'async-mutation-test',
        kind: LayerKind.vector,
      );

      layer.textLabels = [
        const MapTextLabel(
          point: LatLng(25.0, 86.0),
          text: 'Khesra 123',
        ),
      ];

      final pending = KhesraSearchEngine.indexAllKhesrasAsync([layer]);

      // The initial signature has been taken; mutate before indexing completes.
      layer.textLabels[0] = const MapTextLabel(
        point: LatLng(25.0, 86.0),
        text: 'Khesra 124',
      );

      final result = await pending;

      expect(
        result.map((item) => item.normalizedDigits),
        contains('124'),
      );
      expect(
        result.map((item) => item.normalizedDigits),
        isNot(contains('123')),
      );

      // A subsequent request must not reuse an older cached dictionary.
      layer.textLabels[0] = const MapTextLabel(
        point: LatLng(25.0, 86.0),
        text: 'Khesra 125',
      );

      final next = await KhesraSearchEngine.indexAllKhesrasAsync([layer]);

      expect(
        next.map((item) => item.normalizedDigits),
        contains('125'),
      );
    });

    test('reuses indexed labels when GPS changes and refreshes distances',
        () async {
      final layer = MapLayer(
        id: 9105,
        name: 'gps-cache-test',
        kind: LayerKind.vector,
      )
        ..textLabels = [
          const MapTextLabel(
            point: LatLng(25.0, 86.0),
            text: 'Khesra 123',
          ),
        ];
      const firstGps = LatLng(25.001, 86.001);
      const secondGps = LatLng(25.01, 86.01);
      final before = KhesraSearchEngine.indexBuildCountForTesting;

      final first = await KhesraSearchEngine.indexAllKhesrasAsync(
        [layer],
        currentGps: firstGps,
      );
      final afterFirst = KhesraSearchEngine.indexBuildCountForTesting;
      final second = await KhesraSearchEngine.indexAllKhesrasAsync(
        [layer],
        currentGps: secondGps,
      );

      expect(afterFirst, before + 1);
      expect(KhesraSearchEngine.indexBuildCountForTesting, afterFirst);
      expect(first.single.normalizedDigits, second.single.normalizedDigits);
      expect(first.single.distanceMeters, isNotNull);
      expect(second.single.distanceMeters,
          greaterThan(first.single.distanceMeters!));
    });
  });
}
