import 'dart:async';

import '../../../core/network/cancellation_token.dart';
import '../../../core/platform/protected_book_export.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../data/book_offline_export.dart';
import '../data/books_repository.dart';
import '../data/local_book_library.dart';
import '../domain/book.dart';
import '../domain/book_story_entry.dart'
    show BookStoryEntry, BookStoryEntryKind, readStoryTextEvidence;
import '../domain/book_text_version.dart';
import '../domain/book_work_archive.dart';
import '../domain/book_work_stage_checkpoint.dart';
import 'book_chapter_variants.dart';
import 'book_reading_snapshot.dart';
import 'book_work_trial_context.dart';

part 'book_work_reading_stages.dart';
part 'book_work_reading_stage_facts.dart';
part 'book_work_writing_progress.dart';

typedef BookWorkStoryCitation = ({BookChapter chapter, VersionAnchor anchor});

typedef BookWorkReadText = ({String body, bool adopted, String? stageSummary});
typedef LiveWorkEdition = ({String branch, String revision});
typedef RecoveredWorkEdition = ({ArchivedWorkBranch branch, int version});

String _adoptionExcerpt(String body, int firstChange) {
  var start = (firstChange - 120).clamp(0, body.length);
  var end = (firstChange + 520).clamp(start, body.length);
  if (!versionTextBoundary(body, start)) start--;
  if (!versionTextBoundary(body, end)) end--;
  return '${start == 0 ? '' : '…'}${body.substring(start, end)}'
      '${end == body.length ? '' : '…'}';
}

/// A fixed edition uses only its pinned text and the selected history prefix.
final class BookWorkReading {
  BookWorkReading._({
    required this.books,
    required this.book,
    required this.label,
    required this.scope,
    required List<BookChapter> chapters,
    required Set<String> readable,
    required Map<String, String> evidenceVersions,
    required this._firstAdopted,
    required this._load,
    this._loadStory,
    this._loadWritingOutlines,
    this._adoptedRevision,
    this._pinnedProofs = const {},
    this._stageCheckpoints = const [],
    this._stageFacts = const {},
    this._openArchivedStageEdition,
    Set<String> adopted = const {},
    this.live,
    this.recovered,
    this.canEditStory = false,
  }) : chapters = List.unmodifiable(chapters),
       _readable = Set.unmodifiable(readable),
       _evidenceVersions = Map.unmodifiable(evidenceVersions),
       _adopted = Set.unmodifiable(adopted);

  final BooksRepository books;
  final Book book;
  final String label;
  final String scope;
  final LiveWorkEdition? live;
  final RecoveredWorkEdition? recovered;
  final bool canEditStory;
  final List<BookChapter> chapters;
  final Set<String> _readable;
  final Map<String, String> _evidenceVersions;
  final Map<String, String> _pinnedProofs;
  final _readingProofs = <String, String>{};
  final List<BookWorkStageCheckpointRef> _stageCheckpoints;
  final Map<BookWorkStageFactKey, BookStoryEntry> _stageFacts;
  final BookWorkReading Function(int version)? _openArchivedStageEdition;
  final int _firstAdopted;
  final Future<BookWorkReadText> Function(BookChapter, CancellationToken) _load;
  final Future<BookWorkStoryIndex> Function(int, int, CancellationToken)?
  _loadStory;
  final Future<List<BookWorkStoryNote>> Function(int, CancellationToken)?
  _loadWritingOutlines;
  final Future<(String, BookChapterRevision)?> Function(
    BookChapter,
    CancellationToken,
  )?
  _adoptedRevision;
  final Set<String> _adopted;
  late final _chapterById = {
    for (final (index, chapter) in chapters.indexed)
      chapter.id: (chapter: chapter, number: index + 1),
  };
  late final _adoptedNumbers = [
    for (final id in _adopted) _chapterById[id]!.number,
  ]..sort();
  late final _stagesByRevision = {
    for (final stage in _stageCheckpoints) stage.revision: stage,
  };
  late final _stageImpacts = _evaluateStageReferences();
  late final _chaptersWithChangedStageInputs = _stageInputImpactChapters();
  Object? _stageAccessStamp;
  final _stageContextAccess = <String, bool>{};
  late final _stageSources = recovered == null
      ? _chapterById
      : {
          for (final entry in _chapterById.values)
            entry.chapter.uri.fragment: entry,
        };

  int chapterNumber(BookChapter chapter) =>
      _chapterById[chapter.id]?.number ?? 0;

