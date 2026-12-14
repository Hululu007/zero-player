part of 'book_chapter_variants.dart';

typedef BookWorkStoryNote = ({
  BookChapter chapter,
  BookStoryEntry entry,
  BookStoryReview review,
});
typedef BookWorkStoryIndex = ({
  List<BookWorkStoryNote> notes,
  int withoutNotes,
});
typedef BookWorkStoryRange = ({int first, int through});
typedef BookWorkStoryBounds = ({String first, String through});
typedef BookWorkStorySource = ({
  BookChapter chapter,
  BookStoryEntry entry,
  String revision,
});
typedef BookWorkStoryImpact = ({
  BookWorkStoryNote note,
  BookWorkStoryNote via,
  bool indirect,
});

/// Finds downstream references in the notes the reader has chosen to inspect.
/// A stale reference still links to the same fact identity.
List<BookWorkStoryImpact> workStoryImpact(
  BookWorkStoryNote source,
  BookWorkStoryIndex scope,
) {
  if (!scope.notes.any((note) => note.entry.id == source.entry.id)) {
    return const [];
  }
  final dependents = <String, List<BookWorkStoryNote>>{};
  for (final note in scope.notes) {
    for (final reference in note.entry.dependencies.keys) {
      dependents.putIfAbsent(reference, () => []).add(note);
    }
  }
  final found = <BookWorkStoryImpact>[];
  final queue = [source];
  final seen = {source.entry.id};
  for (var position = 0; position < queue.length; position++) {
    final via = queue[position];
    for (final note
        in dependents[via.entry.id] ?? const <BookWorkStoryNote>[]) {
      if (!seen.add(note.entry.id)) continue;
      found.add((note: note, via: via, indirect: position != 0));
      queue.add(note);
    }
  }
  return List.unmodifiable(found);
}

List<BookWorkStoryNote> reviewWorkStoryNotes(List<BookWorkStorySource> notes) {
  final review = reviewBookStory(
    notes.map((note) => (entry: note.entry, revision: note.revision)),
  );
  return List.unmodifiable([
    for (final item in notes)
      (
        chapter: item.chapter,
        entry: item.entry,
        review: review[item.entry.id]!,
      ),
  ]);
}

extension BookWorkStory on BookChapterVariants {
  static const _invalidStory = FormatException('分支设定历史记录损坏');

  /// Reads only the selected catalog range. A historical head uses the note
  /// heads captured with each chapter selection, even after later edits.
  Future<BookWorkStoryIndex> workStory(
    String branchId,
    String revision,
    CancellationToken token, {
    required String firstChapterId,
    required String lastChapterId,
  }) async {
    late BookWorkStoryIndex result;
    await visitWorkStoryWindows(branchId, revision, token, [
      (first: firstChapterId, through: lastChapterId),
    ], (_, story) => result = story);
    return result;
  }

  /// Loads chapter notes once while reviewing each window independently.
  Future<void> visitWorkStoryWindows(
    String branchId,
    String revision,
    CancellationToken token,
    List<BookWorkStoryBounds> bounds,
    void Function(int, BookWorkStoryIndex) visit,
  ) => _withBranchAccess(token, (require) async {
    final index = await _workIndex();
    final branch = _requireWorkBranch(index, branchId);
    final change = await _workChange(index, branch, revision);
    final base = await _readWorkCatalog(change.catalog);
    final catalog = base?.chapters ?? await _currentWorkCatalog();
    final positions = {
      for (final (index, chapter) in catalog.indexed) chapter.id: index + 1,
    };
    final windows = <BookWorkStoryRange>[];
    for (final bound in bounds) {
      final first = positions[bound.first];
      final through = positions[bound.through];
      if (first == null || through == null || through < first) {
        throw const FormatException('所选章节范围已变化');
      }
      windows.add((first: first, through: through));
    }
    final selections = await _workSelections(index, branch, revision, require);
    final sources = <int, List<BookWorkStorySource>>{};
    for (final (offset, item) in catalog.indexed) {
      final number = offset + 1;
      final change = selections[item.id];
      if (change == null ||
          change.story == null ||
          !windows.any(
            (span) => number >= span.first && number <= span.through,
          )) {
        continue;
      }
      require();
      final scope = BookChapterVariants(
        books,
        book,
        item,
        stillAllowed: stillAllowed,
      );
      final entries = await scope._readPinnedStory(change, token);
      sources[number] = [
        for (final entry in entries)
          (chapter: item, entry: entry, revision: change.revision),
      ];
    }
    for (final (index, window) in windows.indexed) {
      require();
      visit(index, _reviewWorkStoryWindow(window, sources));
    }
    require();
  }, readOnly: true);

