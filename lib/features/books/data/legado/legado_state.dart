part of 'legado_client.dart';

final class _LegadoState {
  _LegadoState(this.memory, this.check, this.variable, this.frame);
  final LegadoSourceMemory? memory;
  final void Function() check;
  final String? variable;
  final LegadoCacheFrame? frame;
  String? update;
  LegadoCacheFrame? result;

  static Future<_LegadoState> open(
    LegadoBookClient client,
    LegadoJob job,
    CancellationToken token,
    bool expansion,
  ) async {
    final spec = job.source.legado!;
    final share = expansion && spec.sharesVariable;
    LegadoSourceMemory? current() =>
        client.scriptMemory?.call(job.source, job.book);
    final memory = share || spec.usesCache ? current() : null;
    void check() {
      token.check();
      if (memory != null && !identical(memory, current())) {
        throw const RequestCancelled();
      }
    }

    final frame = spec.usesCache ? await memory?.cache.begin() : null;
    check();
    return _LegadoState(memory, check, share ? memory?.value : null, frame);
  }

  Future<void> publish() async {
    check();
    if (result case final frame?) {
      await memory!.cache.commit(frame, check);
      check();
    }
    if (variable != null && update != null) memory!.value = update!;
  }
}
