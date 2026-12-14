/// Runs lazily so queued operations have not opened connections or started
/// their own timeout. Callers retain ownership of cancellation and errors.
Future<void> runTaskWorkers<T>(
  List<T> tasks,
  int limit,
  Future<void> Function(T item) run,
) async {
  if (tasks.isEmpty) return;
  var cursor = 0;
  Future<void> worker() async {
    while (cursor < tasks.length) {
      await run(tasks[cursor++]);
    }
  }

  await Future.wait(
    List.generate(limit.clamp(1, tasks.length), (_) => worker()),
  );
}
