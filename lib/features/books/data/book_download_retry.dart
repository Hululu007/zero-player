import 'dart:async';
import 'dart:io';
import 'dart:math';

import '../../../core/network/cancellation_token.dart';
import '../../../core/network/document_client.dart';
import '../../../core/network/request_scheduler.dart';
import '../domain/book_download_plan.dart';
import 'book_download_source_health.dart';
import 'book_download_slots.dart';

final _jitter = Random();

final _chapterBudget = Object();

BookRetryBudget? get _ownBudget =>
    Zone.current[_chapterBudget] as BookRetryBudget?;
BookRetryBudget? get _currentBudget => BookTransferRetries.current == null
    ? _ownBudget
    : BookTransferRetries.current!.budget;

/// A reader may start the transfer before a download joins. Remember unsafe
/// sends even in that order. A POST followed by a failed GET cannot be
/// replayed by the outer chapter worker.
final class BookTransferRetries {
  static final _key = Object();
  static BookTransferRetries? get current =>
      Zone.current[_key] as BookTransferRetries?;
  final _budgets = <BookRetryBudget, Zone>{};
  bool _unsafe = false;
  BookRetryBudget? get budget {
    BookRetryBudget? smallest;
    for (final b in _budgets.keys) {
      if (smallest == null ||
          b.limit - b.attempt < smallest.limit - smallest.attempt) {
        smallest = b;
      }
    }
    return smallest;
  }

  Zone? get downloadZone => _budgets[budget];

  void Function() subscribe() {
    final item = _ownBudget;
    if (item == null) return () {};
    if (_unsafe) item.replaySafe = false;
    _budgets[item] = Zone.current;
    return () => _budgets.remove(item);
  }

  static void markUnsafe() {
    _ownBudget?.replaySafe = false;
    final shared = current;
    if (shared == null) return;
    shared._unsafe = true;
    for (final item in shared._budgets.keys) {
      item.replaySafe = false;
    }
  }

  Future<T> run<T>(Future<T> Function() fetch) =>
      runZoned(fetch, zoneValues: {_key: this});
}

/// A paced GET shares the chapter's retry budget with network errors and
/// continuation pages. Null means the caller does not own a chapter budget.
bool? takeBookThrottleRetry() {
  final budget = _currentBudget;
  if (budget == null) return null;
  if (budget.attempt >= budget.limit) return false;
  budget.spend();
  return true;
}

Future<void> retryBookChapter(
  CancellationToken token,
  int retryCount,
  Future<void> Function() download, {
  BookRetryBudget? queued,
}) {
  final budget = queued ?? BookRetryBudget(retryCount);
  return withoutDocumentRetries(
    () => runZoned(
      () => withRequestPriority(
        RequestPriority.background,
        () => queued == null ? budget.run(token, download) : download(),
      ),
      zoneValues: {_chapterBudget: budget},
    ),
  );
}

/// Keep already parsed pages on a transient GET failure. The outer chapter
/// attempt and continuation GETs spend the same finite download retry budget.
/// Interactive reads retain one GET retry at the request boundary.
Future<T> retryBookPage<T>(
  CancellationToken token,
  Future<T> Function() fetch,
) {
  final budget = _currentBudget;
  return budget == null ? fetch() : budget.run(token, fetch);
}

final class BookRetryBudget {
  BookRetryBudget(int count)
    : limit = count.clamp(0, BookDownloadPlan.maxRetryCount);
  final int limit;
  int attempt = 0;

  bool replaySafe = true;

  void spend() {
    final transfer = BookTransferRetries.current;
    if (transfer == null || !transfer._budgets.containsKey(this)) {
      attempt++;
      return;
    }
    for (final item in transfer._budgets.keys) {
      item.attempt++;
    }
  }

  Duration? nextDelay(Exception error) {
    if (!replaySafe || attempt >= limit || !_transient(error)) return null;
    final requested = error is RemoteFailure ? error.retryAfter : null;
    if (requested != null && requested > const Duration(seconds: 30)) {
      return null;
    }
    final backoff = Duration(
      milliseconds: (250 << attempt) + _jitter.nextInt(150),
    );
    spend();
    return requested != null && requested > backoff ? requested : backoff;
  }

  Future<T> run<T>(CancellationToken token, Future<T> Function() action) async {
    while (true) {
      token.check();
      try {
        return await action();
      } on Exception catch (error) {
        token.check();
        final transfer = BookTransferRetries.current;
        final delay = transfer == null
            ? nextDelay(error)
            : transfer.budget?.nextDelay(error);
        if (delay == null) rethrow;
        await BookDownloadSlots.waitOutsideSlot(token, delay);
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
    await BookDownloadSlots.waitOutsideSlot(token, remaining);
  }
}
