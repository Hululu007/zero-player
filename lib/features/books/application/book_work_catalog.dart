part of 'book_chapter_variants.dart';

typedef BookWorkEdition = ({
  List<BookChapter> catalog,
  List<BookWorkChapter> changed,
  Map<String, String>? proofs,
  Set<String> baseOnly,
  Map<String, String> storyPins,
  List<BookWorkStageCheckpointRef> stageCheckpoints,
  Map<BookWorkStageFactKey, BookStoryEntry> stageFacts,
});
typedef _WorkCatalog = ({
  List<BookChapter> chapters,
  Map<String, String> proofs,
});

/// An original verified in a reader session, scoped to the current head.
typedef BookWorkReadingProof = ({
  String bookId,
  String chapterId,
  String branch,
  String edition,
  String fingerprint,
});

extension BookWorkCatalog on BookChapterVariants {
  static const _invalidCatalog = FormatException('全书分支底本目录损坏');

  String? _readingFingerprint(
    BookWorkBranch branch,
    String edition,
    String chapterId,
  ) {
    final proof = readingProof;
    if (proof == null ||
        proof.bookId != book.id ||
        chapterId != chapter.id ||
        proof.chapterId != chapterId ||
        proof.branch != branch.id ||
        proof.edition != edition ||
        branch.head != edition ||
        branch.state != BookWorkBranchState.active ||
        book.sourceId == 'local' ||
        books.store.vault.isPrivate(book.id) ||
        !_workHash.hasMatch(proof.fingerprint)) {
      return null;
    }
    return proof.fingerprint;
  }

  Future<String?> _catalogAfterEdit(
    String? previous,
    List<BookChapter> chapters,
    Map<String, String>? proofs,
    String? fingerprint,
    void Function() check,
  ) async {
    if (fingerprint == null || proofs?[chapter.id] != null) return previous;
    return _writeWorkCatalog(chapters, {
      ...?proofs,
      chapter.id: fingerprint,
    }, check);
  }

  Future<BookWorkBranch> fillMissingWorkCatalog(
    BookWorkBranch branch,
    CancellationToken token,
  ) => _operate(token, (_, require) async {
    final index = await _workIndex();
    if (index[branch.id] != branch ||
        branch.state != BookWorkBranchState.active) {
      throw const FormatException('全书分支已变化，请重新打开');
    }
    final check = _checkWorkLabel(branch.name, require);
    check();
    final change = await _lastWorkChange(index, branch);
    if (change == null || branch.count >= BookWorkBranches._historyLimit) {
      throw const FormatException('此分支无法补齐底本');
    }
    final base = await _readWorkCatalog(change.catalog);
    if (base == null) throw const FormatException('此版本没有固定目录');
    final current = await _workProofs(base.chapters, check);
    final filled = {
      ...base.proofs,
      for (final item in base.chapters)
        if (!base.proofs.containsKey(item.id) && current.containsKey(item.id))
          item.id: current[item.id]!,
    };
    if (filled.length == base.proofs.length) {
      throw const FormatException('没有可以补齐的已下载章节');
    }
    final catalog = await _writeWorkCatalog(base.chapters, filled, check);
    return _commitWorkChange(index, branch.id, branch.name, (
      parent: branch.head,
      number: branch.count + 1,
      chapter: change.chapter,
      branch: change.branch,
      revision: change.revision,
      story: change.story,
      catalog: catalog,
      restoredFrom: null,
      baseOnly: change.baseOnly,
      stage: null,
    ), check);
  });

  Future<String> _pinCatalog(String? pinned, void Function() check) async {
    final base = await _readWorkCatalog(pinned);
    final chapters = base?.chapters ?? await _currentWorkCatalog();
    if (!chapters.any((item) => item.id == chapter.id)) {
      throw const FormatException('当前章节不在分支底本目录中，请选择其他分支');
    }
    if (pinned != null) return pinned;
    return _writeWorkCatalog(
      chapters,
      await _workProofs(chapters, check),
      check,
    );
  }

  Future<Map<String, String>> _workProofs(
    List<BookChapter> chapters,
    void Function() check,
  ) => supportsLocalTextBranches(book)
      ? BookReadingSnapshotReader(
          books,
        ).importedTextFingerprints(book, chapters, check)
      : books.store.provenTextFingerprints(book);

  Future<List<BookChapter>> _currentWorkCatalog() async {
    final entry = await books.store.entry(book);
    if (entry == null || entry.chapters.isEmpty) {
      throw const FormatException('书架目录已移除');
    }
    return entry.chapters;
  }

  Future<String> _writeWorkCatalog(
    List<BookChapter> chapters,
    Map<String, String> proofs,
    void Function() check,
  ) async {
    final rows = [
      for (final item in chapters) [item.toJson(), proofs[item.id]],
    ];
    final digest = versionTextDigest(jsonEncode(rows));
    final key = '$_workPrefix:catalog:$digest';
    check();
    if (await books.store.readBookValue(book, key) == null) {
      books.store.db.beforeCommit(check);
      await books.store.writeBookValue(book, key, rows);
    }
    return digest;
  }

  Future<_WorkCatalog?> _readWorkCatalog(String? digest) async {
    if (digest == null) return null;
    final raw = await books.store.readBookValue(
      book,
      '$_workPrefix:catalog:$digest',
    );
    if (raw is! List ||
        raw.isEmpty ||
        raw.length > bookChapterCatalogLimit ||
        versionTextDigest(jsonEncode(raw)) != digest) {
      throw _invalidCatalog;
    }
    final chapters = <BookChapter>[];
    final proofs = <String, String>{};
    final seen = <String>{};
    for (final row in raw) {
      if (row case [final Map chapterData, final String? proof]
          when chapterData['url'] is String &&
              (chapterData['request'] == null ||
                  chapterData['request'] is String) &&
              (proof == null || _workHash.hasMatch(proof))) {
        final item = BookChapter.fromJson(chapterData);
        if (item.title.isEmpty || !seen.add(item.id)) throw _invalidCatalog;
        chapters.add(item);
        if (proof != null) proofs[item.id] = proof;
      } else {
        throw _invalidCatalog;
      }
    }
    return (
      chapters: List<BookChapter>.unmodifiable(chapters),
      proofs: Map<String, String>.unmodifiable(proofs),
    );
  }
}
