part of 'local_book_library.dart';

bool isArchivedBookWork(Book book) =>
    book.sourceId == 'local' &&
    book.uri.scheme == 'book' &&
    book.uri.fragment == 'work';

bool supportsLocalTextBranches(Book book) =>
    book.sourceId == 'local' &&
    book.kind == BookKind.text &&
    book.uri.scheme == 'book' &&
    book.uri.fragment.isEmpty &&
    _localOriginalDigest.hasMatch(book.uri.path) &&
    (book.documentFormat == 'txt' || book.documentFormat.isEmpty);

final _localOriginalDigest = RegExp(r'^[0-9a-f]{64}$');

final class ArchivedBookWorkPreview {
  const ArchivedBookWorkPreview._(
    this.work,
    this.book,
    this.alreadyInLibrary,
    this.original,
    this._file,
  );
  final BookWorkArchive work;
  final Book book;
  final bool alreadyInLibrary;
  final BookOriginal? original;
  final File _file;
}

extension LocalBookWorkArchive on LocalBookLibrary {
  Future<ArchivedBookWorkPreview> previewArchive(
    File file,
    CancellationToken token,
  ) => BookWorkArchiveReader.open(file, token, (reader) async {
    final book = _archiveBook(reader);
    await store.vault.ensureLoaded();
    _checkWorkAccess(book);
    _checkArchiveManifest(reader.work);
    await _readWorkOriginal(reader, () {
      token.check();
      _checkWorkAccess(book);
    });
    for (final digest in reader.work.bodyReferences) {
      _checkWorkAccess(book);
      _checkArchiveText(await reader.text(digest));
    }
    for (final item in reader.work.translations) {
      await readArchivedTranslations(
        reader,
        item,
        () => _checkWorkAccess(book),
        _checkArchiveText,
      );
    }
    final duplicate = await store.entry(book) != null;
    token.check();
    _checkWorkAccess(book);
    return ArchivedBookWorkPreview._(
      reader.work,
      book,
      duplicate,
      reader.original,
      file,
    );
  });

  Future<Book> restoreArchive(
    ArchivedBookWorkPreview work,
    CancellationToken token,
  ) async {
    final book = work.book;
    await store.vault.ensureLoaded();
    var policyChanged = false;
    void invalidate() => policyChanged = true;
    void check() {
      token.check();
      if (policyChanged) throw const ContentBlocked('导入期间内容规则已变化');
      _checkWorkAccess(book);
    }

    policy.addListener(invalidate);
    try {
      return await BookWorkArchiveReader.open(work._file, token, (
        reader,
      ) async {
        check();
        if (_archiveBook(reader).id != book.id) {
          throw const FormatException('作品包已变化，请重新选择');
        }
        _checkArchiveManifest(reader.work);
        final original = await _readWorkOriginal(reader, check);
        return store.db.atomic(() async {
          store.db.beforeCommit(check);
          final existing = await store.entry(book);
          final manifest = reader.work.toJson();
          final registered = {
            'manifest': manifest,
            'digest': versionTextDigest(jsonEncode(manifest)),
            if (original != null) 'originalDigest': original.identity.digest,
          };
          if (existing != null &&
              jsonEncode(await store.readBookValue(book, _archiveKey(book))) !=
                  jsonEncode(registered)) {
            throw const FormatException('书库已有同标识的不同作品记录');
          }
          final chapters = await _restoreArchiveOriginals(book, reader, check);
          await _restoreArchiveExtras(book, reader, check);
          await restoreArchivedTranslations(
            store,
            book,
            reader,
            check,
            _checkArchiveText,
            apply: existing == null,
          );
          await store.saveBook(book, chapters: chapters, favorite: true);
          if (existing == null) {
            await store.restoreArchiveReading(book, reader.work, check);
          }
          if (original != null) {
            await _retainOriginal(
              book,
              original.identity.filename,
              original.bytes,
            );
          }
          await store.writeBookValue(book, _archiveKey(book), registered);
          check();
          return book;
        }, tables: {'app_meta'});
      });
    } catch (error) {
      if (!isSqliteDiskFull(error)) rethrow;
      throw const FormatException('磁盘空间不足，无法恢复此作品包。请腾出空间后重试。');
    } finally {
      policy.removeListener(invalidate);
    }
  }

  Future<bool> hasArchivedOriginal(Book book) async =>
      isArchivedBookWork(book) && await _expectedOriginalDigest(book) != null;

  Future<BookArchiveOriginal?> _readWorkOriginal(
    BookWorkArchiveReader reader,
    void Function() check,
  ) async {
    check();
    final attachment = await reader.originalFile();
    if (attachment == null) return null;
    final (:identity, :bytes) = attachment;
    _checkTextSignature('.txt', bytes);
    final parsed = await parseTextBookOffThread(identity.filename, bytes);
    check();
    for (final section in parsed.sections) {
      check();
      _checkArchiveText(section.title);
      _checkArchiveText(section.text);
    }
    _verifyWorkOriginal(reader.work, identity, parsed, check);
    return attachment;
  }

  void _verifyWorkOriginal(
    BookWorkArchive work,
    BookOriginal identity,
    LocalBook parsed,
    void Function() check,
  ) {
    const mismatch = FormatException('作品包的章节底本与 TXT 原件不一致');
    final uri = Uri(scheme: 'book', path: identity.digest);
    final chapters = [
      for (final (index, section) in parsed.sections.indexed)
        (
          chapter: BookChapter(section.title, uri.replace(fragment: '$index')),
          text: versionTextDigest(section.text),
        ),
    ];
    final expected = {for (final item in chapters) item.chapter.id: item.text};
    for (final branch in work.branches) {
      check();
      if (branch.chapters.length != chapters.length) throw mismatch;
      for (final (index, saved) in branch.chapters.indexed) {
        check();
        final actual = chapters[index];
        if (saved.origin != BookWorkArchive.localTextOrigin ||
            saved.id != actual.chapter.id ||
            saved.title != actual.chapter.title ||
            saved.text != actual.text) {
          throw mismatch;
        }
      }
      for (final change in branch.history) {
        check();
        if (expected[change.chapter] != change.sourceText) throw mismatch;
      }
    }
  }

