part of 'book_reader_page.dart';

ChapterPresentation _chapterPresentation(String title, String body) =>
    chapterPresentation(title, body);

Future<void> openBookWorkReader(
  BuildContext context,
  BookWorkReading work, {
  BookChapter? preferred,
  int? offset,
  PlatformServices? platform,
  bool replace = false,
  bool continueAiRewrite = false,
  int? continueAiWritingThrough,
}) async {
  if (!work.allowed) return;
  final available = work.chapters.where(work.canOpen);
  final initial =
      available.where((item) => item.id == preferred?.id).firstOrNull ??
      available.firstOrNull;
  if (initial == null) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('此版本没有可读的离线章节')));
    return;
  }
  final route = BookPageRoute<void>(
    edgeBack: false,
    builder: (_) => BookVaultGate(
      store: work.books.store,
      bookId: work.book.id,
      builder: (_) => BookReaderPage(
        repository: work.books,
        book: work.book,
        chapters: work.chapters,
        initial: initial,
        initialWorkOffset: initial.id == preferred?.id ? offset : null,
        workReading: work,
        platform: platform,
        openAiWorkbench: continueAiRewrite,
        continuingAiRewrite: continueAiRewrite,
        continuingAiWritingThrough: continueAiWritingThrough,
      ),
    ),
  );
  final navigator = Navigator.of(context, rootNavigator: true);
  if (replace) {
    await navigator.pushReplacement<void, void>(route);
  } else {
    await navigator.push(route);
  }
  await route.completed;
}

extension _TextReaderWorkEdition on _BookReaderPageState {
  bool get _showChapterTitle =>
      _books.bookAllowed(widget.book) &&
      (widget.workReading == null ||
          widget.workReading!.allowed &&
              _books.policy.textAllowed(_chapter.title));

  Future<void> _openInitialChapter() async {
    final work = widget.workReading;
    if (work == null) {
      final mapped = widget.initialLocation;
      await _open(
        widget.initial,
        resume: true,
        location: mapped == null
            ? null
            : readerProgress(mapped.fraction, offset: mapped.offset),
      );
      return;
    }
    if (widget.initialWorkOffset case final offset?) {
      await _open(widget.initial, location: readerProgress(0, offset: offset));
      return;
    }
    final saved = await _books.store
        .editionPosition(widget.book, work.scope)
        .onError((_, _) => null);
    if (!mounted || _token != null) return;
    final chapter = saved == null
        ? null
        : work.chapters
              .where((item) => item.id == saved.chapterId && work.canOpen(item))
              .firstOrNull;
    await _open(
      chapter ?? widget.initial,
      location: chapter == null
          ? null
          : readerProgress(saved!.fraction, offset: saved.offset),
    );
  }

  Future<void> _loadWorkChapter(
    BookWorkReading work,
    BookChapter chapter,
    CancellationToken token,
    ReaderProgress? location,
  ) async {
    final current = await work.read(chapter, token);
    if (!mounted || token.isCancelled) return;
    final text = _chapterPresentation(chapter.title, current.body).text;
    _progress.value = location ?? readerProgress(0);
    _update(() {
      _text = text;
      _setTextMarkVersion(chapter);
      _sourceStatus = '${work.label} · ${current.adopted ? '分支正文' : '原作底本'}';
      _workProvenance = current.adopted
          ? '分支正文'
          : work.followsBranchPoint(chapter)
          ? '原作底本\n后文尚未衔接'
          : '原作底本';
      _loading = false;
    });
    unawaited(_reloadTextMarks());
    _restoreAutomation();
    _savePosition();
  }

  bool Function()? _editionPositionAccess() {
    final work = widget.workReading;
    if (work == null) return null;
    final chapter = _chapter;
    final vault = _books.store.vault;
    final private = vault.isPrivate(widget.book.id);
    final session = private ? vault.captureSession() : null;
    final lease = _books.downloadGuard.lease();
    return () {
      if (!work.allowed ||
          !work.canOpen(chapter) ||
          private != vault.isPrivate(widget.book.id) ||
          lease != _books.downloadGuard.lease()) {
        return false;
      }
      if (session == null) return true;
      try {
        vault.checkSession(session);
        return true;
      } on VaultLockedException {
        return false;
      }
    };
  }
}
