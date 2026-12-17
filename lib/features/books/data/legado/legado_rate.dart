import 'dart:async';

import '../../../../core/network/cancellation_token.dart';
import '../../../../core/network/document_client.dart';
import '../../domain/book.dart';

/// The client is shared by search, reading and download. A fresh parsing
/// worker or a temporary search host must not reset a source's window.
final _windows = Expando<Map<String, _RateWindow>>();

Future<void> waitForLegadoRate(
  DocumentClient client,
  BookSource source,
  CancellationToken token,
) {
  token.check();
  final rate = source.legado!.concurrentRate!;
  final windows = _windows[client] ??= {};
  final window = windows.putIfAbsent(source.id, _RateWindow.new);
  if (windows.length > 256) {
    windows.removeWhere((key, value) => key != source.id && value.expired);
  }
  return window.acquire(rate.count, rate.milliseconds, token);
}

final class _RateWindow {
  final _elapsed = Stopwatch();
  final _pending = <Completer<void>>{};
  Timer? _timer;
  int _used = 0;
  int _limit = 1;
  int _interval = 0;

  bool get expired =>
      _pending.isEmpty && _elapsed.elapsedMilliseconds >= _interval;

  Future<void> acquire(int count, int interval, CancellationToken token) async {
    if (_interval != interval || count != _limit) {
      _timer?.cancel();
      _timer = null;
      _interval = interval;
      _limit = count;
    }
    final ready = Completer<void>();
    _pending.add(ready);
    final detach = token.listen(() {
      if (!_pending.remove(ready)) return;
      ready.completeError(const RequestCancelled());
      if (_pending.isEmpty) {
        _timer?.cancel();
        _timer = null;
      }
    });
    try {
      _drain();
      await ready.future;
      token.check();
    } finally {
      detach();
    }
  }

  void _drain() {
    if (_timer != null || _pending.isEmpty) return;
    if (!_elapsed.isRunning || _elapsed.elapsedMilliseconds >= _interval) {
      _used = 0;
      _elapsed
        ..reset()
        ..start();
    }
    while (_used < _limit && _pending.isNotEmpty) {
      final item = _pending.first;
      _pending.remove(item);
      _used++;
      item.complete();
    }
    if (_pending.isEmpty) return;
    _timer = Timer(
      Duration(milliseconds: _interval - _elapsed.elapsedMilliseconds),
      () {
        _timer = null;
        _elapsed.stop();
        _drain();
      },
    );
  }
}
