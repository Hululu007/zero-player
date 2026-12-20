import 'dart:async';

import '../../../core/network/cancellation_token.dart';
import '../../../core/network/document_client.dart';
import '../domain/book.dart';
import 'book_download_retry.dart';
import 'book_download_source_health.dart';
import 'book_download_slots.dart';
import 'legado/legado_rate.dart';

/// Learned pacing is local metadata. It must never rewrite signed rules,
/// invalidate download evidence, or grant a new permission on refresh.
final class BookRequestLimits {
  BookRequestLimits({this.read, this.write});

  final Future<Object?> Function(String)? read;
  final Future<void> Function(String, Object?)? write;
  static const metadataKey = 'books_request_limits:v1';
  static const automaticWait = Duration(minutes: 1);
  static const _keep = Duration(days: 7);
  static final _clients = Expando<BookRequestLimits>();
  final _rules = <String, _Pacing>{};
  Future<void>? _loaded;
  Future<void> _writes = Future.value();

  DocumentClient? _client;
  DocumentClient attach(DocumentClient client) {
    _client = client;
    _clients[client] = this;
    return client;
  }

  static BookRequestLimits of(DocumentClient client) =>
      _clients[client] ??= (BookRequestLimits().._client = client);

  Future<({int spacing, DateTime? until})?> learned(BookSource source) async {
    if (source.kind != BookKind.text) return null;
    await (_loaded ??= _load());
    final now = DateTime.now().millisecondsSinceEpoch;
    final rule = _rules[source.id];
    if (rule == null || now - rule.at >= _keep.inMilliseconds) return null;
    return (
      spacing: rule.spacing,
      until: rule.until > now
          ? DateTime.fromMillisecondsSinceEpoch(rule.until)
          : null,
    );
  }