  Future<BookWorkArchive> archivedWork(Book book, void Function() check) async {
    check();
    if (!isArchivedBookWork(book) || !_bookAllowed(book)) {
      throw const ContentBlocked();
    }
    final original = _archiveRecord(
      await store.readBookValue(book, _archiveKey(book)),
    );
    final edited = await store.readBookValue(book, _archiveEditsKey(book));
    check();
    if (edited != null &&
        (edited is! Map || edited['base'] != original.digest)) {
      throw const FormatException('恢复分支与作品包底本不匹配');
    }
    final work = BookWorkArchive.fromJson(
      edited == null ? original.manifest : _archiveRecord(edited).manifest,
    );
    _checkArchiveText('${work.name} ${work.origin}');
    return work;
  }

  ({Map manifest, String digest}) _archiveRecord(Object? raw) {
    if (raw case {
      'manifest': final Map value,
      'digest': final String digest,
    } when versionTextDigest(jsonEncode(value)) == digest) {
      return (manifest: value, digest: digest);
    }
    throw const FormatException('作品包的历史清单损坏');
  }

  Future<String> archivedText(
    Book book,
    BookWorkArchive work,
    String digest,
    void Function() check,
  ) async {
    check();
    if (!isArchivedBookWork(book) || !_bookAllowed(book)) {
      throw const ContentBlocked();
    }
    if (!BookWorkArchive.hash.hasMatch(digest)) {
      throw const FormatException('历史正文的引用无效');
    }
    return _readArchivedBody(
      book,
      digest,
      work.originalWithDigest(digest),
      check,
    );
  }

  Future<String> _readArchivedBody(
    Book book,
    String digest,
    ArchivedWorkChapter? original,
    void Function() check,
  ) async {
    check();
    final raw = original == null
        ? await store.readBookValue(book, _archiveTextKey(book, digest))
        : await store.text(book, archiveChapter(book, original));
    check();
    if (raw is! String || versionTextDigest(raw) != digest) {
      throw const FormatException('缺少已核对的历史正文');
    }
    return _checkArchiveText(raw);
  }

  BookChapter archiveChapter(Book book, ArchivedWorkChapter item) =>
      BookWorkArchive.recoveredChapter(book, item);

  Book _archiveBook(BookWorkArchiveReader reader) => Book(
    'local',
    BookKind.text,
    reader.work.title,
    reader.work.author,
    Uri(scheme: 'book', path: reader.digest, fragment: 'work'),
    documentFormat: 'txt',
  );

  Future<List<BookChapter>> _restoreArchiveOriginals(
    Book book,
    BookWorkArchiveReader reader,
    void Function() check,
  ) async {
    final chapters = <BookChapter>[];
    final batch = <BookChapter, String>{};
    var units = 0;
    for (final item in reader.work.chapters) {
      check();
      final chapter = archiveChapter(book, item);
      final text = _checkArchiveText(await reader.text(item.text));
      chapters.add(chapter);
      batch[chapter] = text;
      units += text.length;
      if (batch.length >= 128 || units >= 512 * 1024) {
        await store.saveTexts(book, batch);
        batch.clear();
        units = 0;
      }
    }
    if (batch.isNotEmpty) await store.saveTexts(book, batch);
    return chapters;
  }

  Future<void> _restoreArchiveExtras(
    Book book,
    BookWorkArchiveReader reader,
    void Function() check,
  ) async {
    final originals = {for (final item in reader.work.chapters) item.text};
    for (final digest in reader.work.bodyReferences) {
      if (originals.contains(digest)) continue;
      check();
      final text = _checkArchiveText(await reader.text(digest));
      await store.writeBookValue(book, _archiveTextKey(book, digest), text);
    }
  }

  void _checkArchiveManifest(BookWorkArchive work) {
    _checkArchiveText('${work.title} ${work.author} ${work.origin}');
    for (final summary in work.stageSummaries.values) {
      _checkArchiveText(summary.text);
    }
    for (final stage in work.stageCheckpoints.values) {
      _checkArchiveText(stage.review.title);
      _checkArchiveText(stage.review.summary);
    }
    for (final snapshot in work.reading) {
      for (final note in snapshot.notes) {
        _checkArchiveText('${note['note']} ${note['quote']}');
      }
      for (final mark in snapshot.marks) {
        _checkArchiveText(mark.quote);
      }
    }
    final catalogs = Set<List<ArchivedWorkChapter>>.identity();
    for (final branch in work.branches) {
      _checkArchiveText(branch.name);
      if (catalogs.add(branch.chapters)) {
        for (final item in branch.chapters) {
          _checkArchiveText('${item.title} ${item.origin}');
        }
      }
      for (final item in branch.history) {
        for (final note in item.notes) {
          _checkArchiveText(note.searchable);
        }
      }
    }
  }

  String _checkArchiveText(String text) {
    if (!policy.textAllowed(text)) throw const ContentBlocked('作品包的内容受当前规则限制');
    return text;
  }

  String _archiveKey(Book book) => 'books_variants:${book.id}:archive';
  String _archiveEditsKey(Book book) => '${_archiveKey(book)}:editions';
  String _archiveTextKey(Book book, String digest) =>
      '${_archiveKey(book)}:text:$digest';
}
