import 'dart:math';

import '../../domain/legado_source.dart';

// A pending document suspends one logical evaluation. Its worker is disposed
// and the rule runs again from the start. Keep the non-repeatable inputs for
// that evaluation only. Never attach them to a book, cache or subscription.
final class LegadoReplay {
  // Counters are local to the worker. Only a pending request hands its
  // captured values back to the caller, which rewinds before the next run.
  // Replaying a suspended script must not overwrite another worker's
  // later change with a putConcurrent already applied before the suspension.
  int _published = 0, _updates = 0;
  String? rateUpdate;
  Object? putConcurrent(String value) {
    if (++_updates > _published && value.length <= 32) {
      if (LegadoSource.parseRate(value) != null) rateUpdate = value;
    }
    return null;
  }

  List<String> ids = [];
  List<int> _clock = [];
  List<double> _samples = [];
  int _dateIndex = 0, _sampleIndex = 0;

  static final _random = Random.secure();
  static const maxValues = 65536;

  void resumeFrom(LegadoReplay previous) {
    _published = max(_published, previous._updates);
    ids = previous.ids;
    _clock = previous._clock;
    _samples = previous._samples;
    _dateIndex = 0;
    _sampleIndex = 0;
  }

  int now() {
    if (_dateIndex >= maxValues) throw const FormatException('书源读取时间次数超过限制');
    if (_dateIndex == _clock.length) {
      _clock.add(DateTime.now().millisecondsSinceEpoch);
    }
    return _clock[_dateIndex++];
  }

  double random() {
    if (_sampleIndex >= maxValues) throw const FormatException('书源随机数数量超过限制');
    if (_sampleIndex == _samples.length) _samples.add(_random.nextDouble());
    return _samples[_sampleIndex++];
  }
}

// Keep Date.parse, Date.UTC, instanceof, explicit dates and subclasses using
// the original JS implementation. Only implicit reads of "now" are replayed.
const legadoReplayBuiltins = r'''
  const installReplay=(now,sample)=>{
    const NativeDate=Date;
    const Clock=new Proxy(NativeDate,{
      apply:()=>new NativeDate(now()).toString(),
      construct:(target,args,ctor)=>Reflect.construct(target,args.length?args:[now()],ctor)
    });
    NativeDate.now=now;
    NativeDate.prototype.constructor=Clock;
    globalThis.Date=Clock;
    Math.random=sample;
  };
''';
