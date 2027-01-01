import 'dart:async';

/// Keeps project switches in order and lets a newer load cancel older ones.
class ProjectLoader {
  int _latest = 0;
  Future<void> _tail = Future<void>.value();

  /// Starts a new load. Every earlier ticket stops being current at once.
  int begin() => ++_latest;

  bool isCurrent(int ticket) => ticket == _latest;

  /// Waits for earlier holders. The returned function releases the lock.
  Future<void Function()> lock() async {
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    await previous;
    return done.complete;
  }

  Future<T> exclusive<T>(Future<T> Function() action) async {
    final release = await lock();
    try {
      return await action();
    } finally {
      release();
    }
  }
}

/// Loads [items] one by one. Returns false as soon as the load is superseded;
/// a result that arrives too late goes to [discard] and is never added.
Future<bool> loadWhileCurrent<T, R extends Object>({
  required Iterable<T> items,
  required bool Function() isCurrent,
  required Future<R?> Function(T item) load,
  required void Function(R result) add,
  required void Function(T item) fail,
  required void Function(R result) discard,
}) async {
  for (final item in items) {
    if (!isCurrent()) return false;
    R? result;
    try {
      result = await load(item);
    } catch (_) {
      result = null;
    }
    if (!isCurrent()) {
      if (result != null) discard(result);
      return false;
    }
    if (result == null) {
      fail(item);
    } else {
      add(result);
    }
  }
  return isCurrent();
}
