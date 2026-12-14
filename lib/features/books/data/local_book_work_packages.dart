part of 'local_book_library.dart';

final class LocalBookWorkPreview {
  const LocalBookWorkPreview._(this._file, this.bookId, this.alreadyInLibrary);
  final LocalBookWorkFile _file;
  final bool alreadyInLibrary;
  final String bookId;
  BookOriginal get original => _file.original;
  int get creativeCopies => _file.drafts.length;
}

extension LocalBookWorkPackages on LocalBookLibrary {
  Future<void> backupWork(
    Book book,
    CancellationToken token, {
    ProtectedBookExport? output,
  }) async {
    await store.vault.ensureLoaded();
    _checkWorkAccess(book);
    await _useOriginal(book, token, (original, bytes, _, verifyOriginal) async {
      void check() {
        verifyOriginal();
        _checkWorkAccess(book);
      }

      check();
      final (drafts, saved) = await store.db.transaction(
        () async => (
          BookCreativeDrafts.validateSnapshot(
            await store.readBookValue(
              book,
              BookCreativeDrafts.storageKey(book),
            ),
          ),
          await store.entry(book),
        ),
      );
      _checkDraftPolicy(drafts);
      final position = switch (saved) {
        BookShelfEntry(
          last: final String last,
          position: final fraction,
          textOffset: final offset,
          chapters: final chapters,
        )
            when chapters.any((chapter) => chapter.id == last) =>
          (chapter: last, fraction: fraction, offset: offset),
        _ => null,
      };
      check();
      final package = LocalBookWorkFile(original, bytes, drafts, position);
      final base = String.fromCharCodes(
        p.basenameWithoutExtension(original.filename).runes.take(85),
      );
      await (output ?? ProtectedBookExport()).saveGenerated(
        '$base.${LocalBookWorkFile.extension}',
        'application/octet-stream',
        cancellation: token,
        validate: check,
        write: (stage) => package.write(stage, check),
      );
    });
  }

  Future<LocalBookWorkPreview> previewWork(
    File file,
    CancellationToken token,
  ) async {
    _requireImportAllowed();
    final package = await LocalBookWorkFile.read(file, token);
    await store.vault.ensureLoaded();
    final original = package.original;
    final book = Book(
      'local',
      BookKind.text,
      p.basenameWithoutExtension(original.filename),
      '',
      Uri(scheme: 'book', path: original.digest),
      documentFormat: original.format,
    );
    token.check();
    _checkWorkAccess(book);
    _checkDraftPolicy(package.drafts);
    await _mergeDrafts(book, package.drafts);
    final duplicate = await store.entry(book) != null;
    token.check();
    _checkWorkAccess(book);
    return LocalBookWorkPreview._(package, book.id, duplicate);
  }

  Future<Book> restoreWork(
    LocalBookWorkPreview work,
    CancellationToken token,
  ) => _importLocalBytes(
    work.original.filename,
    '.${work.original.format}',
    work._file.bytes,
    restore: work._file,
    cancellation: token,
  );

  void _checkWorkAccess(Book book) {
    _requireImportAllowed();
    if (book.sourceId != 'local' ||
        !_bookAllowed(book) ||
        store.vault.isPrivate(book.id)) {
      throw const ContentBlocked('当前书籍不允许备份或恢复到普通书架');
    }
  }

  void _checkDraftPolicy(Map<String, Object?> drafts) {
    BookCreativeDrafts.requireSnapshotText(drafts, (text) {
      if (!policy.textAllowed(text)) {
        throw const ContentBlocked('作品包中的创意副本受内容规则限制');
      }
    });
  }

  Future<Map<String, Object?>> _mergeDrafts(
    Book book,
    Map<String, Object?> incoming,
  ) async {
    final key = BookCreativeDrafts.storageKey(book);
    return BookCreativeDrafts.mergeSnapshots(
      await store.readBookValue(book, key),
      incoming,
    );
  }

  Future<void> _restoreWorkExtras(
    Book book,
    Iterable<BookChapter> chapters,
    LocalBookWorkFile package,
    bool alreadyOnShelf,
  ) async {
    _checkWorkAccess(book);
    final drafts = await _mergeDrafts(book, package.drafts);
    if (drafts.isNotEmpty) {
      await store.writeBookValue(
        book,
        BookCreativeDrafts.storageKey(book),
        drafts,
      );
    }
    if (package.position case final position?) {
      final chapter = chapters
          .where((chapter) => chapter.id == position.chapter)
          .firstOrNull;
      if (chapter == null) throw const FormatException('作品包的阅读位置超出目录');
      if (!alreadyOnShelf) {
        await store.saveReadingPosition(
          book,
          chapter,
          position.fraction,
          position.offset,
        );
      }
    }
  }
}
