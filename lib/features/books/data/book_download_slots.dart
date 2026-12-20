import 'dart:async';

import '../../../core/network/cancellation_token.dart';

/// The chapter limit applies across books. A volume holds its slot through
/// the last database batch so slow storage cannot accumulate decoded files.
final class BookDownloadSlots {
  BookDownloadSlots(this.limit);
  final int Function() limit;
  static const maxVolumes = 3;
  int _active = 0, _volumes = 0;
  final _queue = <({bool volume, Completer<void> ready})>[];

  static final _key = Object();

  // A cooldown has no request in flight. Give the slot back to other books
  // and reacquire it in FIFO order before this worker sends anything else.
  static Future<void> waitOutsideSlot(
    CancellationToken token,
    Duration? delay, {
    Set<void Function()>? wake,
    void Function()? elapsed,
  }) async {
    token.check();
    assert(delay != null || wake != null);
    final slot = Zone.current[_key] as _ChapterSlot?;
    slot?.release();
    final done = Completer<void>();
    void resume() {
      if (!done.isCompleted) done.complete();
    }

    wake?.add(resume);
    final timer = delay == null
        ? null
        : Timer(delay, () {
            elapsed?.call();
            resume();
          });
    final detach = token.listen(() {
      if (!done.isCompleted) done.completeError(const RequestCancelled());
    });
    try {
      await done.future;
    } finally {
      wake?.remove(resume);
      timer?.cancel();
      detach();
      if (slot != null && !slot.token.isCancelled && !slot.closed) {
        try {
          await slot.resume();
        } on RequestCancelled {
          // A remaining reader can outlive a paused download's slot.
          if (!slot.token.isCancelled) rethrow;
          token.check();
        }
      }
    }
    token.check();
  }

  Future<T> run<T>(
    CancellationToken token,
    Future<T> Function() action, {
    bool volume = false,
  }) async {
    await _enter(token, volume);
    final slot = volume ? null : _ChapterSlot(this, token);
    try {
      token.check();
      return await runZoned(action, zoneValues: {_key: slot});
    } finally {
      if (volume) {
        _volumes--;
        _leave();
      } else {
        slot!.closed = true;
        slot.release();
      }
    }
  }

  void _leave() {
    _active--;
    _drain();
  }

  Future<void> _enter(CancellationToken token, bool volume) async {
    token.check();
    final job = (volume: volume, ready: Completer<void>());
    _queue.add(job);
    final detach = token.listen(() {
      if (_queue.remove(job)) job.ready.completeError(const RequestCancelled());
    });
    try {
      _drain();
      await job.ready.future;
    } finally {
      detach();
    }
  }

  void _drain() {
    while (_queue.isNotEmpty && _active < limit()) {
      final next = _queue.indexWhere(
        (job) => !job.volume || _volumes < maxVolumes,
      );
      if (next == -1) break;
      final job = _queue.removeAt(next);
      if (job.volume) _volumes++;
      _active++;
      job.ready.complete();
    }
  }
}

final class _ChapterSlot {
  _ChapterSlot(this.pool, this.token);
  final BookDownloadSlots pool;
  final CancellationToken token;
  bool held = true, closed = false;
  Future<void>? _pending;

  void release() {
    if (!held) return;
    held = false;
    pool._leave();
  }

  Future<void> resume() async {
    if (closed) throw const RequestCancelled();
    if (held) return;
    await (_pending ??= pool
        ._enter(token, false)
        .then((_) {
          held = true;
          if (closed) release();
        })
        .whenComplete(() => _pending = null));
    if (closed) throw const RequestCancelled();
  }
}
