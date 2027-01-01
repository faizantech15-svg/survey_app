import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/data_safety.dart';
import 'package:survey_app/owned_save_queue.dart';

void main() {
  test('failed write does not block the next one', () async {
    final queue = OwnedSaveQueue()..owner = 'A';
    final written = <int>[];
    final first = queue.save<int>(
      project: 'A',
      activeProject: 'A',
      capture: () => 1,
      write: (_) async => throw StateError('disk full'),
    );
    final second = queue.save<int>(
      project: 'A',
      activeProject: 'A',
      capture: () => 2,
      write: (v) async => written.add(v),
    );
    await expectLater(first, throwsStateError);
    await second;
    expect(written, [2]);
  });

  test('writes keep order and use the data captured at call time', () async {
    final queue = OwnedSaveQueue()..owner = 'A';
    final gate = Completer<void>();
    final data = <String>['old'];
    final written = <String>[];
    final first = queue.save<String>(
      project: 'A',
      activeProject: 'A',
      capture: () => data.join(','),
      write: (v) async {
        await gate.future;
        written.add(v);
      },
    );
    data.add('new');
    final second = queue.save<String>(
      project: 'A',
      activeProject: 'A',
      capture: () => data.join(','),
      write: (v) async => written.add(v),
    );
    gate.complete();
    await Future.wait([first, second]);
    expect(written, ['old', 'old,new']);
  });

  test('stale or still-loading project is never written', () async {
    final queue = OwnedSaveQueue()..owner = 'A';
    var writes = 0;
    Future<void> save(String project, String active) => queue.save<int>(
          project: project,
          activeProject: active,
          capture: () => 0,
          write: (_) async => writes++,
        );
    await save('A', 'B'); // old timer firing after a switch
    await save('B', 'B'); // B not loaded yet
    expect(writes, 0);
  });

  test('deleting a journal stops old points returning', () {
    final dir = Directory.systemTemp.createTempSync('journal');
    addTearDown(() {
      Journal.dir = null;
      dir.deleteSync(recursive: true);
    });
    Journal.dir = dir.path;
    Journal.append('A', {'name': 'P1'});
    Journal.delete('A');
    expect(Journal.read('A'), isEmpty);
  });
}
