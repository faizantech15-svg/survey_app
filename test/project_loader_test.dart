import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/owned_save_queue.dart';
import 'package:survey_app/project_loader.dart';

/// Same order of steps as the app: switch under the lock, then load.
class Harness {
  final store = <String, List<String>>{
    'A': ['a1'],
    'B': ['b1', 'b2'],
    'C': ['c1', 'c2'],
    'D': ['d1'],
  };
  final gates = <String, Completer<void>>{};
  final memory = <String>[];
  final discarded = <String>[];
  final loader = ProjectLoader();
  final saves = OwnedSaveQueue();
  String active = '';

  Completer<void> hold(String item) => gates[item] = Completer<void>();

  Future<void> save(String project) => saves.save<List<String>>(
        project: project,
        activeProject: active,
        capture: () => List<String>.of(memory),
        write: (data) async => store[project] = data,
      );

  Future<void> open(String name) async {
    final ticket = loader.begin();
    final switched = await loader.exclusive(() async {
      if (!loader.isCurrent(ticket)) return false;
      await save(active);
      active = name;
      return true;
    });
    if (!switched) return;
    saves.owner = null;
    memory.clear();
    final complete = await loadWhileCurrent<String, String>(
      items: List<String>.of(store[name]!),
      isCurrent: () => loader.isCurrent(ticket),
      load: (item) async {
        await gates[item]?.future;
        return item;
      },
      add: memory.add,
      fail: (_) {},
      discard: discarded.add,
    );
    if (complete) saves.owner = name;
  }
}

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  late Harness app;

  setUp(() => app = Harness());

  test('opening C while B loads keeps B out of C', () async {
    final gate = app.hold('b1');
    final b = app.open('B');
    await settle();
    await app.open('C');
    gate.complete();
    await b;
    expect(app.memory, ['c1', 'c2']);
    expect(app.discarded, ['b1']);
    await app.save('C');
    expect(app.store['C'], ['c1', 'c2']);
    expect(app.store['B'], ['b1', 'b2']);
  });

  test('reloading C while the old B load is pending', () async {
    final gate = app.hold('b1');
    final b = app.open('B');
    await settle();
    await app.open('C');
    await app.open('C');
    gate.complete();
    await b;
    expect(app.memory, ['c1', 'c2']);
    expect(app.store['C'], ['c1', 'c2']);
  });

  test('three projects opened back to back end on the last one', () async {
    await Future.wait([app.open('B'), app.open('C'), app.open('D')]);
    expect(app.active, 'D');
    expect(app.memory, ['d1']);
    expect(app.saves.owner, 'D');
    expect(app.store['B'], ['b1', 'b2']);
    expect(app.store['C'], ['c1', 'c2']);
  });

  test('a pending save of the old project cannot touch the new one', () async {
    await app.open('B');
    final gate = Completer<void>();
    final pending = app.saves.save<List<String>>(
      project: 'B',
      activeProject: app.active,
      capture: () => List<String>.of(app.memory),
      write: (data) async {
        await gate.future;
        app.store['B'] = data;
      },
    );
    final c = app.open('C');
    gate.complete();
    await Future.wait([pending, c]);
    await app.save('B');
    expect(app.store['B'], ['b1', 'b2']);
    expect(app.store['C'], ['c1', 'c2']);
  });

  test('single load and reload work as before', () async {
    await app.open('B');
    app.memory.add('b3');
    await app.save('B');
    await app.open('B');
    expect(app.memory, ['b1', 'b2', 'b3']);
    expect(app.saves.owner, 'B');
  });

  test('a failed item is reported and the rest still load', () async {
    final added = <String>[];
    final failed = <String>[];
    final complete = await loadWhileCurrent<String, String>(
      items: ['x', 'bad', 'y'],
      isCurrent: () => true,
      load: (item) async {
        if (item == 'bad') throw StateError('broken');
        return item;
      },
      add: added.add,
      fail: failed.add,
      discard: (_) {},
    );
    expect(complete, isTrue);
    expect(added, ['x', 'y']);
    expect(failed, ['bad']);
  });

  test('a failing switch releases the lock', () async {
    final loader = ProjectLoader();
    await expectLater(
      loader.exclusive<void>(() async => throw StateError('disk full')),
      throwsStateError,
    );
    expect(await loader.exclusive(() async => 1), 1);
  });
}
