import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/vector_engine.dart';

void main() {
  group('CAD file format detection', () {
    test('detects common binary DWG versions', () {
      expect(
        detectBinaryDwgVersion(Uint8List.fromList('AC1015'.codeUnits)),
        'AutoCAD 2000',
      );
      expect(
        detectBinaryDwgVersion(Uint8List.fromList('AC1032'.codeUnits)),
        'AutoCAD 2018+',
      );
    });

    test('does not classify ASCII DXF as binary DWG', () {
      expect(
        detectBinaryDwgVersion(
          Uint8List.fromList('0\nSECTION\n2\nHEADER\n'.codeUnits),
        ),
        isNull,
      );
    });

    test('rejects binary DWG with a useful version-specific error', () async {
      final directory = await Directory.systemTemp.createTemp('mf_cad_test_');
      try {
        final file = File('${directory.path}/drawing.dwg');
        await file.writeAsBytes('AC1015'.codeUnits);

        await expectLater(
          parseVectorPathIsolate(
            path: file.path,
            extension: 'dwg',
          ),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('AutoCAD 2000'),
                contains('ASCII DXF'),
              ),
            ),
          ),
        );
      } finally {
        await directory.delete(recursive: true);
      }
    });
  });
}
