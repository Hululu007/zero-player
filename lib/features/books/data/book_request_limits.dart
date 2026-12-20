import 'dart:async';

import '../../../core/network/cancellation_token.dart';
import '../../../core/network/document_client.dart';
import '../../settings/domain/book_parallelism.dart';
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

  final _ramps = <String, _Ramp>{};

  Future<_Ramp?> _acquire(BookSource source, CancellationToken token) async {
    while (true) {
      final task = _task;
      token.check();
      final refusal =
          task?.stopped[source.id] ?? task?.health?.unavailable(source.id);
      if (refusal != null) throw refusal;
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
          checkDelay: (delay) => _checkLocalDelay(source.id, delay),
        );
        if (wait != null) {
          await wait;
          continue;
        }
      }
      final cooldown = (rule?.until ?? 0) - now;
      final next = (rule?.next ?? 0) - now;
      final wait = cooldown > next ? cooldown : next;
      if (wait <= 0) {
        final declared = source.legado?.concurrentRate;
        _Ramp? ramp;
        if (declared == null &&
            (task != null || BookTransferRetries.current != null)) {
          if (_ramps.length >= 256) {
            _ramps.removeWhere((id, entry) => entry.idle);
          }
          ramp = _ramps.putIfAbsent(source.id, _Ramp.new);
          if (!ramp.enter()) {
            await BookDownloadSlots.waitOutsideSlot(
              token,
              null,
              wake: ramp.wake,
            );
            continue;
          }
        }
        if (rule == null) return ramp;
        final minimum = declared == null
            ? 0
            : (declared.milliseconds / declared.count).ceil();
        rule.next = now + (minimum > rule.spacing ? minimum : rule.spacing);
        return ramp;
      }
      final delay = Duration(milliseconds: wait);
      if (cooldown <= 0) _checkLocalDelay(source.id, delay);
      if (cooldown > 0 && (task?.retryCount == 0 || delay > _waitLimit)) {
        throw _throttle(source.id, delay);
      }
      final stop = cooldown > 0 ? task?.onWait(delay) : null;
      try {
        await BookDownloadSlots.waitOutsideSlot(
          token,
          delay,
          wake: _task?.waiting,
        );
      } finally {
        stop?.call();
      }
    }
  }

  static void _checkLocalDelay(String id, Duration delay) {
    if (delay <= automaticWait) return;
    final task = _task;
    final refusal = BookDownloadSourceUnavailable(0, delay);
    if (task != null) throw task.stopped[id] ??= refusal;
    throw RemoteFailure(
      FailureKind.invalid,
      '${refusal.message}，请在 ${(delay.inMilliseconds + 999) ~/ 1000} 秒后重试',
    );
  }

  static Duration get _waitLimit =>
      _task == null ? const Duration(seconds: 3) : automaticWait;

  static Exception _throttle(String id, Duration delay) {
    final task = _task;
    if (task != null) {
      // The HTTP retry budget is exhausted. Do not replay a POST or
      // start a second backoff loop at the outer chapter boundary.
      final error = task.stopped[id] ??= BookDownloadSourceUnavailable(
        429,
        delay,
      );
      for (final resume in task.waiting) {
        resume();
      }
      return error;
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
    var repeats = 0;
    while (true) {
      final ramp = await _acquire(source, token);
      final generation = ramp?.generation;
      var success = false, failed = false, released = false;
      final previous = _rules[source.id]?.at;
      try {
        token.check();
        if (!retryGet) BookTransferRetries.markUnsafe();
        final document = BookTransferRetries.current == null
            ? await send()
            : await withoutDocumentRetries(send);
        success = document.statusCode >= 200 && document.statusCode < 300;
        failed =
            document.statusCode == 429 ||
            document.statusCode == 403 ||
            document.statusCode >= 500;
        if (document.statusCode == 429) {
          // An explicit script probe owns its status and must not be replayed.
          await _limited(source.id, document.retryAfter);
        } else if (document.statusCode >= 200 &&
            document.statusCode < 300 &&
            previous == _rules[source.id]?.at) {
          // An already in-flight response cannot reset a later refusal.
          _task?.refusals.remove(source.id);
        }
        return document;
      } on RemoteFailure catch (error) {
        failed =
            error.kind == FailureKind.network ||
            error.kind == FailureKind.timeout ||
            error.status == 403 ||
            error.status == 429 ||
            (error.status ?? 0) >= 500;
        // Shared interactive reads retain one GET retry. Re-enter admission
        // instead of letting DocumentClient send inside a closed window.
        if (error.status != 429) {
          final delay = error.retryAfter ?? const Duration(milliseconds: 400);
          if (BookTransferRetries.current != null &&
              _task == null &&
              documentRetriesAllowed &&
              retryGet &&
              repeats == 0 &&
              delay <= const Duration(seconds: 3) &&
              (error.kind == FailureKind.network ||
                  error.kind == FailureKind.timeout ||
                  const {502, 503, 504}.contains(error.status))) {
            repeats++;
            ramp?.leave(generation!, success: false, failed: failed);
            released = true;
            await BookDownloadSlots.waitOutsideSlot(
              token,
              delay,
              wake: _task?.waiting,
            );
            continue;
          }
          rethrow;
        }
        final task = _task;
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
      } finally {
        if (!released) {
          ramp?.leave(generation!, success: success, failed: failed);
        }
      }
    }
  }

  static final _taskKey = Object();
  static _Task? get _task {
    final transfer = BookTransferRetries.current;
    return (transfer == null ? Zone.current : transfer.downloadZone)?[_taskKey]
        as _Task?;
  }

  static Future<void> duringDownload(
    int retryCount,
    void Function() Function(Duration) onWait,
    Future<void> Function() run, {
    BookDownloadSourceHealth? health,
  }) =>
      runZoned(run, zoneValues: {_taskKey: _Task(retryCount, onWait, health)});
}

final class _Task {
  _Task(this.retryCount, this.onWait, this.health);
  final BookDownloadSourceHealth? health;
  final int retryCount;
  final void Function() Function(Duration) onWait;
  // All workers share consecutive cooldown windows for this source.
  final refusals = <String, int>{};
  final stopped = <String, BookDownloadSourceUnavailable>{};
  final waiting = <void Function()>{};
}

final class _Pacing {
  _Pacing(this.at, this.until, this.spacing);
  int at, until, spacing;
  int next = 0;

  Map<String, int> toJson() => {'at': at, 'until': until, 'spacing': spacing};
}

/// Add one request per clean window. Responses from a previous window
/// cannot immediately undo a decrease, even across simultaneous books.
final class _Ramp {
  final wake = <void Function()>{};
  final _idle = Stopwatch();
  int generation = 0, _active = 0, _limit = 2, _clean = 0;
  bool get idle => _active == 0 && wake.isEmpty;

  bool enter() {
    if (idle && _idle.elapsed >= const Duration(minutes: 1)) {
      _limit = 2;
      _clean = 0;
    }
    if (_active >= _limit) return false;
    _active++;
    return true;
  }

  void leave(int started, {required bool success, required bool failed}) {
    _active--;
    if (failed) {
      _limit = (_limit + 1) ~/ 2;
      _clean = 0;
      generation++;
    } else if (success && started == generation && ++_clean >= _limit) {
      if (_limit < BookPool.origin.maximum) _limit++;
      _clean = 0;
    }
    if (_active == 0) {
      _idle
        ..reset()
        ..start();
    }
    if (_active >= _limit) return;
    for (final ready in wake) {
      ready();
    }
  }
}
