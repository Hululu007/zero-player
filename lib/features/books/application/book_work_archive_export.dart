part of 'book_chapter_variants.dart';

typedef _ArchiveCatalog = ({
  Map<String, BookChapter> byId,
  List<ArchivedWorkChapter> originals,
});

extension BookWorkArchiveExport on BookChapterVariants {
  Future<void> backupWorkBranch(
    BookWorkBranch branch,
    CancellationToken token, {
    required bool Function() visible,
    bool includeAllBranches = false,
    ProtectedBookExport? output,
  }) async {
    await books.store.vault.ensureLoaded();
    await books.ensureSourceRiskLoaded();
    await books.chapterPolicy.load();
    await books.readingCleanup.load();
    final lease = books.downloadGuard.lease();
    final display = books.chapterPolicy.displayRevision;
    final cleanup = books.readingCleanup.revision;
    void check() {
      token.check();
      if (!visible() || stillAllowed?.call() == false) {
        throw const RequestCancelled();
      }
      if (books.store.vault.isPrivate(book.id) ||
          books.policy.supervision.enabled ||
          books.policy.supervision.corrupted ||
          lease != books.downloadGuard.lease() ||
          display != books.chapterPolicy.displayRevision ||
          cleanup != books.readingCleanup.revision ||
          !books.policy.textAllowed(branch.name)) {
        throw const ContentBlocked('当前读权不允许保存作品包');
      }
      books.requireBook(book, chapter);
    }

    check();
    if (branch.head == null) throw const FormatException('请先采用至少一个章节版本');
    final name = bookLabel(
      '${book.title} - ${includeAllBranches ? '全书分支' : branch.name}',
      100,
    ).replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    Future<void> save({
      BookArchiveOriginal? original,
      void Function()? requireOriginal,
      void Function(BookWorkArchive)? verifyCatalog,
    }) {
      void active() {
        check();
        requireOriginal?.call();
      }

      return (output ?? ProtectedBookExport()).saveGenerated(
        '$name.${LocalBookWorkFile.extension}',
        'application/octet-stream',
        cancellation: token,
        validate: active,
        write: (stage) =>
            BookWorkArchiveWriter.write(stage, active, (writer) async {
              final work = await _assembleArchive(
                branch,
                token,
                active,
                writer,
                includeAllBranches,
              );
              verifyCatalog?.call(work);
              return work;
            }, original: original),
      );
    }

    if (supportsLocalTextBranches(book)) {
      await books.localBooks.withWorkOriginal(
        book,
        token,
        (original, require, verify) => save(
          original: original,
          requireOriginal: require,
          verifyCatalog: verify,
        ),
      );
    } else {
      await save();
    }
  }

  Future<BookWorkArchive> _assembleArchive(
    BookWorkBranch branch,
    CancellationToken token,
    void Function() check,
    BookWorkArchiveWriter writer,
    bool includeAllBranches,
  ) => _operate(token, (_, require) async {
    void active() {
      check();
      require();
    }

    final index = await _workIndex();
    if (index[branch.id] != branch) {
      throw const FormatException('全书分支已变化，请重新打开后再备份');
    }
    final catalogs = <String, _ArchiveCatalog>{};
    final changes = <String, ArchivedWorkChange>{};
    final missingOriginals = <String, Set<String>>{};
    final stages = (
      summaries: <String, ArchivedStageSummary>{},
      checkpoints: <String, BookWorkStageCheckpoint>{},
    );
    final primary = await _archiveBranch(
      index,
      branch,
      token,
      active,
      writer,
      catalogs,
      changes,
      includeFork: includeAllBranches,
      missingOriginals: missingOriginals,
      stages: stages,
    );
    final additional = [
      if (includeAllBranches)
        for (final item in index.values)
          if (item.id != branch.id && item.state != BookWorkBranchState.removed)
            await _archiveBranch(
              index,
              item,
              token,
              active,
              writer,
              catalogs,
              changes,
              includeFork: true,
              missingOriginals: missingOriginals,
              stages: stages,
              defaultChapters: primary.chapters,
            ),
    ];
    final branches = [primary, ...additional];
    void requireText(String text) {
      if (!books.policy.textAllowed(text)) {
        throw const ContentBlocked('读者笔记、标注或译文受当前内容规则限制');
      }
    }

    final reading = await _collectWorkArchiveReading(
      index,
      branches,
      catalogs,
      active,
      requireText,
    );
    final translations = await writeArchivedTranslations(
      books.store,
      book,
      branches,
      writer,
      recovered: false,
      check: active,
      requireText: requireText,
    );
    active();
    return BookWorkArchive(
      title: bookLabel(book.title),
      author: bookLabel(book.author),
      origin: supportsLocalTextBranches(book)
          ? BookWorkArchive.localTextOrigin
          : book.uri.host,
      name: primary.name,
      chapters: primary.chapters,
      history: primary.history,
      fork: primary.fork,
      archived: primary.archived,
      additionalBranches: List.unmodifiable(additional),
      reading: reading,
      missingOriginals: missingOriginals,
      translations: translations,
      stageSummaries: Map.unmodifiable(stages.summaries),
      stageCheckpoints: Map.unmodifiable(stages.checkpoints),
    );
  });