  bool followsBranchPoint(BookChapter chapter) =>
      _firstAdopted >= 0 && chapterNumber(chapter) > _firstAdopted + 1;

  bool hasAdopted(BookChapter chapter) => _adopted.contains(chapter.id);

  String? visibleStageSummary(BookChapter chapter, String? summary) {
    final vault = books.store.vault;
    if (summary == null ||
        !allowed ||
        !canOpen(chapter) ||
        (vault.isPrivate(book.id) && !vault.unlocked) ||
        !books.policy.textAllowed(summary)) {
      return null;
    }
    try {
      books.requireBook(book, chapter);
      return books.chapterPolicy.checkPrepared(book, chapter, summary);
    } on ContentBlocked {
      return null;
    }
  }

  VersionChapter displayChapter(BookChapter chapter, String body) =>
      VersionChapter(
        baseId: book.id,
        chapterId: chapter.id,
        revision: scope,
        displayPolicyVersion: scope,
        paragraphs: [VersionParagraph(chapter.id, body)],
      );

  bool canUseAdoptedChapter(int number, int through) {
    if (number < 1 ||
        number >= through ||
        through > chapters.length ||
        _adoptedRevision == null ||
        !allowed) {
      return false;
    }
    final chapter = chapters[number - 1];
    return hasAdopted(chapter) && canOpen(chapter);
  }

  Iterable<int> adoptedChaptersBefore(int through) sync* {
    if (_adoptedRevision == null || !allowed || through > chapters.length) {
      return;
    }
    for (final number in _adoptedNumbers.reversed) {
      if (canUseAdoptedChapter(number, through)) yield number;
    }
  }

  Future<List<BookWorkAdoptedChange>> adoptedChanges(
    List<int> numbers,
    int through,
    CancellationToken token,
  ) async {
    if (numbers.length > BookWorkTrialContext.maxAdoptedChapters ||
        numbers.toSet().length != numbers.length ||
        numbers.any((number) => !canUseAdoptedChapter(number, through))) {
      throw const FormatException('请选择当前章之前有可读采用稿的章节');
    }
    final changes = <BookWorkAdoptedChange>[];
    for (final number in numbers.toList()..sort()) {
      token.check();
      final change = await _readAdoptedChange(number, token);
      if (change == null) throw const FormatException('此前章的采用稿已不可用');
      changes.add(change);
    }
    return List.unmodifiable(changes);
  }

  Future<String> storyEvidence(
    BookWorkStoryNote note,
    CancellationToken token,
  ) async => (await storyCitation(note, token)).anchor.quote;

  Future<BookWorkStoryCitation> storyCitation(
    BookWorkStoryNote note,
    CancellationToken token,
  ) async {
    final chapter = _chapterById[note.chapter.id]?.chapter;
    final evidence = note.entry.draftEvidence;
    if (chapter == null ||
        evidence == null ||
        _evidenceVersions[note.chapter.id] != note.entry.revision) {
      throw const FormatException('此证据属于旧正文，可从历史版本回查');
    }
    final text = await read(chapter, token);
    if (!books.policy.textAllowed(note.entry.searchable)) {
      throw const ContentBlocked();
    }
    readStoryTextEvidence(evidence, text.body);
    return (
      chapter: chapter,
      anchor: displayChapter(
        chapter,
        text.body,
      ).anchor(chapter.id, evidence.start, evidence.end),
    );
  }

  Future<String> resolveStoryCitation(
    BookWorkStoryCitation citation,
    CancellationToken token,
  ) async {
    final text = await read(citation.chapter, token);
    if (!displayChapter(
      citation.chapter,
      text.body,
    ).resolves(citation.anchor)) {
      throw const FormatException('这条设定的正文证据已无法定位');
    }
    return text.body;
  }

  Future<BookWorkStoryIndex> storyIndex(
    int first,
    int through,
    CancellationToken token,
  ) async {
    late BookWorkStoryIndex result;
    await visitStoryWindows(
      [(first: first, through: through)],
      token,
      (_, story) => result = story,
    );
    return result;
  }

