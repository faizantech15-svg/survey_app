import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/project_archive.dart';

void main() {
  test('mfplus-project-v2 archive round trips project state and attachments',
      () {
    final original = ProjectArchive(
      projectId: 'field-01',
      state: {
        'points': [
          {'id': 'P1', 'easting': 500000.0}
        ],
        'tracks': [],
        'attributes': {'owner': 'भूमि सर्वेक्षण'},
        'markerStyles': {
          'P1': {'color': '#ff0000', 'icon': 'pin'}
        },
        'layers': [
          {'id': 'cad-1', 'path': 'attachments/site.dxf'}
        ],
        'recordedFeatures': [
          {'type': 'Polygon'}
        ],
        'georeferencing': [
          {
            'pixel': [10, 20],
            'utm': [500000, 2900000]
          }
        ],
        'calibration': {'scale': 1.0},
        'settings': {'crs': 'WGS84 / UTM 45N'},
      },
      attachments: {
        'site.dxf': Uint8List.fromList([1, 2, 3, 4])
      },
    );
    final restored = ProjectArchive.decode(original.encode());
    expect(restored.projectId, original.projectId);
    expect(restored.state, original.state);
    expect(restored.attachments['site.dxf'], [1, 2, 3, 4]);
  });

  test('never writes a backup that could not be restored', () {
    final archive = ProjectArchive(
      projectId: 'big',
      state: const {},
      attachments: {
        for (var i = 0; i < ProjectArchive.maxFiles; i++)
          'f$i': Uint8List.fromList([1]),
      },
    );
    expect(archive.encode, throwsFormatException);
  });

  test('rejects non-v2 archives', () {
    expect(() => ProjectArchive.decode([1, 2, 3]), throwsFormatException);
  });

  test('revision save queue commits writes in submission order', () async {
    final writes = <int>[];
    final gate = Completer<void>();
    final queue = RevisionSaveQueue<int>((value, revision) async {
      if (revision == 1) await gate.future;
      writes.add(value);
    });
    final first = queue.save(10);
    final second = queue.save(20);
    gate.complete();
    await Future.wait([first, second]);
    expect(writes, [10, 20]);
    expect(queue.committedRevision, 2);
  });
}
