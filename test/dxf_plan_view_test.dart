import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/dxf.dart';
import 'package:survey_app/dxf_plan_view.dart';
import 'package:survey_app/vector_engine.dart';

CompactVectorDataset _dataset(double shift) {
  final lineBounds = Float64List.fromList([
    shift,
    0,
    shift + 10,
    10,
  ]);
  final emptyBounds = Float64List(0);
  final tier = VectorLodTier(
    vertices: Float64List.fromList([
      shift,
      0,
      shift + 10,
      10,
    ]),
    lineStarts: Int32List.fromList([0, 2]),
  );

  return CompactVectorDataset(
    styles: const [VectorStyle(argb: 0xFFFFFFFF)],
    styleIds: Uint16List.fromList([0]),
    closedFlags: Uint8List.fromList([0]),
    lod0: tier,
    lod1: tier,
    lod2: tier,
    lineBounds: lineBounds,
    lineIndex: SpatialBoundsIndex.fromBounds(lineBounds),
    pointCoords: Float64List(0),
    pointStyleIds: Uint16List(0),
    labelCoords: Float64List(0),
    labelTexts: const [],
    labelColors: Int32List(0),
    labelIndex: SpatialBoundsIndex.fromBounds(emptyBounds),
    minX: shift,
    minY: 0,
    maxX: shift + 10,
    maxY: 10,
    isLocal: true,
    coordSystem: 'LOCAL',
    rawVertexCount: 2,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('renders a valid PNG overview for a simple CAD line', () async {
    final png = await renderDxfOverviewPng(
      _dataset(0),
      color: Colors.cyan,
      longSide: 256,
    );

    expect(png, isNotNull);
    expect(png!.length, greaterThan(8));
    expect(png.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
  });

  testWidgets('replaces the cached plan image when the dataset changes',
      (tester) async {
    final controller = TransformationController();
    addTearDown(controller.dispose);

    Widget view(CompactVectorDataset dataset) => MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 320,
              height: 240,
              child: DxfPlanView(
                dataset: dataset,
                controller: controller,
                viewport: const Size(320, 240),
              ),
            ),
          ),
        );

    await tester.pumpWidget(view(_dataset(0)));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();

    await tester.pumpWidget(view(_dataset(100)));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(DxfPlanView), findsOneWidget);
  });
}
