part of 'book_chapter_variants.dart';

extension _WorkStageFactRecords on BookChapterVariants {
  Future<Map<BookWorkStageFactKey, BookStoryEntry>> _readStageFactRecords(
    Map<String, _WorkChange> changes,
    Iterable<BookWorkStageFactUse> uses,
    void Function() require,
  ) async {
    final keys = {for (final use in uses) (chapter: use.chapter, id: use.id)};
    if (keys.isEmpty) return const {};
    final byChapter = {
      for (final id in keys.map((key) => key.chapter).toSet())
        if (changes[id] case final change? when change.story != null)
          id: change,
    };
    final pins = await books.store.readWorkStoryRecords(
      book,
      byChapter.values.map(_workStoryPinsKey),
      require,
    );
    final references = {
      for (final source in byChapter.entries)
        source.key: _decodeStoryPinReferences(
          pins[_workStoryPinsKey(source.value)],
          source.value.story,
          require,
        ),
    };
    final locations = {
      for (final key in keys)
        if (references[key.chapter]?[key.id] case final head?)
          key: (
            head: head,
            path:
                '${_storyKey(byChapter[key.chapter]!.branch, chapterId: key.chapter)}:${key.id}:$head',
          ),
    };
    final records = await books.store.readWorkStoryRecords(
      book,
      locations.values.map((location) => location.path),
      require,
    );
    return Map.unmodifiable({
      for (final item in locations.entries)
        item.key: _readStoryRevision(
          records[item.value.path],
          item.key.id,
          item.value.head,
        ),
    });
  }

  Future<void> _checkStageFactInputs(
    _WorkDraftEdition pinned,
    List<BookWorkStageChange> selected,
    List<BookWorkStageFactUse> facts,
    Map<String, int> positions,
    void Function() require,
  ) async {
    final records = await _readStageFactRecords(pinned.changes, facts, require);
    const stale = FormatException('阶段使用的设定已变化，请重新核对');
    for (final use in facts) {
      require();
      final entry = records[(chapter: use.chapter, id: use.id)];
      final chapter = positions[use.chapter];
      if (entry == null ||
          chapter == null ||
          entry.kind != BookStoryEntryKind.fact ||
          !entry.checked ||
          entry.revision != pinned.changes[use.chapter]?.revision ||
          entry.digest != use.digest) {
        throw stale;
      }
      final source = pinned.catalog[chapter];
      books.requireBook(book, source);
      if (!books.policy.textAllowed(entry.searchable)) {
        throw const ContentBlocked();
      }
      for (final (index, item) in selected.indexed) {
        if ((use.targetMask & (1 << index)) == 0) continue;
        final target = positions[item.chapter.id];
        if (target == null ||
            chapter > target ||
            !entry.visibleThrough(target + 1)) {
          throw stale;
        }
      }
    }
  }
}
