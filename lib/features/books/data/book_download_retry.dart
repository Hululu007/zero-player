import 'dart:async';
import 'dart:io';
import 'dart:math';

import '../../../core/network/cancellation_token.dart';
import '../../../core/network/document_client.dart';
import '../../../core/network/request_scheduler.dart';
import '../domain/book_download_plan.dart';
import 'book_download_source_health.dart';

final _jitter = Random();

final _chapterBudget = Object();

/// A paced GET shares the chapter's retry budget with network errors and
/// continuation pages. Null means the caller does not own a chapter budget.
bool? takeBookThrottleRetry() {
  final budget = Zone.current[_chapterBudget] as _RetryBudget?;
  if (budget == null) return null;
  if (budget.attempt >= budget.limit) return false;
  budget.attempt++;
  return true;
}

Future<void> retryBookChapter(
  CancellationToken token,
  int retryCount,
  Future<void> Function() download,
) {
  final budget = _RetryBudget(
    retryCount.clamp(0, BookDownloadPlan.maxRetryCount),
  );
  return withoutDocumentRetries(
    () => runZoned(
      () => withRequestPriority(
        RequestPriority.background,
        () => budget.run(token, download),
      ),
      zoneValues: {_chapterBudget: budget},
    ),
  );
}

/// Keep already parsed pages on a transient GET failure. The outer chapter
/// attempt and continuation GETs spend the same finite download retry budget.
/// Interactive reads retain DocumentClient's own retry policy.
Future<T> retryBookPage<T>(
  CancellationToken token,
  Future<T> Function() fetch,
) {
  final budget = Zone.current[_chapterBudget] as _RetryBudget?;
  return budget == null ? fetch() : budget.run(token, fetch);
}

final class _RetryBudget {
  _RetryBudget(this.limit);
  final int limit;
  int attempt = 0;

  Future<T> run<T>(CancellationToken token, Future<T> Function() action) async {
    while (true) {
      token.check();
      try {
        return await action();
      } on Exception catch (error) {
        token.check();
        if (attempt >= limit || !_transient(error)) rethrow;
        final requested = error is RemoteFailure ? error.retryAfter : null;
        if (requested != null && requested > const Duration(seconds: 30)) {
          rethrow;
        }
        final backoff = Duration(
          milliseconds: (250 << attempt++) + _jitter.nextInt(150),
        );
        await _wait(
          requested != null && requested > backoff ? requested : backoff,
          token,
        );
      }
    }
  }
}

bool _transient(Exception error) => switch (error) {
  RemoteFailure(:final kind, :final status) =>
    kind == FailureKind.network ||
        kind == FailureKind.timeout ||
        retryableBookThrottle(error) ||
        status == 408 ||
        status == 425 ||
        status != null &&
            status >= 500 &&
            status <= 599 &&
            status != 501 &&
            status != 505,
  SocketException() || TimeoutException() => true,
  _ => false,
};

Future<void> waitForBookSource(
  BookDownloadSourceHealth health,
  String sourceId,
  CancellationToken token,
) async {
  while (health.unavailable(sourceId) == null) {
    token.check();
    final remaining = health.remainingDelay(sourceId);
    if (remaining <= Duration.zero) return;
    await _wait(remaining, token);
  }
}

Future<void> _wait(Duration duration, CancellationToken token) async {
  final done = Completer<void>();
  final timer = Timer(duration, done.complete);
  final unlink = token.listen(() {
    if (!done.isCompleted) done.completeError(const RequestCancelled());
  });
  try {
    await done.future;
  } finally {
    timer.cancel();
    unlink();
  }
}