  BookWorkStoryIndex _reviewWorkStoryWindow(
    BookWorkStoryRange window,
    Map<int, List<BookWorkStorySource>> sources,
  ) {
    final notes = <BookWorkStorySource>[];
    var withoutNotes = window.through - window.first + 1;
    for (final source in sources.entries) {
      if (source.key < window.first || source.key > window.through) continue;
      final before = notes.length;
      notes.addAll(
        source.value.where((item) => item.entry.visibleThrough(window.through)),
      );
      if (notes.length > before) withoutNotes--;
    }
    return (notes: reviewWorkStoryNotes(notes), withoutNotes: withoutNotes);
  }

  Future<String?> _pinWorkStory(
    String branchId,
    void Function() require,
  ) async {
    final key = _storyKey(branchId);
    final entries = await _readStoryEntries(key);
    if (entries.isEmpty) return null;
    final refs = <String, String>{};
    for (final id in entries.keys.toList()..sort()) {
      require();
      final head = await books.store.readBookValue(book, '$key:$id:head');
      if (head is! String || !_workHash.hasMatch(head)) throw _invalidStory;
      refs[id] = head;
    }
    return _storeWorkStoryPins(key, refs, require);
  }

  Future<String> _storeWorkStoryPins(
    String key,
    Map<String, String> references,
    void Function() require,
  ) async {
    final rows = [
      for (final id in references.keys.toList()..sort()) [id, references[id]!],
    ];
    final digest = versionTextDigest(jsonEncode(rows));
    final target = '$key:pins:$digest';
    require();
    if (await books.store.readBookValue(book, target) == null) {
      books.store.db.beforeCommit(require);
      await books.store.writeBookValue(book, target, rows);
    }
    return digest;
  }

  Future<List<BookStoryEntry>> _readPinnedStory(
    _WorkChange change,
    CancellationToken token, {
    bool requireAll = false,
  }) async {
    final text = await read(
      branchId: change.branch,
      revision: change.revision,
      token: token,
    );
    final key = _storyKey(change.branch);
    final references = await _readStoryPinReferences(change, token);
    final entries = <BookStoryEntry>[];
    for (final item in references.entries) {
      token.check();
      final entry = await _loadStoryRevision(key, item.key, item.value);
      if (books.policy.textAllowed(entry.searchable)) {
        if (entry.draftEvidence case final evidence?
            when entry.revision == change.revision) {
          readStoryTextEvidence(evidence, text.modified);
        }
        entries.add(entry);
      } else if (requireAll) {
        throw const ContentBlocked('作品包中的设定受内容规则限制');
      }
    }
    return entries;
  }

  Future<Map<String, String>> _readStoryPinReferences(
    _WorkChange change,
    CancellationToken token,
  ) async {
    final raw = await books.store.readBookValue(
      book,
      _workStoryPinsKey(change),
    );
    return _decodeStoryPinReferences(raw, change.story, token.check);
  }

  String _workStoryPinsKey(_WorkChange change) =>
      _pinnedStoryKey(change.branch, change.chapter, change.story!);

  String _pinnedStoryKey(String branch, String chapter, String digest) =>
      '${_storyKey(branch, chapterId: chapter)}:pins:$digest';

  Map<String, String> _decodeStoryPinReferences(
    Object? raw,
    String? digest,
    void Function() require,
  ) {
    if (raw is! List ||
        raw.isEmpty ||
        raw.length > 200 ||
        versionTextDigest(jsonEncode(raw)) != digest) {
      throw _invalidStory;
    }
    final references = <String, String>{};
    for (final ref in raw) {
      require();
      if (ref case [final String id, final String head]
          when _workHash.hasMatch(id) &&
              _workHash.hasMatch(head) &&
              !references.containsKey(id)) {
        references[id] = head;
      } else {
        throw _invalidStory;
      }
    }
    return references;
  }

  Future<BookStoryEntry> _loadStoryRevision(
    String key,
    String id,
    String head,
  ) async => _readStoryRevision(
    await books.store.readBookValue(book, '$key:$id:$head'),
    id,
    head,
  );

  BookStoryEntry _readStoryRevision(Object? value, String id, String head) {
    if (value case {
      'entry': final Object raw,
      'previous': final String? parent,
    } when parent == null || _workHash.hasMatch(parent)) {
      final entry = BookStoryEntry.fromJson(raw);
      if (entry.id == id &&
          versionTextDigest(jsonEncode([parent, entry.digest])) == head) {
        return entry;
      }
    }
    throw _invalidStory;
  }
}