  Future<void> _load() async {
    try {
      final rows = await read?.call(metadataKey);
      if (rows is! Map) return;
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final entry in rows.entries.take(256)) {
        if (entry.key is! String || (entry.key as String).length > 128) {
          continue;
        }
        if (entry.value case {
          'at': final int at,
          'until': final int until,
          'spacing': final int spacing,
        }) {
          if (at > now ||
              now - at >= _keep.inMilliseconds ||
              until < at ||
              until - at > Duration.millisecondsPerDay ||
              spacing < 500 ||
              spacing > 8000) {
            continue;
          }
          _rules[entry.key as String] = _Pacing(at, until, spacing);
        }
      }
    } on Exception {
      // A damaged local preference must not disable the source's own limit.
    }
  }

  Future<void> _persist() {
    if (write == null) return Future.value();
    return _writes = _writes.then((_) async {
      try {
        await write!(metadataKey, {
          for (final entry in _rules.entries) entry.key: entry.value.toJson(),
        });
      } on Exception {
        // Keep enforcing the in-memory limit even when storage is full.
      }
    });
  }

  Future<Duration> _limited(String id, Duration? retryAfter) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final rule = _rules.remove(id) ?? _Pacing(0, 0, 500);
    // Concurrent responses to the same burst count as one incident.
    if (now >= rule.until) {
      _task?.refusals.update(id, (n) => n + 1, ifAbsent: () => 1);
      rule.spacing = now - rule.at >= _keep.inMilliseconds
          ? 500
          : (rule.spacing * 2).clamp(500, 8000);
    }
    rule.at = now;
    final requested = (retryAfter?.inMilliseconds ?? 0).clamp(
      0,
      Duration.millisecondsPerDay,
    );
    final backoff = requested > 0 ? requested : rule.spacing * 4;
    final until = now + backoff;
    if (until > rule.until) rule.until = until;
    _rules[id] = rule;
    if (_rules.length > 256) {
      final oldest = _rules.keys.firstWhere(
        (key) => _rules[key]!.until <= now,
        orElse: () => _rules.keys.first,
      );
      _rules.remove(oldest);
    }
    await _persist();
    return Duration(milliseconds: rule.until - now);
  }

  Future<void> _acquire(BookSource source, CancellationToken token) async {
    final task = _task;
    while (true) {
      token.check();
      if (task?.stopped[source.id] case final refusal?) throw refusal;
      final rule = _rules[source.id];
      final now = DateTime.now().millisecondsSinceEpoch;
      if (rule != null && now - rule.at >= _keep.inMilliseconds) {
        _rules.remove(source.id);
        continue;
      }
      if (_client != null &&
          (rule == null || rule.until <= now && rule.next <= now)) {
        final wait = waitForLegadoCapacity(
          _client!,
          source,
          token,
          checkDelay: (delay) {
            if (task != null && delay > automaticWait) {
              throw task.stopped[source.id] ??= BookDownloadSourceUnavailable(
                0,
                delay,
              );
            }
          },
        );
        if (wait != null) {
          await wait;
          continue;
        }
      }
      if (rule == null) return;
      final cooldown = rule.until - now;
      final wait = (cooldown > rule.next - now ? cooldown : rule.next - now);
      if (wait <= 0) {
        final declared = source.legado?.concurrentRate;
        final minimum = declared == null
            ? 0
            : (declared.milliseconds / declared.count).ceil();
        rule.next = now + (minimum > rule.spacing ? minimum : rule.spacing);
        return;
      }
      final delay = Duration(milliseconds: wait);
      if (cooldown > 0 && (task?.retryCount == 0 || delay > _waitLimit)) {
        throw _throttle(source.id, delay);
      }
      final stop = cooldown > 0 ? task?.onWait(delay) : null;
      try {
        await BookDownloadSlots.waitOutsideSlot(token, delay);
      } finally {
        stop?.call();
      }
    }
  }

  static Duration get _waitLimit =>
      _task == null ? const Duration(seconds: 3) : automaticWait;

  static Exception _throttle(String id, Duration delay) {
    final task = _task;
    if (task != null) {
      // The HTTP retry budget is exhausted. Do not replay a POST or
      // start a second backoff loop at the outer chapter boundary.
      return task.stopped[id] ??= BookDownloadSourceUnavailable(429, delay);
    }
    return RemoteFailure(
      FailureKind.http,
      '书源限制请求频率，请在 ${(delay.inMilliseconds + 999) ~/ 1000} 秒后重试（429）',
      status: 429,
      retryAfter: delay,
    );
  }

  Future<Document> request(
    BookSource source,
    CancellationToken token,
    Future<Document> Function() send, {
    bool retryGet = false,
  }) async {
    if (source.kind != BookKind.text) return send();
    await (_loaded ??= _load());
    final task = _task;
    var repeats = 0;
    while (true) {
      await _acquire(source, token);
      token.check();
      final previous = _rules[source.id]?.at;
      try {
        final document = await send();
        if (document.statusCode == 429) {
          // An explicit script probe owns its status and must not be replayed.
          await _limited(source.id, document.retryAfter);
        } else if (document.statusCode >= 200 &&
            document.statusCode < 300 &&
            previous == _rules[source.id]?.at) {
          // An already in-flight response cannot reset a later refusal.
          task?.refusals.remove(source.id);
        }
        return document;
      } on RemoteFailure catch (error) {
        if (error.status != 429) rethrow;
        final delay = await _limited(source.id, error.retryAfter);
        token.check();
        if (!retryGet ||
            delay > _waitLimit ||
            repeats >= (task?.retryCount ?? 1) ||
            task != null && (task.refusals[source.id] ?? 0) > task.retryCount ||
            !(takeBookThrottleRetry() ?? documentRetriesAllowed)) {
          throw _throttle(source.id, delay);
        }
        repeats++;
      }
    }
  }

  static final _taskKey = Object();
  static _Task? get _task => Zone.current[_taskKey] as _Task?;

  static Future<void> duringDownload(
    int retryCount,
    void Function() Function(Duration) onWait,
    Future<void> Function() run,
  ) => runZoned(run, zoneValues: {_taskKey: _Task(retryCount, onWait)});
}

final class _Task {
  _Task(this.retryCount, this.onWait);
  final int retryCount;
  final void Function() Function(Duration) onWait;
  // All workers share consecutive cooldown windows for this source.
  final refusals = <String, int>{};
  final stopped = <String, BookDownloadSourceUnavailable>{};
}

final class _Pacing {
  _Pacing(this.at, this.until, this.spacing);
  int at, until, spacing;
  int next = 0;

  Map<String, int> toJson() => {'at': at, 'until': until, 'spacing': spacing};
}
