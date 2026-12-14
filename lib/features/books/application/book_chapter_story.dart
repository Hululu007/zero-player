part of 'book_chapter_variants.dart';

extension BookChapterStory on BookChapterVariants {
  Future<List<BookStoryEntry>> storyEntries({
    required String branchId,
    required String revision,
    required CancellationToken token,
  }) => _operate(token, (snapshot, require) async {
    await _requireBranch(snapshot, branchId, revision, editing: true);
    final entries = await _readStoryEntries(_storyKey(branchId));
    require();
    return [
      for (final item in entries.values)
        if (books.policy.textAllowed(item.searchable)) item,
    ];
  });

  Future<void> saveStoryEntry({
    required String branchId,
    required String revision,
    required CancellationToken token,
    required BookStoryEntry entry,
    String? expected,
  }) => _writeStory(branchId, revision, token, (entries) {
    if (entry.id.isEmpty && entries.length >= 200) {
      throw const FormatException('本章分支的设定和提纲已达到数量上限');
    }
    final current = entries[entry.id];
    if (current?.digest != expected || entry.id.isNotEmpty && current == null) {
      throw const FormatException('该条目已变化，请重新打开');
    }
    if (current?.locked == true) throw const FormatException('请先解锁该条目');
    final id =
        current?.id ??
        versionTextDigest(jsonEncode([branchId, entries.length, entry.digest]));
    return entry.identify(id, revision, locked: false);
  });

  Future<void> lockStoryEntry({
    required String branchId,
    required String revision,
    required CancellationToken token,
    required String id,
    required bool locked,
    required String expected,
  }) => _writeStory(branchId, revision, token, (entries) {
    final current = entries[id];
    if (current == null || current.digest != expected) {
      throw const FormatException('该条目已变化，请重新打开');
    }
    return current.identify(id, current.revision, locked: locked);
  });

  String _storyKey(String branchId, {String? chapterId}) =>
      '${_chapterVariantPrefix(chapterId ?? chapter.id)}:story:$branchId';

  Future<void> _writeStory(
    String branchId,
    String revision,
    CancellationToken token,
    BookStoryEntry Function(Map<String, BookStoryEntry>) update,
  ) => _operate(token, (snapshot, require) async {
    await _requireBranch(snapshot, branchId, revision, editing: true);
    final key = _storyKey(branchId);
    final entries = await _readStoryEntries(key);
    final next = BookStoryEntry.fromJson(update(entries).toJson());
    void validate() {
      require();
      if (!books.policy.textAllowed(next.searchable)) {
        throw const ContentBlocked();
      }
    }

    final previous = entries[next.id];
    validate();
    if (previous?.digest == next.digest) return;
    books.store.db.beforeCommit(validate);
    final history = '$key:${next.id}';
    final parent = await books.store.readBookValue(book, '$history:head');
    if (parent != null && parent is! String) {
      throw const FormatException('设定历史损坏');
    }
    final savedRevision = await _appendStoryRevision(
      key,
      next,
      parent as String?,
    );
    await books.store.writeBookValue(book, '$history:head', savedRevision);
    entries[next.id] = next;
    await books.store.writeBookValue(book, key, {
      for (final item in entries.values) item.id: item.toJson(),
    });
  });

  Future<String> _appendStoryRevision(
    String key,
    BookStoryEntry entry,
    String? parent,
  ) async {
    final savedRevision = versionTextDigest(jsonEncode([parent, entry.digest]));
    await books.store.writeBookValue(book, '$key:${entry.id}:$savedRevision', {
      'entry': entry.toJson(),
      'previous': parent,
    });
    return savedRevision;
  }

  Future<Map<String, BookStoryEntry>> _readStoryEntries(String key) async {
    final raw = await books.store.readBookValue(book, key);
    if (raw == null) return {};
    if (raw is! Map || raw.length > 200) throw const FormatException('设定记录损坏');
    final parsed = <String, BookStoryEntry>{};
    for (final row in raw.entries) {
      final item = BookStoryEntry.fromJson(row.value);
      if (row.key != item.id) throw const FormatException('设定记录损坏');
      parsed[item.id] = item;
    }
    return parsed;
  }
}
