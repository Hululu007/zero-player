import 'package:flutter/foundation.dart';
import '../../../core/network/cancellation_token.dart';
import '../domain/live_channel.dart';
import '../domain/live_health.dart';

enum ProbeScope { all, remaining, problems }

/// One dialog owns one batch. A stopped run keeps all committed results.
final class LiveProbeBatch extends ChangeNotifier {
  LiveProbeBatch(
    Iterable<LiveChannel> groups, {
    required this.check,
    this.access,
  }) : channels = List.unmodifiable(
         {
           for (final group in groups)
             for (final entry in group.entries)
               if (!entry.health.removed) entry.id: entry,
         }.values,
       );

  final List<LiveChannel> channels;
  final Future<LiveHealth> Function(LiveChannel, CancellationToken) check;
  final CancellationToken? access;
  final _latest = <String, LiveHealth>{};
  final _results = <String, LiveHealth>{};
  final _failed = <String>{};
  final _inFlight = <String>{};
  final _removed = <String>{};
  final _unavailable = <String>{};
  final _inconclusive = <String>{};
  CancellationToken? _run;
  bool _disposed = false;
  bool _started = false;

  bool get running => _run != null;
  bool get stopping => _run?.isCancelled ?? false;
  int get total => channels.length - _removed.length;
  int get completed => _results.length + _failed.length;
  int get failed => _failed.length;
  int get unavailableCount => _unavailable.length;
  int get inconclusiveCount => _inconclusive.length;
  int get responding => _results.length - unavailableCount - inconclusiveCount;
  int get problems => completed - responding;
  bool get canResume => _started && completed < total;
  Set<String> get unavailable => Set.unmodifiable(_unavailable);
  Set<String> get inconclusive => Set.unmodifiable(_inconclusive);

  String status(String id) {
    if (_removed.contains(id)) return '已移除';
    if (_inFlight.contains(id)) return '检测中';
    if (_failed.contains(id)) return '检测出错，可重试';
    return _results[id]?.availabilityLabel ?? '等待检测';
  }

  void removed(Iterable<String> ids) {
    for (final id in ids) {
      if (!_unavailable.remove(id)) continue;
      _results.remove(id);
      _removed.add(id);
    }
    _update();
  }

  void _update() {
    if (!_disposed) notifyListeners();
  }

  void stop() {
    _run?.cancel();
    _update();
  }

  Future<void> run(ProbeScope scope, int concurrency) async {
    if (_disposed || running || access?.isCancelled == true) return;
    final queue = [
      for (final c in channels)
        if (!_removed.contains(c.id) &&
            switch (scope) {
              ProbeScope.all => true,
              ProbeScope.remaining =>
                !_results.containsKey(c.id) && !_failed.contains(c.id),
              ProbeScope.problems =>
                _failed.contains(c.id) ||
                    _unavailable.contains(c.id) ||
                    _inconclusive.contains(c.id),
            })
          c,
    ];
    if (queue.isEmpty) return;
    final token = _run = CancellationToken();
    final detach = access?.listen(token.cancel);
    _started = true;
    for (final c in queue) {
      _results.remove(c.id);
      _failed.remove(c.id);
      _unavailable.remove(c.id);
      _inconclusive.remove(c.id);
    }
    var cursor = 0;
    Future<void> worker() async {
      while (!token.isCancelled && cursor < queue.length) {
        final channel = queue[cursor++];
        final id = channel.id;
        _inFlight.add(id);
        _update();
        try {
          // LiveProbe returns only after persistence. A stop during the write
          // must not put an already recorded source back in the queue.
          final last = _latest[id];
          final result = await check(
            last == null ? channel : channel.withHealth(last),
            token,
          );
          _latest[id] = result;
          _results[id] = result;
          if (result.availability == LiveAvailability.unavailable) {
            _unavailable.add(id);
          } else if (result.availability != LiveAvailability.responding) {
            _inconclusive.add(id);
          }
        } catch (_) {
          if (!token.isCancelled) _failed.add(id);
        } finally {
          _inFlight.remove(id);
          _update();
        }
      }
    }

    try {
      await Future.wait(
        List.generate(concurrency.clamp(1, queue.length), (_) => worker()),
      );
    } finally {
      detach?.call();
      _run = null;
      _update();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _run?.cancel();
    super.dispose();
  }
}
