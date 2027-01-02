import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:survey_app/dxf_expand.dart';
import 'package:survey_app/dxf_export.dart';
import 'package:survey_app/track_codec.dart';
import 'package:survey_app/vector_engine.dart';

String pairs(List<Object> v) => '${v.join('\n')}\n';

String doc(List<Object> entities, [List<Object> blocks = const []]) => pairs([
      0, 'SECTION', 2, 'BLOCKS', ...blocks, 0, 'ENDSEC', //
      0, 'SECTION', 2, 'ENTITIES', ...entities, 0, 'ENDSEC', 0, 'EOF',
    ]);

Future<CompactVectorDataset> parse(List<int> bytes) async {
  final dir = await Directory.systemTemp.createTemp('mf_dxf_');
  try {
    final file = File('${dir.path}/plan.dxf');
    await file.writeAsBytes(bytes);
    return await parseVectorPathIsolate(path: file.path, extension: 'dxf');
  } finally {
    await dir.delete(recursive: true);
  }
}

const a = LatLng(25.99, 86.46);
const b = LatLng(25.991, 86.461);
const c = LatLng(25.992, 86.462);

void main() {
  const hindi = 'खेसरा नक्शा';
  final insert = doc(
    [0, 'INSERT', 8, hindi, 2, 'ब्लॉक', 10, 1000, 20, 2000],
    [
      0, 'BLOCK', 2, 'ब्लॉक', 10, 0, 20, 0, //
      0, 'TEXT', 8, '0', 10, 1, 20, 1, 40, 2, 1, hindi,
      0, 'LINE', 8, '0', 62, 1, 420, 255, 10, 0, 20, 0, 11, 10, 21, 10,
      0, 'POINT', 8, '0', 10, 0, 20, 0,
      0, 'ENDBLK',
    ],
  );

  test('Devanagari text and layer names survive block expansion', () async {
    final skipped = <String, int>{};
    final out = utf8.decode(
        expandDxf(Uint8List.fromList(utf8.encode(insert)), skipped: skipped));
    expect(out, contains('\n1\n$hindi\n'));
    expect(out, contains('\n8\n$hindi\n'));
    expect(out, contains('\n62\n1\n420\n255\n'));
    expect(skipped, {'POINT': 1});

    final ds = await parse(utf8.encode(insert));
    expect(ds.labelTexts, contains(hindi));
    expect(ds.importWarnings.join(), contains('POINT x1'));
  });

  test('ANSI_1252 bytes are decoded, UTF-8 is unchanged', () {
    expect(decodeDxfText(Uint8List.fromList([0x93, 0xE9, 0x94])), '“é”');
    expect(decodeDxfText(Uint8List.fromList(utf8.encode(hindi))), hindi);
  });

  test('HATCH arc radius follows the drawing units', () {
    final text = pairs([
          0, 'SECTION', 2, 'HEADER', 9, r'$INSUNITS', 70, 4, 0, 'ENDSEC', //
        ]) +
        doc([
          0, 'HATCH', 8, '0', 91, 1, 92, 1, 93, 1, 72, 2, //
          10, 1000, 20, 1000, 40, 5000, 50, 0, 51, 90, 73, 1, 75, 0,
        ]);
    final out = utf8.decode(expandDxf(Uint8List.fromList(utf8.encode(text))));
    expect(out, contains('\n40\n5.0\n'));
  });

  test('a track keeps every height through save, reload and append', () {
    var saved = jsonEncode(trackRows([a, b], [51.25, null]));
    final loaded = decodeTrack(saved);
    saved =
        jsonEncode(trackRows([...loaded.points, c], [...loaded.alts, 53.5]));
    expect(decodeTrack(saved).alts, [51.25, null, 53.5]);

    final old = decodeTrack('[[25.99,86.46],[25.991,86.461]]');
    expect(old.bad, isFalse);
    expect(old.points.length, 2);
    expect(old.alts, [null, null]);
  });

  test('export then import keeps plan geometry and elevations', () async {
    final text = buildDxf(
      points: [a, b],
      names: ['खेसरा १२३', 'P2'],
      alts: [50.5, null],
      boundaries: const [],
      track: [a, b, c],
      trackAlts: [51.25, null, 53.5],
    );
    expect(text, contains(r'$ACADVER'));
    expect(text, contains('\n1\r\nAC1015\r\n'));
    expect(text, contains(r'\U+0916\U+0947\U+0938\U+0930\U+093E'));
    expect(text, isNot(contains('Z 0.000')));
    expect('Z '.allMatches(text).length, 1);

    final ds = await parse(utf8.encode(text));
    expect(ds.isLocal, isFalse);
    expect(ds.pointZ![0], closeTo(50.5, 1e-6));
    expect(ds.pointZ![1].isNaN, isTrue);
    expect(ds.lineZ!.length, 3);
    expect(ds.lineZ![0], closeTo(51.25, 1e-6));
    expect(ds.lineZ![1].isNaN, isTrue);
    expect(ds.lineZ![2], closeTo(53.5, 1e-6));
    for (final (i, want) in [a, b, c].indexed) {
      expect(ds.lod0.vertices[i * 2], closeTo(want.longitude, 1e-7));
      expect(ds.lod0.vertices[i * 2 + 1], closeTo(want.latitude, 1e-7));
    }
  });

  test('block expansion keeps 3D heights and LWPOLYLINE elevation', () async {
    final ds = await parse(utf8.encode(doc(
      [0, 'INSERT', 2, 'B', 10, 1000, 20, 2000, 30, 100],
      [
        0, 'BLOCK', 2, 'B', 10, 0, 20, 0, //
        0, 'LINE', 10, 0, 20, 0, 30, 1, 11, 10, 21, 0, 31, 2,
        0, 'LWPOLYLINE', 38, 7, 10, 0, 20, 0, 10, 10, 20, 10,
        0, 'ENDBLK',
      ],
    )));
    expect(ds.lineZ, [101, 102, 107, 107]);
  });
}
