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

  Future<T> run<T>(
    CancellationToken token,
    Future<T> Function() action, {
    bool volume = false,
  }) async {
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
    try {
      token.check();
      return await action();
    } finally {
      _active--;
      if (volume) _volumes--;
      _drain();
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
