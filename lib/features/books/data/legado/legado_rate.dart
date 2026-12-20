import '../../../../core/network/cancellation_token.dart';
import '../../../../core/network/document_client.dart';
import '../../domain/book.dart';
import '../../domain/legado_source.dart';
import '../book_download_slots.dart';

typedef _Rate = ({int count, int milliseconds});
final _windows = Expando<Map<String, _RateWindow>>();

_RateWindow _window(DocumentClient client, BookSource source) {
  final windows = _windows[client] ??= {};
  final window = windows.putIfAbsent(source.id, _RateWindow.new);
  if (windows.length > 256) {
    windows.removeWhere((key, value) => key != source.id && value.expired);
  }
  return window;
}

/// Only the reviewed worker bridge can publish changes. Keep both counters:
/// a faster script setting must never reset or replace the declared ceiling.
void updateLegadoRate(DocumentClient client, BookSource source, String value) {
  final rate = LegadoSource.parseRate(value);
  if (source.kind != BookKind.text ||
      source.legado?.concurrentRate == null ||
      rate == null) {
    return;
  }
  _window(client, source).update(rate);
}

/// Null means admission was synchronous. After any wait the caller checks
/// server cooldown and local capacity again before consuming either quota.
Future<void>? waitForLegadoCapacity(
  DocumentClient client,
  BookSource source,
  CancellationToken token, {
  void Function(Duration)? checkDelay,
}) {
  token.check();
  final rate = source.legado?.concurrentRate;
  if (rate == null) return null;
  return _window(client, source).tryEnter(rate, token, checkDelay);
}

Future<void> waitForLegadoRate(
  DocumentClient client,
  BookSource source,
  CancellationToken token,
) async {
  while (true) {
    final wait = waitForLegadoCapacity(client, source, token);
    if (wait == null) return;
    await wait;
  }
}

final class _RateWindow {
  final _clock = Stopwatch()..start();
  int _floor = 0;
  int get now =>
      _clock.elapsedMilliseconds > _floor ? _clock.elapsedMilliseconds : _floor;
  final declared = _Counter();
  _Counter? script;
  final wake = <void Function()>{};

  bool get expired =>
      wake.isEmpty && declared.until <= now && (script?.until ?? 0) <= now;

  void update(_Rate rate) {
    final counter = script ??= _Counter()
      ..start = declared.start ?? now
      ..used = declared.used;
    counter.rate = rate;
    for (final resume in wake) {
      resume();
    }
  }

  Future<void>? tryEnter(
    _Rate rate,
    CancellationToken token,
    void Function(Duration)? checkDelay,
  ) {
    declared.rate = rate;
    final time = now;
    final first = declared.blockedUntil;
    final second = script?.blockedUntil ?? 0;
    final until = first > second ? first : second;
    if (until <= time) {
      declared.consume(time);
      script?.consume(time);
      return null;
    }
    final delay = Duration(milliseconds: until - time);
    checkDelay?.call(delay);
    return BookDownloadSlots.waitOutsideSlot(
      token,
      delay,
      wake: wake,
      elapsed: () {
        if (_floor < until) _floor = until;
      },
    );
  }
}

final class _Counter {
  late _Rate rate;
  int? start;
  int used = 0;
  int get until => start == null ? 0 : start! + rate.milliseconds;
  int get blockedUntil => used >= rate.count ? until : 0;
  void consume(int time) {
    if (time >= until) {
      start = time;
      used = 0;
    }
    used++;
  }
}
