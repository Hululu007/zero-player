import 'dart:async';

/// Attempt every cleanup in dependency order, then report the first failure.
/// A timeout does not cancel a writer. Shared storage closes only after all
/// writers settle, even if the caller has already reached its deadline.
Future<void> closeResources(
  Iterable<FutureOr<void> Function()> steps, {
  Duration stepTimeout = const Duration(seconds: 2),
  Future<void> Function()? closeStorage,
}) async {
  Object? firstError;
  StackTrace? firstStack;
  final pending = <Future<void>>[];

  Future<void> attempt(
    FutureOr<void> Function() close, {
    bool storage = false,
  }) async {
    final operation = Future<void>.sync(close);
    try {
      await operation.timeout(stepTimeout);
    } catch (error, stack) {
      if (!storage && error is TimeoutException && closeStorage != null) {
        pending.add(operation.catchError((Object _) {}));
      }
      firstError ??= error;
      firstStack ??= stack;
    }
  }

  for (final close in steps) {
    await attempt(close);
  }
  if (closeStorage != null) {
    await attempt(() async {
      await Future.wait(pending);
      await closeStorage();
    }, storage: true);
  }
  if (firstError != null) Error.throwWithStackTrace(firstError!, firstStack!);
}
