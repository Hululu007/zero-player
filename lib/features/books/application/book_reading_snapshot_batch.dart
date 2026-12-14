part of 'book_reading_snapshot.dart';

extension BookReadingSnapshotBatch on BookReadingSnapshotReader {
  static const chapterLimit = BookStoreTextBatch.chapterLimit;

  /// Supplies visible snapshots within a bounded proof transaction.
  Future<void> visitPublicBatch(
    Book book,
    List<BookChapter> chapters,
    CancellationToken token,
    void Function() checkScope,
    FutureOr<void> Function(int index, BookReadingSnapshot?) visit, {
    Map<String, String>? pinnedProofs,
  }) async {
    checkScope();
    token.check();
    if (book.kind != BookKind.text || book.sourceId == 'local') {
      throw const FormatException('此作品暂不支持离线正文检索');
    }
    final vault = books.store.vault;
    final bookId = book.id;
    await vault.ensureLoaded();
    await books.ensureSourceRiskLoaded();
    await books.chapterPolicy.load();
    await books.readingCleanup.load();
    final lease = books.downloadGuard.lease();
    final chapterPolicy = books.chapterPolicy.displayRevision;
    final cleanup = books.readingCleanup.revision;
    final policy = _displayPolicy(book);

    var movedToPrivate = vault.isPrivate(bookId);
    var disabled = false;
    void trackPrivacy() {
      if (vault.isPrivate(bookId)) movedToPrivate = true;
    }

    void trackModule() {
      if (!books.kindAllowed(book.kind)) disabled = true;
    }

    void requireBatch() {
      token.check();
      checkScope();
      if (movedToPrivate || vault.isPrivate(bookId)) {
        throw const ContentBlocked('私密书籍仅支持本机处理');
      }
      if (books.closing ||
          disabled ||
          !books.kindAllowed(book.kind) ||
          lease != books.downloadGuard.lease() ||
          chapterPolicy != books.chapterPolicy.displayRevision ||
          cleanup != books.readingCleanup.revision) {
        throw const ContentBlocked('阅读授权或显示规则已变化');
      }
    }

    vault.addListener(trackPrivacy);
    books.moduleChanges.addListener(trackModule);
    try {
      requireBatch();
      if (!books.bookAllowed(book)) throw const ContentBlocked();
      await books.downloadGuard.withReadValidation(lease, (validate) async {
        await books.store.visitPublicProvenTextBatch(
          book,
          chapters,
          requireBatch,
          (index, version) async {
            final chapter = chapters[index];
            BookReadingSnapshot? snapshot;
            if (version != null && _supportsSnapshotChapter(chapter)) {
              try {
                requireBatch();
                books.requireBook(book, chapter);
                await validate(version.text.evidence);
                snapshot = await _snapshotProven(
                  book,
                  chapter,
                  version.text,
                  version.fingerprint,
                  policy,
                  token,
                  requireBatch,
                );
              } on Exception catch (error) {
                requireBatch();
                if (error is! FormatException && error is! ContentBlocked) {
                  rethrow;
                }
              }
            }
            requireBatch();
            await visit(index, snapshot);
          },
          pinnedProofs: pinnedProofs,
        );
      });
      requireBatch();
      if (!books.bookAllowed(book)) throw const ContentBlocked();
    } finally {
      vault.removeListener(trackPrivacy);
      books.moduleChanges.removeListener(trackModule);
    }
  }
}
