import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/dxf_expand.dart';
import 'package:survey_app/vector_engine.dart';

String _pairs(List<Object> values) => '${values.join('\n')}\n';

List<(double, double)> _coordinates(String dxf) {
  final lines = dxf.split('\n');
  return [
    for (var i = 0; i + 3 < lines.length; i++)
      if (lines[i] == '10' && lines[i + 2] == '20')
        (
          double.parse(lines[i + 1]),
          double.parse(lines[i + 3]),
        ),
  ];
}

String _header({
  int units = 0,
  double? minX,
  double? minY,
  double? maxX,
  double? maxY,
}) =>
    _pairs([
      0,
      'SECTION',
      2,
      'HEADER',
      9,
      r'$INSUNITS',
      70,
      units,
      if (minX != null && minY != null) ...[9, r'$EXTMIN', 10, minX, 20, minY],
      if (maxX != null && maxY != null) ...[9, r'$EXTMAX', 10, maxX, 20, maxY],
      0,
      'ENDSEC',
    ]);

String _document(List<Object> entities, [List<Object> blocks = const []]) =>
    _header() +
    _pairs([
      0,
      'SECTION',
      2,
      'BLOCKS',
      ...blocks,
      0,
      'ENDSEC',
      0,
      'SECTION',
      2,
      'ENTITIES',
      ...entities,
      0,
      'ENDSEC',
      0,
      'EOF',
    ]);

Future<CompactVectorDataset> _parse(String value,
    {int zone = 45, bool north = true}) async {
  final dir = await Directory.systemTemp.createTemp('mf_dxf_units_');
  try {
    final file = File('${dir.path}/drawing.dxf');
    await file.writeAsString(value);
    return await parseVectorPathIsolate(
      path: file.path,
      extension: 'dxf',
      zone: zone,
      north: north,
    );
  } finally {
    await dir.delete(recursive: true);
  }
}