  Future<void> visitStoryWindows(
    List<BookWorkStoryRange> windows,
    CancellationToken token,
    void Function(int, BookWorkStoryIndex) visit,
  ) async {
    token.check();
    if (windows.isEmpty) return;
    for (final (:first, :through) in windows) {
      if (first < 1 || through < first || through > chapters.length) {
        throw const FormatException('请选择截至当前章的范围');
      }
    }
    void require() {
      token.check();
      if (!allowed ||
          windows.any((item) => !canOpen(chapters[item.through - 1]))) {
        throw const ContentBlocked();
      }
    }

    require();
    if (live case final edition?) {
      for (final item in windows) {
        books.requireBook(book, chapters[item.through - 1]);
      }
      final current = chapters[windows.last.through - 1];
      await BookChapterVariants(books, book, current).visitWorkStoryWindows(
        edition.branch,
        edition.revision,
        token,
        [
          for (final (:first, :through) in windows)
            (first: chapters[first - 1].id, through: chapters[through - 1].id),
        ],
        (index, story) {
          require();
          visit(index, story);
        },
      );
    } else {
      for (final (index, (:first, :through)) in windows.indexed) {
        final story = await _loadStory!(first, through, token);
        require();
        visit(index, story);
      }
    }
    require();
  }

  Future<BookWorkTrialContext> trialContext(
    int first,
    int through,
    CancellationToken token, {
    bool includePreviousAdoption = false,
    List<BookWorkAdoptedChange> adoptedChanges = const [],
    int? firstTargetChapter,
  }) async {
    final story = await storyIndex(first, through, token);
    final previous =
        includePreviousAdoption &&
            first < through &&
            canOpen(chapters[through - 2])
        ? await _readAdoptedChange(through - 1, token)
        : null;
    return contextFromStory(
      story,
      (first: first, through: through),
      previousAdoption: previous,
      adoptedChanges: adoptedChanges,
      firstTargetChapter: firstTargetChapter,
    );
  }

  BookWorkTrialContext contextFromStory(
    BookWorkStoryIndex story,
    BookWorkStoryRange window, {
    BookWorkAdoptedChange? previousAdoption,
    List<BookWorkAdoptedChange> adoptedChanges = const [],
    int? firstTargetChapter,
    BookWorkStageMaterial? previousStage,
  }) => BookWorkTrialContext.select(
    story,
    first: window.first,
    through: window.through,
    chapterIds: chapters
        .getRange(window.first - 1, window.through)
        .map((item) => item.id)
        .toSet(),
    previousAdoption: previousAdoption,
    adoptedChanges: adoptedChanges,
    firstTargetChapter: firstTargetChapter,
    previousStage: previousStage,
  );

  Future<BookWorkAdoptedChange?> _readAdoptedChange(
    int number,
    CancellationToken token,
  ) async {
    final chapter = chapters[number - 1];
    final selected = await _adoptedRevision?.call(chapter, token);
    if (selected == null) return null;
    token.check();
    if (!allowed || !canOpen(chapter)) throw const ContentBlocked();
    final (revision, edit) = selected;
    final original = edit.original;
    final modified = edit.modified;
    books.chapterPolicy.checkPrepared(book, chapter, original);
    books.chapterPolicy.checkPrepared(book, chapter, modified);
    var firstChange = 0;
    while (firstChange < original.length &&
        firstChange < modified.length &&
        original.codeUnitAt(firstChange) == modified.codeUnitAt(firstChange)) {
      firstChange++;
    }
    return (
      number: number,
      title: chapter.title,
      revision: revision,
      before: _adoptionExcerpt(original, firstChange),
      after: _adoptionExcerpt(modified, firstChange),
      stageSummary: visibleStageSummary(chapter, edit.stageSummary),
    );
  }

  bool get allowed =>
      books.bookAllowed(book) && books.policy.textAllowed(label);

  bool get canExportPinned =>
      allowed && BookOfflineExport(books).canSavePinnedEdition(book);

  Future<int> exportPinned(
    BookTextExportFormat format,
    CancellationToken token, {
    required bool Function() visible,
    ProtectedBookExport? output,
  }) {
    if (!canExportPinned) throw const ContentBlocked();
    return BookOfflineExport(books, output: output).savePinnedEdition(
      book,
      label,
      chapters,
      token,
      visible: visible,
      format: format,
      localText:
          supportsLocalTextBranches(book) ||
          recovered?.branch.chapters.firstOrNull?.origin ==
              BookWorkArchive.localTextOrigin,
      read: (chapter, active) async => (await read(chapter, active)).body,
    );
  }

  bool canOpen(BookChapter chapter) =>
      (_readable.contains(chapter.id) ||
          _readingProofs.containsKey(chapter.id)) &&
      books.policy.textAllowed(_chapterById[chapter.id]!.chapter.title);

