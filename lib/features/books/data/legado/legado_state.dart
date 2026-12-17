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
    final useCache =
        spec.usesCache ||
        spec.usesExploreChoices ||
        spec.usesBookState && job.book != null;
    LegadoSourceMemory? current() =>
        client.scriptMemory?.call(job.source, job.book);
    final memory = share || useCache ? current() : null;
    final revision = memory?.choiceRevision;
    void check() {
      token.check();
      if (memory != null &&
          (!identical(memory, current()) ||
              (job.discovery || job.operation == LegadoOperation.discovery) &&
                  revision != memory.choiceRevision)) {
        throw const RequestCancelled();
      }
    }

    final frame = useCache ? await memory?.cache.begin() : null;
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

extension _LegadoExplore on LegadoBookClient {
  Future<List<LegadoCategory>> _exploreEntries(
    BookSource source,
    CancellationToken token,
    Set<String> denied,
    bool allowDiscoveryNetworkExpansion,
  ) async {
    final spec = source.legado!;
    final memory = spec.usesExploreChoices
        ? scriptMemory?.call(source, null)
        : null;
    final revision = memory?.choiceRevision;
    final choices = <String, LegadoExploreChoice>{};
    final categories = <(String, String, String), LegadoCategory>{};
    Exception? failure;
    for (final category in spec.categories) {
      if (denied.contains(category.address)) continue;
      try {
        List<LegadoCategory> entries;
        if (legadoScriptMarker.matchAsPrefix(category.address) == null) {
          entries = [category];
        } else {
          final job = LegadoJob(
            source,
            source.endpoint,
            LegadoOperation.discovery,
            address: category.address,
          );
          Future<LegadoPage> evaluate() => _run(
            job,
            token,
            allowDiscoveryNetworkExpansion: allowDiscoveryNetworkExpansion,
          );
          var page = await evaluate();
          // A select menu can declare its default only after the first run.
          // Recompute once with the initialized infoMap, never recursively.
          if (page.refreshExplore) page = await evaluate();
          entries = page.categories;
          for (final choice in page.choices) {
            choices[choice.title] = choice;
          }
        }
        for (final item in entries) {
          final grouped = category.group.isEmpty || item.group.isNotEmpty
              ? item
              : LegadoCategory(item.title, item.address, group: category.group);
          categories.putIfAbsent((
            grouped.group,
            grouped.title,
            grouped.address,
          ), () => grouped);
        }
      } on Exception catch (error) {
        token.check();
        failure = error;
      }
    }
    token.check();
    if (memory != null) {
      if (!identical(memory, scriptMemory?.call(source, null)) ||
          memory.choiceRevision != revision) {
        throw const RequestCancelled();
      }
      memory.choices = List.unmodifiable(choices.values.take(16));
    }
    if (categories.isEmpty && failure != null) throw failure;
    return categories.values.toList();
  }
}
