part of 'book_detail_page.dart';

extension _BookDetailWorkReading on _BookDetailPageState {
  bool get _canBackUpRecoveredWork =>
      isArchivedBookWork(_book) &&
      !_books.store.vault.isPrivate(_book.id) &&
      !_books.policy.supervision.enabled &&
      !_books.policy.supervision.corrupted;

  Future<void> _backUpRecoveredWork(CancellationToken token) async {
    final book = _book;
    await _books.localBooks.backupRecoveredArchive(
      book,
      token,
      visible: () => mounted && _book.id == book.id && _pageBookAllowed,
    );
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('已保存作品包')));
    }
  }

  bool get _canChooseEdition =>
      _book.kind == BookKind.text &&
      _chapters.isNotEmpty &&
      (isArchivedBookWork(_book) ||
          (!_local || supportsLocalTextBranches(_book)) && _saved.isNotEmpty);

  Future<void> _chooseEdition(CancellationToken token) async {
    final book = _book;
    final catalog = _chapters;
    final vault = _books.store.vault;
    final private = vault.isPrivate(book.id);
    if (private && !vault.unlocked) return;
    final session = private ? vault.captureSession() : null;
    final lease = _books.downloadGuard.lease();
    bool allowed() {
      if (!mounted ||
          token.isCancelled ||
          !_pageBookAllowed ||
          book.id != _book.id ||
          lease != _books.downloadGuard.lease() ||
          private != vault.isPrivate(book.id)) {
        return false;
      }
      if (session == null) return true;
      try {
        vault.checkSession(session);
        return true;
      } on VaultLockedException {
        return false;
      }
    }

    final archive = isArchivedBookWork(book);
    final imported = supportsLocalTextBranches(book);
    final proofs = archive || imported
        ? null
        : await _books.store.provenTextFingerprints(book);
    if (!mounted || !allowed()) return;
    final chapters = catalog.where(
      (item) =>
          _books.policy.textAllowed(item.title) &&
          (archive ||
              (imported
                  ? _saved.contains(item.id)
                  : proofs!.containsKey(item.id))),
    );
    final chapter =
        chapters.where((item) => item.id == _last).firstOrNull ??
        chapters.firstOrNull;
    if (chapter == null) throw const FormatException('阅读分支需要已校验的离线正文');
    final changes = Listenable.merge([
      _books.policy,
      _books.sourceRiskChanges,
      vault,
    ]);

    Future<void> open(BuildContext current, BookWorkReading work) async {
      if (!allowed()) return;
      await openBookWorkReader(
        current,
        work,
        preferred: chapter,
        offlineChapterIds: _offline && !_local
            ? Set.unmodifiable(_saved)
            : null,
        platform: widget.services.platform,
      );
    }

    if (archive) {
      await showArchivedBookHistory(
        context,
        books: _books,
        book: book,
        chapter: chapter,
        allowed: allowed,
        accessChanges: changes,
        openReading: open,
      );
    } else {
      await showBookWorkBranches(
        context,
        variants: BookChapterVariants(
          _books,
          book,
          chapter,
          stillAllowed: allowed,
        ),
        catalog: catalog,
        token: token,
        allowed: allowed,
        accessChanges: changes,
        openReading: open,
      );
    }
  }
}