  BookWorkReadingProof? readingProof(BookChapter chapter) {
    final edition = live;
    final fingerprint = _readingProofs[chapter.id];
    if (edition == null || fingerprint == null) return null;
    return (
      bookId: book.id,
      chapterId: chapter.id,
      branch: edition.branch,
      edition: edition.revision,
      fingerprint: fingerprint,
    );
  }

  bool canSupplement(BookChapter chapter) =>
      live != null &&
      canEditStory &&
      allowed &&
      book.sourceId != 'local' &&
      !books.store.vault.isPrivate(book.id) &&
      !_readable.contains(chapter.id) &&
      _chapterById.containsKey(chapter.id) &&
      books.policy.textAllowed(_chapterById[chapter.id]!.chapter.title);

  /// Only an explicit foreground page turn may bring in another original.
  /// No history entry, background download, or change to earlier editions.
  Future<void> includeForReading(
    BookChapter requested,
    CancellationToken token, {
    required Future<bool> Function() allowDownload,
  }) async {
    if (canOpen(requested)) return;
    if (!canSupplement(requested)) {
      throw const FormatException('此版本没有固定本章底本，请打开分支的最新版本');
    }
    final chapter = _chapterById[requested.id]!.chapter;
    final variants = BookChapterVariants(books, book, chapter);
    Future<void> verify() async {
      token.check();
      if (!canSupplement(chapter) ||
          await variants.editableWorkBranch(
                live!.branch,
                live!.revision,
                token,
              ) ==
              null) {
        throw const FormatException('分支已更新，请重新打开最新版本');
      }
      token.check();
    }

    await verify();
    if (await books.store.provenTextFingerprint(book, chapter) == null) {
      if (!await allowDownload()) {
        throw const FormatException('本章还没有可用的离线正文');
      }
      await verify();
      await books.download(book, chapter, token);
    }
    final snapshot = await BookReadingSnapshotReader(
      books,
    ).read(book, chapter, token);
    await verify();
    _readingProofs.putIfAbsent(chapter.id, () => snapshot.proofFingerprint);
  }

  static BookWorkReading fromWork({
    required BookChapterVariants variants,
    required BookWorkBranch branch,
    required BookWorkRevision revision,
    required BookWorkEdition edition,
  }) {
    final books = variants.books;
    final book = variants.book;
    final reader = BookChapterVariants(books, book, variants.chapter);
    final edits = {for (final item in edition.changed) item.chapter.id: item};
    final proofs = edition.proofs ?? const <String, String>{};
    final adopted = edits.keys.toSet().difference(edition.baseOnly);
    return BookWorkReading._(
      books: books,
      book: book,
      label: '${branch.name} · 版本 ${revision.number}',
      scope: liveWorkReadingScope(branch.id, revision.id),
      live: (branch: branch.id, revision: revision.id),
      canEditStory:
          branch.state == BookWorkBranchState.active &&
          branch.head == revision.id,
      chapters: edition.catalog,
      readable: {...edits.keys, ...proofs.keys},
      pinnedProofs: proofs,
      evidenceVersions: {
        for (final edit in edition.changed) edit.chapter.id: edit.revision,
      },
      firstAdopted: edition.catalog.indexWhere(
        (chapter) => adopted.contains(chapter.id),
      ),
      adopted: adopted,
      stageCheckpoints: edition.stageCheckpoints,
      stageFacts: edition.stageFacts,
      loadWritingOutlines: (through, token) =>
          reader.writingOutlines(branch.id, edition, through, token),
      adoptedRevision: (chapter, token) async {
        if (!adopted.contains(chapter.id)) return null;
        final edit = edits[chapter.id]!;
        await variants.requireReadableWorkBranch(branch.id, token);
        final text = await reader.readWorkChapter(edit, token);
        await variants.requireReadableWorkBranch(branch.id, token);
        return (edit.revision, text);
      },
      load: (chapter, token) async {
        await variants.requireReadableWorkBranch(branch.id, token);
        final BookWorkReadText result;
        if (edits[chapter.id] case final edit?) {
          final text = await reader.readWorkChapter(edit, token);
          result = (
            body: text.modified,
            adopted: !edition.baseOnly.contains(chapter.id),
            stageSummary: text.stageSummary,
          );
        } else {
          final proof = proofs[chapter.id]!;
          final text = await BookReadingSnapshotReader(
            books,
          ).readBranch(book, chapter, token, fingerprint: proof);
          result = (body: text.body, adopted: false, stageSummary: null);
        }
        await variants.requireReadableWorkBranch(branch.id, token);
        return result;
      },
    );
  }

