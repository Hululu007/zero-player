part of 'book_chapter_variants.dart';

extension BookWorkWritingOutlines on BookChapterVariants {
  /// Uses the open edition's note pins. Only candidate outline origins need
  /// their pinned chapter text revalidated for the writing chooser.
  Future<List<BookWorkStoryNote>> writingOutlines(
    String branch,
    BookWorkEdition edition,
    int through,
    CancellationToken token,
  ) => _withBranchAccess(token, (require) async {
    RangeError.checkValueInInterval(through, 1, edition.catalog.length);
    final available = _requireWorkBranch(await _workIndex(), branch);
    final check = _checkWorkLabel(available.name, require);
    check();
    final visibleChapters = {
      for (final chapter in edition.catalog.take(through)) chapter.id,
    };
    final sources = [
      for (final edit in edition.changed)
        if (visibleChapters.contains(edit.chapter.id) &&
            edition.storyPins.containsKey(edit.chapter.id))
          edit,
    ];
    final notes = <BookWorkStorySource>[];
    // Each chapter can have many fact revisions. Keep this temporary set of
    // pins and revision keys bounded even when most never produce an outline.
    const pageSize = 64;
    for (var offset = 0; offset < sources.length; offset += pageSize) {
      check();
      final page = sources.skip(offset).take(pageSize);
      notes.addAll(
        await _readWritingOutlinePage(
          page,
          edition.storyPins,
          through,
          token,
          check,
        ),
      );
    }
    check();
    return reviewWorkStoryNotes(notes);
  }, readOnly: true);

  Future<List<BookWorkStorySource>> _readWritingOutlinePage(
    Iterable<BookWorkChapter> page,
    Map<String, String> storyPins,
    int through,
    CancellationToken token,
    void Function() require,
  ) async {
    final sources = {
      for (final edit in page)
        edit: _pinnedStoryKey(
          edit.branch,
          edit.chapter.id,
          storyPins[edit.chapter.id]!,
        ),
    };
    final records = await books.store.readWorkStoryRecords(
      book,
      sources.values,
      require,
    );
    final locations =
        <String, ({BookWorkChapter edit, String id, String head})>{};
    for (final source in sources.entries) {
      final edit = source.key;
      final prefix = _storyKey(edit.branch, chapterId: edit.chapter.id);
      final pins = _decodeStoryPinReferences(
        records[source.value],
        storyPins[edit.chapter.id],
        require,
      );
      for (final item in pins.entries) {
        locations['$prefix:${item.key}:${item.value}'] = (
          edit: edit,
          id: item.key,
          head: item.value,
        );
      }
    }
    final outlines = await books.store.readWorkStoryRecords(
      book,
      locations.keys,
      require,
      kind: BookStoryEntryKind.outline.name,
    );
    return _verifyWritingOutlinePage(
      locations,
      outlines,
      through,
      require,
      token,
    );
  }

  Future<List<BookWorkStorySource>> _verifyWritingOutlinePage(
    Map<String, ({BookWorkChapter edit, String id, String head})> locations,
    Map<String, Object?> outlines,
    int through,
    void Function() require,
    CancellationToken token,
  ) async {
    final notes = <BookWorkStorySource>[];
    final checked = <String, BookChapterRevision?>{};
    for (final location in locations.entries) {
      final raw = outlines[location.key];
      if (raw == null) continue;
      require();
      final (:edit, :id, :head) = location.value;
      final entry = _readStoryRevision(raw, id, head);
      if (entry.activeChapters?.last == null ||
          !entry.visibleThrough(through) ||
          !books.policy.textAllowed(entry.searchable)) {
        continue;
      }
      if (!checked.containsKey(edit.chapter.id)) {
        checked[edit.chapter.id] = await _readWritingOutlineOrigin(edit, token);
      }
      final text = checked[edit.chapter.id];
      if (text == null) continue;
      if (entry.draftEvidence case final evidence?
          when entry.revision == edit.revision) {
        readStoryTextEvidence(evidence, text.modified);
      }
      notes.add((chapter: edit.chapter, entry: entry, revision: edit.revision));
    }
    return notes;
  }

  Future<BookChapterRevision?> _readWritingOutlineOrigin(
    BookWorkChapter edit,
    CancellationToken token,
  ) async {
    final scope = BookChapterVariants(
      books,
      book,
      edit.chapter,
      stillAllowed: stillAllowed,
    );
    try {
      return await scope.read(
        branchId: edit.branch,
        revision: edit.revision,
        token: token,
      );
    } on ContentBlocked {
      return null;
    }
  }
}