void main() {
  test('text heights and aligned points follow insert and drawing scales', () {
    final text = _header(units: 4, minX: 0, minY: 0, maxX: 4000, maxY: 5000) +
        _pairs([
          0,
          'SECTION',
          2,
          'BLOCKS',
          0,
          'BLOCK',
          2,
          'B',
          10,
          0,
          20,
          0,
          0,
          'TEXT',
          10,
          1,
          20,
          2,
          11,
          3,
          21,
          4,
          40,
          2,
          50,
          25,
          1,
          'label',
          0,
          'ENDBLK',
          0,
          'ENDSEC',
          0,
          'SECTION',
          2,
          'ENTITIES',
          0,
          'INSERT',
          2,
          'B',
          10,
          1000,
          20,
          2000,
          41,
          2,
          42,
          3,
          0,
          'TEXT',
          10,
          1000,
          20,
          1000,
          40,
          1000,
          50,
          25,
          1,
          'root',
          0,
          'ENDSEC',
          0,
          'EOF',
        ]);
    final output =
        utf8.decode(expandDxf(Uint8List.fromList(utf8.encode(text))));
    expect(output, contains('\n10\n1.002\n20\n2.006\n'));
    expect(output, contains('\n11\n1.006\n21\n2.012\n'));
    expect(output, contains('\n40\n0.006\n50\n25.0\n'));
    expect(output, contains('\n40\n1.0\n50\n25.0\n'));
  });

  test('circle and arc geometry scales in millimetres without changing angles',
      () {
    final text = _header(units: 4, minX: 0, minY: 0, maxX: 4000, maxY: 4000) +
        _pairs([
          0,
          'SECTION',
          2,
          'BLOCKS',
          0,
          'ENDSEC',
          0,
          'SECTION',
          2,
          'ENTITIES',
          0,
          'CIRCLE',
          10,
          1000,
          20,
          1000,
          40,
          500,
          0,
          'ARC',
          10,
          1000,
          20,
          1000,
          40,
          1000,
          50,
          0,
          51,
          90,
          0,
          'ENDSEC',
          0,
          'EOF',
        ]);
    final output =
        utf8.decode(expandDxf(Uint8List.fromList(utf8.encode(text))));
    final points = _coordinates(output);
    expect(points.any((p) => (p.$1 - 1.5).abs() < 1e-9 && p.$2 == 1), isTrue);
    expect(points.any((p) => p.$1 == 2 && p.$2 == 1), isTrue);
    expect(points.any((p) => (p.$1 - 1).abs() < 1e-9 && p.$2 == 2), isTrue);
  });

  test('full imperial UTM bounds cause coordinate conversion to metres',
      () async {
    const unitsPerMeter = [
      (1, 39.37007874015748),
      (2, 3.280839895013123),
    ];
    for (final (unit, factor) in unitsPerMeter) {
      final minE = 500000 * factor;
      final minN = 2900000 * factor;
      final text = _header(
            units: unit,
            minX: minE,
            minY: minN,
            maxX: minE + 100 * factor,
            maxY: minN + 100 * factor,
          ) +
          _pairs([
            0,
            'SECTION',
            2,
            'BLOCKS',
            0,
            'ENDSEC',
            0,
            'SECTION',
            2,
            'ENTITIES',
            0,
            'LINE',
            10,
            minE,
            20,
            minN,
            11,
            minE + 100 * factor,
            21,
            minN + 100 * factor,
            0,
            'ENDSEC',
            0,
            'EOF',
          ]);
      final ds = await _parse(text);
      expect(ds.isLocal, isFalse);
      expect(ds.coordSystem, 'UTM45N');
      final ll = await _parse(_pairs([
        0,
        'SECTION',
        2,
        'BLOCKS',
        0,
        'ENDSEC',
        0,
        'SECTION',
        2,
        'ENTITIES',
        0,
        'LINE',
        10,
        500000,
        20,
        2900000,
        11,
        500100,
        21,
        2900100,
        0,
        'ENDSEC',
        0,
        'EOF',
      ]));
      for (var i = 0; i < ds.lod0.vertices.length; i++) {
        expect(ds.lod0.vertices[i], closeTo(ll.lod0.vertices[i], 1e-9));
      }
    }
  });

  test('generic UTM coordinate ranges use the configured zone and hemisphere',
      () async {
    final dxf = _document([
      0,
      'LINE',
      10,
      500000,
      20,
      9000000,
      11,
      500100,
      21,
      9000100,
    ]);
    final ds = await _parse(dxf, zone: 32, north: false);
    expect(ds.isLocal, isFalse);
    expect(ds.coordSystem, 'UTM32S');
    expect(ds.lod0.vertices[0], closeTo(9, 0.01));
    expect(ds.lod0.vertices[1], closeTo(-9, 0.1));
  });

  test('paper coordinates and incomplete extents are not UTM', () async {
    final local = await _parse(_document([
      0,
      'LINE',
      10,
      10,
      20,
      20,
      11,
      5000,
      21,
      5000,
    ]));
    expect(local.isLocal, isTrue);

    final incompleteHeader =
        _header(units: 4, minX: 100000, minY: 2000000, maxX: null, maxY: null) +
            _pairs([
              0,
              'SECTION',
              2,
              'BLOCKS',
              0,
              'ENDSEC',
              0,
              'SECTION',
              2,
              'ENTITIES',
              0,
              'LINE',
              10,
              100000,
              20,
              2000000,
              11,
              100100,
              21,
              2000100,
              0,
              'ENDSEC',
              0,
              'EOF',
            ]);
    final output = utf8
        .decode(expandDxf(Uint8List.fromList(utf8.encode(incompleteHeader))));
    expect(output, contains('\n10\n100.0\n20\n2000.0\n'));
    expect((await _parse(incompleteHeader)).isLocal, isTrue);
  });
}