  static BookWorkReading fromArchive({
    required BooksRepository books,
    required Book book,
    required BookWorkArchive work,
    required ArchivedWorkBranch branch,
    required int version,
  }) {
    final library = books.localBooks;
    final originals = {for (final item in branch.chapters) item.id: item};
    final (edits, checkpoints) = _archiveEdition(work, branch, version);
    final missing = work.missingAt(branch, version);
    final chapters = branch.chapters
        .map((item) => library.archiveChapter(book, item))
        .toList();
    final adopted = {
      for (final chapter in chapters)
        if (edits[chapter.uri.fragment] case final edit?
            when edit.modified != edit.original ||
                work.stageSummaryFor(edit) != null)
          chapter.id,
    };
    return BookWorkReading._(
      books: books,
      book: book,
      label: version == 0
          ? '${branch.name} · 原作底本'
          : '${branch.name} · 版本 $version',
      scope: restoredWorkReadingScope(book, branch.name, version),
      recovered: (branch: branch, version: version),
      chapters: chapters,
      readable: {
        for (final chapter in chapters)
          if (!missing.contains(chapter.uri.fragment) ||
              edits.containsKey(chapter.uri.fragment))
            chapter.id,
      },
      evidenceVersions: {
        for (final chapter in chapters)
          if (edits[chapter.uri.fragment] case final edit?)
            chapter.id: edit.chapterRevision,
      },
      firstAdopted: chapters.indexWhere((item) => adopted.contains(item.id)),
      adopted: adopted,
      stageCheckpoints: List.unmodifiable(checkpoints),
      stageFacts: _archivedStageFacts(edits, checkpoints),
      openArchivedStageEdition: work.stageCheckpoints.isEmpty
          ? null
          : (version) => fromArchive(
              books: books,
              book: book,
              work: work,
              branch: branch,
              version: version,
            ),
      loadStory: (first, through, token) => _readArchivedStory(
        books,
        book,
        work,
        chapters.getRange(first - 1, through),
        originals,
        edits,
        through,
        token,
      ),
      load: (chapter, token) async {
        final edit = edits[chapter.uri.fragment];
        final base = originals[chapter.uri.fragment]!;
        if (!books.policy.textAllowed(base.origin)) {
          throw const ContentBlocked();
        }
        final text = await library.archivedText(
          book,
          work,
          edit?.modified ?? base.text,
          token.check,
        );
        final prepared = books.chapterPolicy.prepare(book, chapter, text);
        return (
          body: edit == null
              ? cleanPreparedReadingText(books, book, book, chapter, prepared)
              : prepared,
          adopted: adopted.contains(chapter.id),
          stageSummary: edit == null || prepared != text
              ? null
              : work.stageSummaryFor(edit),
        );
      },
    );
  }

  static (Map<String, ArchivedWorkChange>, List<BookWorkStageCheckpointRef>)
  _archiveEdition(
    BookWorkArchive work,
    ArchivedWorkBranch branch,
    int version,
  ) {
    final checkpoints = <BookWorkStageCheckpointRef>[];
    void addCheckpoint(ArchivedWorkChange change, int version) {
      if (work.stageCheckpoints[change.id] case final checkpoint?) {
        checkpoints.add((
          revision: change.id,
          version: version,
          checkpoint: checkpoint,
        ));
      }
    }

    final edits = BookWorkArchive.changesAt(
      branch,
      version,
      visit: work.stageCheckpoints.isEmpty ? null : addCheckpoint,
    );
    return (edits, checkpoints);
  }

  static Future<BookWorkStoryIndex> _readArchivedStory(
    BooksRepository books,
    Book book,
    BookWorkArchive work,
    Iterable<BookChapter> chapters,
    Map<String, ArchivedWorkChapter> originals,
    Map<String, ArchivedWorkChange> edits,
    int through,
    CancellationToken token,
  ) async {
    final notes = <BookWorkStorySource>[];
    var withoutNotes = 0;
    for (final chapter in chapters) {
      token.check();
      final key = chapter.uri.fragment;
      final edit = edits[key];
      withoutNotes++;
      if (edit == null ||
          !books.policy.textAllowed(chapter.title) ||
          !books.policy.textAllowed(originals[key]!.origin)) {
        continue;
      }
      final before = notes.length;
      String? evidenceBody;
      for (final entry in edit.notes) {
        if (entry.visibleThrough(through) &&
            books.policy.textAllowed(entry.searchable)) {
          if (entry.draftEvidence case final evidence?
              when entry.revision == edit.chapterRevision) {
            evidenceBody ??= await books.localBooks.archivedText(
              book,
              work,
              edit.modified,
              token.check,
            );
            readStoryTextEvidence(evidence, evidenceBody);
          }
          notes.add((
            chapter: chapter,
            entry: entry,
            revision: edit.chapterRevision,
          ));
        }
      }
      if (notes.length > before) withoutNotes--;
    }
    return (notes: reviewWorkStoryNotes(notes), withoutNotes: withoutNotes);
  }

