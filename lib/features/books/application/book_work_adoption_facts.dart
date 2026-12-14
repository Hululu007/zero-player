part of 'book_chapter_variants.dart';

final class BookWorkDraftFactChanges {
  const BookWorkDraftFactChanges({
    this.added = const [],
    this.retired = const {},
    this.catalogDigest,
    this.stageReviews = const [],
  });

  final List<BookStoryEntry> added;
  final Map<String, String> retired;
  final String? catalogDigest;
  final List<String> stageReviews;
  bool get isEmpty => added.isEmpty && retired.isEmpty && stageReviews.isEmpty;
}

final class BookWorkDraftFacts {
  const BookWorkDraftFacts(
    this.chapterNumber,
    this.chapterCount,
    this.catalogDigest,
    this.entries,
  );

  final int chapterNumber, chapterCount;
  final String catalogDigest;
  final List<BookStoryEntry> entries;

  Iterable<BookStoryEntry> get current =>
      entries.where((entry) => entry.activeAt(chapterNumber));

  List<BookStoryReview> review(BookWorkDraftFactChanges changes) {
    if (changes.added.isEmpty) return const [];
    final candidates = [
      for (final (index, entry) in changes.added.indexed)
        entry.identify(
          versionTextDigest('draft-fact:$index'),
          '',
          activeChapters:
              entry.activeChapters ?? (first: chapterNumber, last: null),
        ),
    ];
    final existing = [
      for (final item in entries)
        if (changes.retired.containsKey(item.id))
          item.identify(item.id, item.revision, retiredFrom: chapterNumber)
        else
          item,
    ];
    final reviews = reviewBookStory([
      for (final entry in [...existing, ...candidates])
        (entry: entry, revision: entry.revision),
    ]);
    return [for (final item in candidates) reviews[item.id]!];
  }
}

typedef _DraftFactEvidence = ({
  String branch,
  String revision,
  int start,
  String draft,
});

extension _BookWorkAdoptionFacts on BookChapterVariants {
  String _draftCatalogDigest(List<BookChapter> catalog) =>
      versionTextDigest(jsonEncode(catalog.map((item) => item.id).toList()));

  int _draftChapterNumber(List<BookChapter> catalog) {
    final position = catalog.indexWhere((item) => item.id == chapter.id);
    if (position < 0) throw const FormatException('所选版本的目录缺少此章');
    return position + 1;
  }

  Future<BookWorkDraftFacts> _reviewDraftFacts(
    List<BookChapter> catalog,
    _WorkChange? previous,
    CancellationToken token,
  ) async {
    final number = _draftChapterNumber(catalog);
    final notes = previous == null || previous.story == null
        ? const <BookStoryEntry>[]
        : await _readPinnedStory(previous, token);
    return BookWorkDraftFacts(
      number,
      catalog.length,
      _draftCatalogDigest(catalog),
      List.unmodifiable([
        for (final entry in notes)
          if (entry.kind == BookStoryEntryKind.fact &&
              entry.visibleThrough(number))
            entry,
      ]),
    );
  }

  Future<String?> _adoptDraftFacts({
    required _WorkChange? previous,
    required List<BookChapter> catalog,
    required BookWorkDraftFactChanges changes,
    required _DraftFactEvidence evidence,
    required CancellationToken token,
    required void Function() require,
  }) async {
    if (changes.isEmpty) return previous?.story;
    if (changes.catalogDigest case final expected?
        when expected != _draftCatalogDigest(catalog)) {
      throw const FormatException('设定所用目录已变化，请重新核对');
    }
    final number = _draftChapterNumber(catalog);
    final key = _storyKey(evidence.branch);
    final pins = previous == null || previous.story == null
        ? <String, String>{}
        : await _readStoryPinReferences(previous, token);
    final additions = [
      ...changes.added,
      for (final text in changes.stageReviews)
        BookStoryEntry(
          kind: BookStoryEntryKind.outline,
          subject: '阶段一致性待核对',
          content: text,
        ),
    ];
    if (pins.length + additions.length > 200 ||
        changes.retired.length > pins.length) {
      throw const FormatException('此章设定与提纲已达到数量上限或已变化');
    }
    final proof = (
      start: evidence.start,
      end: evidence.start + evidence.draft.length,
      digest: versionTextDigest(evidence.draft),
    );
    final checked = <BookStoryEntry>[];
    void check() {
      require();
      if (checked.any((entry) => !books.policy.textAllowed(entry.searchable))) {
        throw const ContentBlocked();
      }
    }

    books.store.db.beforeCommit(check);
    for (final item in changes.retired.entries) {
      final parent = pins[item.key];
      if (parent == null) throw const FormatException('待废止设定已变化，请重新核对');
      final entry = await _loadStoryRevision(key, item.key, parent);
      if (entry.digest != item.value ||
          entry.kind != BookStoryEntryKind.fact ||
          !entry.activeAt(number)) {
        throw const FormatException('待废止设定已变化，请重新核对');
      }
      if (entry.locked) throw const FormatException('请先解锁待废止设定');
      final retired = entry.identify(
        entry.id,
        evidence.revision,
        retiredFrom: number,
        draftEvidence: proof,
      );
      checked.add(retired);
      check();
      pins[entry.id] = await _appendStoryRevision(key, retired, parent);
    }
    for (final (position, entry) in additions.indexed) {
      final saved = _prepareAdoptedStoryEntry(
        entry,
        evidence,
        position: position,
        stageReview: position >= changes.added.length,
        chapterNumber: number,
        chapterCount: catalog.length,
        proof: proof,
      );
      final id = saved.id;
      if (pins.containsKey(id)) throw const FormatException('新增设定重复');
      checked.add(saved);
      check();
      pins[id] = await _appendStoryRevision(key, saved, null);
    }
    return _storeWorkStoryPins(key, pins, check);
  }

  BookStoryEntry _prepareAdoptedStoryEntry(
    BookStoryEntry entry,
    _DraftFactEvidence evidence, {
    required int position,
    required bool stageReview,
    required int chapterNumber,
    required int chapterCount,
    required StoryTextEvidence proof,
  }) {
    final active = stageReview
        ? null
        : entry.activeChapters ?? (first: chapterNumber, last: null);
    final kind = stageReview
        ? BookStoryEntryKind.outline
        : BookStoryEntryKind.fact;
    if (entry.id.isNotEmpty ||
        entry.kind != kind ||
        entry.retiredFrom != null ||
        (active?.first ?? 0) > chapterCount ||
        (active?.last ?? 0) > chapterCount) {
      throw const FormatException('新增设定的章节范围或内容无效');
    }
    final id = versionTextDigest(
      jsonEncode([evidence.branch, evidence.revision, position, entry.digest]),
    );
    return BookStoryEntry.fromJson(
      entry
          .identify(
            id,
            evidence.revision,
            locked: false,
            activeChapters: active,
            draftEvidence: stageReview ? null : proof,
          )
          .toJson(),
    );
  }
}