  Future<List<ArchivedEditionReading>> _collectWorkArchiveReading(
    Map<String, BookWorkBranch> index,
    List<ArchivedWorkBranch> branches,
    Map<String, _ArchiveCatalog> catalogs,
    void Function() check,
    void Function(String) requireText,
  ) {
    final liveBranches = {
      for (final item in index.values)
        if (item.state != BookWorkBranchState.removed)
          bookLabel(item.name, 80): item.id,
    };
    final markCatalogs = <String?, List<String>>{};
    return books.store.collectArchiveReading(
      book,
      branches,
      live: (
        branches: liveBranches,
        chapterIds: (name, revision) async {
          final selected = _requireWorkBranch(index, liveBranches[name]!);
          final change = await _workChange(index, selected, revision);
          final digest = change.catalog;
          return markCatalogs[digest] ??=
              catalogs[digest]?.byId.keys.toList(growable: false) ??
              ((await _readWorkCatalog(digest))?.chapters ??
                      await _currentWorkCatalog())
                  .map((chapter) => chapter.id)
                  .toList(growable: false);
        },
      ),
      check: check,
      requireText: requireText,
    );
  }

  Future<ArchivedWorkBranch> _archiveBranch(
    Map<String, BookWorkBranch> index,
    BookWorkBranch branch,
    CancellationToken token,
    void Function() check,
    BookWorkArchiveWriter writer,
    Map<String, _ArchiveCatalog> catalogs,
    Map<String, ArchivedWorkChange> changes, {
    required bool includeFork,
    required Map<String, Set<String>> missingOriginals,
    required ({
      Map<String, ArchivedStageSummary> summaries,
      Map<String, BookWorkStageCheckpoint> checkpoints,
    })
    stages,
    List<ArchivedWorkChapter>? defaultChapters,
  }) async {
    check();
    final name = bookLabel(branch.name, 80);
    final archived = branch.state == BookWorkBranchState.archived;
    if (!books.policy.textAllowed(name)) {
      throw const ContentBlocked('当前读权不允许备份其中一条分支');
    }
    final last = await _lastWorkChange(index, branch);
    if (last == null && defaultChapters != null) {
      return (
        name: name,
        chapters: defaultChapters,
        history: const <ArchivedWorkChange>[],
        fork: null,
        archived: archived,
      );
    }
    final digest = last?.catalog;
    if (digest == null) throw FormatException('请先补齐「$name」的离线底本');
    final catalog = catalogs[digest] ??= await _archiveCatalog(
      digest,
      name,
      token,
      check,
      writer,
    );
    final history = <ArchivedWorkChange>[];
    final earlierCatalogs = <String?, Set<String>>{};
    String? cursor = branch.head;
    var order = branch.count;
    while (cursor != null) {
      check();
      final change = await _workChange(index, branch, cursor);
      final item = catalog.byId[change.chapter];
      if (change.number != order-- || item == null) {
        throw const FormatException('目录缺少此分支的历史章节');
      }
      if (change.catalog != digest && !missingOriginals.containsKey(cursor)) {
        final absent = earlierCatalogs[change.catalog] ??=
            await _missingEditionOriginals(change.catalog, catalog);
        if (absent.isNotEmpty) missingOriginals[cursor] = absent;
      }
      if (change.stage case final checkpoint?) {
        stages.checkpoints[cursor] = _checkArchivedStage(checkpoint, catalog);
      }
      history.add(
        changes[cursor] ??= await _archiveChange(
          cursor,
          change,
          item,
          token,
          writer,
          stages.summaries,
        ),
      );
      cursor = change.parent;
    }
    if (order != 0) throw const FormatException('分支的历史记录不完整');
    final parent = includeFork ? branch.fork : null;
    final ArchivedWorkFork? origin =
        parent == null ||
            index[parent.branch]?.state == BookWorkBranchState.removed
        ? null
        : (
            branch: bookLabel(
              _requireWorkBranch(index, parent.branch).name,
              80,
            ),
            revision: parent.revision,
          );
    return (
      name: name,
      chapters: catalog.originals,
      history: List<ArchivedWorkChange>.unmodifiable(history.reversed),
      fork: origin,
      archived: archived,
    );
  }