  Future<BookWorkReadText> read(
    BookChapter requested,
    CancellationToken token,
  ) async {
    token.check();
    final chapter = _chapterById[requested.id]?.chapter;
    if (chapter == null ||
        !_readable.contains(chapter.id) &&
            !_readingProofs.containsKey(chapter.id)) {
      throw const FormatException('此版本缺少本章底本，可在全书分支中补齐后打开新版本。');
    }
    final vault = books.store.vault;
    await vault.ensureLoaded();
    await books.chapterPolicy.load();
    await books.readingCleanup.load();
    final private = vault.isPrivate(book.id);
    final session = private ? vault.captureSession() : null;
    final lease = books.downloadGuard.lease();
    final display = books.chapterPolicy.displayRevision;
    final cleanup = books.readingCleanup.revision;
    void require() {
      token.check();
      books.requireBook(book, chapter);
      if (!books.policy.textAllowed(label) ||
          private != vault.isPrivate(book.id) ||
          lease != books.downloadGuard.lease() ||
          display != books.chapterPolicy.displayRevision ||
          cleanup != books.readingCleanup.revision) {
        throw const ContentBlocked();
      }
      if (session != null) vault.checkSession(session);
    }

    require();
    final BookWorkReadText text;
    if (_readingProofs[chapter.id] case final proof?) {
      final variants = BookChapterVariants(books, book, chapter);
      await variants.requireReadableWorkBranch(live!.branch, token);
      final snapshot = await BookReadingSnapshotReader(
        books,
      ).readBranch(book, chapter, token, fingerprint: proof);
      await variants.requireReadableWorkBranch(live!.branch, token);
      text = (body: snapshot.body, adopted: false, stageSummary: null);
    } else {
      text = await _load(chapter, token);
    }
    require();
    if (!books.policy.textAllowed(text.body)) throw const ContentBlocked();
    return (
      body: text.body,
      adopted: text.adopted,
      stageSummary: visibleStageSummary(chapter, text.stageSummary),
    );
  }

  /// Reads a fixed history in chapter order, sharing proof checks for its base.
  Future<void> visitPublicSearchBatch(
    List<BookChapter> requested,
    CancellationToken token,
    void Function() checkScope,
    FutureOr<void> Function(int index, String? body) visit,
  ) async {
    final branchId = live?.branch;
    if (branchId == null || book.sourceId == 'local') {
      throw const FormatException('此版本暂不支持离线正文检索');
    }
    if (requested.isEmpty) return;
    final chapters = [
      for (final chapter in requested)
        _chapterById[chapter.id]?.chapter ??
            (throw const FormatException('章节不在此分支版本中')),
    ];
    final variants = BookChapterVariants(books, book, chapters.first);

    void require() {
      token.check();
      checkScope();
      if (!allowed || books.store.vault.isPrivate(book.id)) {
        throw const ContentBlocked();
      }
    }

    require();
    await variants.requireReadableWorkBranch(branchId, token);
    await BookReadingSnapshotReader(books).visitPublicBatch(
      book,
      chapters,
      token,
      require,
      (index, snapshot) async {
        final chapter = chapters[index];
        String? body = snapshot?.body;
        if (_evidenceVersions.containsKey(chapter.id)) {
          try {
            body = (await read(chapter, token)).body;
          } on FormatException {
            body = null;
          }
        }
        require();
        await visit(
          index,
          body != null && books.policy.textAllowed(body) ? body : null,
        );
      },
      pinnedProofs: {
        for (final chapter in chapters)
          if (!_evidenceVersions.containsKey(chapter.id))
            chapter.id:
                ?(_pinnedProofs[chapter.id] ?? _readingProofs[chapter.id]),
      },
    );
    await variants.requireReadableWorkBranch(branchId, token);
    require();
  }
}
