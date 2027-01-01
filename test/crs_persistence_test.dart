import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:survey_app/crs_record.dart';
import 'package:survey_app/map_page.dart';
import 'package:survey_app/survey_settings.dart';
import 'package:survey_app/vector_engine.dart';

String dxf(num x1, num y1, num x2, num y2) => '0\nSECTION\n2\nENTITIES\n'
    '0\nLINE\n8\n0\n10\n$x1\n20\n$y1\n11\n$x2\n21\n$y2\n'
    '0\nENDSEC\n0\nEOF\n';

void main() {
  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('mf_crs_');
    SurveySettings.zone = 45;
  });
  tearDown(() async {
    SurveySettings.zone = 45;
    await dir.delete(recursive: true);
  });

  Future<String> write(String text) async =>
      (await File('${dir.path}/plan.dxf').writeAsString(text)).path;

  Future<CompactVectorDataset> reopen(Map<String, dynamic> record) {
    final crs = savedLayerCrs(record);
    return parseVectorPathIsolate(
      path: record['path'] as String,
      extension: 'dxf',
      zone: crs.zone,
      north: crs.north,
      allowSmallWgs84: crs.smallWgs84,
    );
  }

  test('a saved 45N layer does not move after switching to zone 44', () async {
    final path = await write(dxf(450000, 2850000, 450100, 2850100));
    final first = await parseVectorPathIsolate(path: path, extension: 'dxf');
    final layer = MapLayer(id: 1, name: 'plan.dxf', kind: LayerKind.vector)
      ..sourcePath = path
      ..coordSystem = first.coordSystem;
    final record = mapLayerToProjectJson(layer)!;
    expect(record['zone'], 45);
    expect(record['hemisphere'], 'N');

    SurveySettings.zone = 44;
    final again = await reopen(record);
    expect(again.lod0.vertices, first.lod0.vertices);
  });

  test('an old record without zone opens as 45N', () async {
    final path = await write(dxf(450000, 2850000, 450100, 2850100));
    final first = await parseVectorPathIsolate(path: path, extension: 'dxf');
    SurveySettings.zone = 44;
    final again = await reopen({'path': path});
    expect(again.lod0.vertices, first.lod0.vertices);
  });

  test('a small local drawing is LOCAL, coordinates in India stay WGS84',
      () async {
    final local = await parseVectorPathIsolate(
        path: await write(dxf(10, 20, 14, 23)), extension: 'dxf');
    expect(local.isLocal, isTrue);
    final geo = await parseVectorPathIsolate(
        path: await write(dxf(85.1, 25.5, 85.2, 25.6)), extension: 'dxf');
    expect(geo.isLocal, isFalse);
  });

  test('old and saved WGS84 classifications are kept', () async {
    final path = await write(dxf(10, 20, 14, 23));
    expect((await reopen({'path': path})).isLocal, isFalse);
    expect((await reopen({'path': path, 'zone': 45, 'crs': 'WGS84'})).isLocal,
        isFalse);
    expect((await reopen({'path': path, 'zone': 45})).isLocal, isTrue);
  });

  test('khesra lookup uses the map georeference', () {
    const a = LatLng(25.99, 86.46);
    final b = offsetByMetres(a, const Offset(100, 0));
    final layer = MapLayer(id: 1, name: 'plan', kind: LayerKind.vector)
      ..dxfControlPairs.addAll([
        const DxfControlPair(source: Offset.zero, target: a),
        DxfControlPair(source: const Offset(100, 0), target: b),
      ]);
    final got = layerGeorefMapper(layer)!(const Offset(50, 50));
    final want = offsetByMetres(a, const Offset(50, 50));
    expect(got.latitude, closeTo(want.latitude, 1e-7));
    expect(got.longitude, closeTo(want.longitude, 1e-7));
  });
}
