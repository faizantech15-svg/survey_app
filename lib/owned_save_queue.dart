/// Serialized saves that can never write one project's data under another.
class OwnedSaveQueue {
  Future<void> _tail = Future<void>.value();

  /// Project whose data is fully loaded in memory; null while loading.
  String? owner;

  /// Completes when every queued write has finished. Never completes with error.
  Future<void> get idle => _tail;

  /// [capture] runs synchronously, so [write] gets the data as it was when the
  /// save was requested. Nothing happens unless [project] is both the active
  /// and the loaded project. A failed write is reported to its own caller and
  /// does not block later writes.
  Future<void> save<T>({
    required String project,
    required String activeProject,
    required T Function() capture,
    required Future<void> Function(T snapshot) write,
  }) {
    if (project != activeProject || project != owner) {
      return Future<void>.value();
    }
    final snapshot = capture();
    final result = _tail.then((_) => write(snapshot));
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }
}
