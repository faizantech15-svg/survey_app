import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/owned_save_queue.dart';
import 'package:survey_app/project_archive.dart';

void main() {
  test('rapid project switch keeps queued writes bound to their snapshots',
      () async {
    final queue = OwnedSaveQueue()..owner = 'A';
    final gate = Completer<void>();
    final state = <String>['A-at-submit'];
    final written = <(String, String)>[];

    final pendingA = queue.save<List<String>>(
      project: 'A',
      activeProject: 'A',
      capture: () => List.of(state),
      write: (snapshot) async {
        await gate.future;
        written.add(('A', snapshot.single));
      },
    );
    state
      ..clear()
      ..add('B-loaded');
    queue.owner = 'B';
    final staleA = queue.save<List<String>>(
      project: 'A',
      activeProject: 'B',
      capture: () => List.of(state),
      write: (snapshot) async => written.add(('A', snapshot.single)),
    );
    final pendingB = queue.save<List<String>>(
      project: 'B',
      activeProject: 'B',
      capture: () => List.of(state),
      write: (snapshot) async => written.add(('B', snapshot.single)),
    );
    gate.complete();
    await Future.wait([pendingA, staleA, pendingB]);

    expect(written, [('A', 'A-at-submit'), ('B', 'B-loaded')]);
  });

  test('a failed partial save can be retried and committed', () async {
    var stored = 'previous';
    var attempts = 0;
    final queue = RevisionSaveQueue<String>((snapshot, _) async {
      attempts++;
      if (attempts == 1) {
        stored = 'partial';
        throw StateError('interrupted');
      }
      stored = snapshot;
    });

    await expectLater(queue.save('replacement'), throwsStateError);
    expect(stored, 'partial');
    await queue.save('replacement');

    expect(stored, 'replacement');
    expect(queue.committedRevision, 2);
  });
}