  Future<Set<String>> _missingEditionOriginals(
    String? earlier,
    _ArchiveCatalog current,
  ) async {
    final pinned = await _readWorkCatalog(earlier);
    return {
      for (final id in current.byId.keys)
        if (pinned?.proofs.containsKey(id) != true) id,
    };
  }

  BookWorkStageCheckpoint _checkArchivedStage(
    BookWorkStageCheckpoint stage,
    _ArchiveCatalog catalog,
  ) {
    for (final member in stage.members) {
      final chapter = catalog.byId[member.chapter];
      if (chapter == null) throw const FormatException('目录缺少阶段汇总所用章节');
      _checkWorkStageText(chapter, stage.review);
    }
    return stage;
  }

  Future<_ArchiveCatalog> _archiveCatalog(
    String digest,
    String name,
    CancellationToken token,
    void Function() check,
    BookWorkArchiveWriter writer,
  ) async {
    final catalog = await _readWorkCatalog(digest);
    if (catalog == null || catalog.proofs.length != catalog.chapters.length) {
      throw FormatException('请先补齐「$name」的离线底本');
    }
    final originals = <ArchivedWorkChapter>[];
    final chapters = <String, BookChapter>{};
    for (final item in catalog.chapters) {
      check();
      final source = await _archiveProof(item, catalog.proofs[item.id]!, token);
      chapters[item.id] = item;
      originals.add((
        id: item.id,
        title: item.title,
        origin: source.origin,
        text: await writer.store(source.body),
      ));
    }
    return (
      byId: chapters,
      originals: List<ArchivedWorkChapter>.unmodifiable(originals),
    );
  }

  Future<({String body, String origin})> _archiveProof(
    BookChapter item,
    String fingerprint,
    CancellationToken token,
  ) async {
    if (supportsLocalTextBranches(book)) {
      final body = await BookReadingSnapshotReader(
        books,
      ).importedTextSource(book, item, token.check, fingerprint: fingerprint);
      if (!books.policy.textAllowed(body)) {
        throw const ContentBlocked('底本正文受当前规则限制');
      }
      return (body: body, origin: BookWorkArchive.localTextOrigin);
    }
    final verified = await books.offlineText(
      book,
      item,
      token,
      fingerprint: fingerprint,
    );
    if (verified.body == null || verified.evidence == null) {
      throw const FormatException('作品包缺少可核对的离线底本');
    }
    if (!books.policy.textAllowed(verified.body!)) {
      throw const ContentBlocked('底本正文受当前规则限制');
    }
    return (body: verified.body!, origin: verified.evidence!.origin.uri.host);
  }

  Future<ArchivedWorkChange> _archiveChange(
    String id,
    _WorkChange change,
    BookChapter item,
    CancellationToken token,
    BookWorkArchiveWriter writer,
    Map<String, ArchivedStageSummary> stageSummaries,
  ) async {
    final chapter = BookChapterVariants(
      books,
      book,
      item,
      stillAllowed: stillAllowed,
    );
    final text = await chapter.read(
      branchId: change.branch,
      revision: change.revision,
      token: token,
      requireStageSummaryAccess: true,
    );
    final raw = (await _archiveProof(item, text.proofFingerprint, token)).body;
    if (versionTextDigest(raw) != text.sourceDigest) {
      throw const FormatException('历史底本摘要变化');
    }
    final notes = change.story == null
        ? const <BookStoryEntry>[]
        : await chapter._readPinnedStory(change, token, requireAll: true);
    final source = await writer.store(raw);
    final original = await writer.store(text.original);
    final modified = await writer.store(text.modified);
    if (text.stageSummary case final summary?) {
      stageSummaries[change.revision] = (bodyDigest: modified, text: summary);
    }
    return (
      id: id,
      chapter: item.id,
      chapterRevision: change.revision,
      sourceText: source,
      original: original,
      modified: modified,
      notes: notes,
      restoredFrom: change.restoredFrom,
    );
  }
}
