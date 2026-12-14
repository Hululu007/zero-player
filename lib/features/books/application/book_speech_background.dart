import 'package:flutter/foundation.dart' show Listenable;

import '../../../core/network/cancellation_token.dart';
import '../../../core/persistence/metadata_domain.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../data/book_vault.dart';
import '../data/books_repository.dart';
import '../data/local_book_library.dart';
import '../domain/book.dart';
import '../domain/book_text_version.dart';
import 'book_adopted_translations.dart';
import 'book_reading_snapshot.dart';
import 'book_work_reading.dart';
import 'reader_local_speech.dart';
import 'reader_offline_speech.dart';

Future<ReaderSpeechBackgroundAccess> prepareBookSpeechBackground(
  BooksRepository books,
  Book book,
  BookChapter chapter,
  CancellationToken token, {
  required bool Function(String) matchesSource,
  BookWorkReading? work,
  VersionAnchor? selection,
  ({String language, String digest})? translation,
}) async {
  final vault = books.store.vault;
  final fromSource = book.sourceId != 'local';
  await vault.ensureLoaded();
  await books.chapterPolicy.load();
  await books.readingCleanup.load();
  if (fromSource) await books.ensureSourceRiskLoaded();
  token.check();
  final private = vault.isPrivate(book.id);
  final session = private ? vault.captureSession() : null;
  final policy = books.downloadGuard.lease().policy;
  final display = books.chapterPolicy.displayRevision;
  final cleanup = books.readingCleanup.revision;

  bool allowed() {
    if (books.closing ||
        vault.isPrivate(book.id) != private ||
        policy != books.downloadGuard.lease().policy ||
        display != books.chapterPolicy.displayRevision ||
        cleanup != books.readingCleanup.revision ||
        (fromSource &&
            (!books.sourceRisksReady || books.sourceRiskMutationPending)) ||
        work?.allowed == false) {
      return false;
    }
    try {
      if (session != null) vault.checkSession(session);
      books.requireBook(book, chapter);
      return true;
    } on ContentBlocked {
      return false;
    } on VaultLockedException {
      return false;
    }
  }

  Future<void> verify(CancellationToken request) =>
      books.runChapterModelWork(request, (active) async {
        await books.store.db.transaction(() async {
          void require() {
            active.check();
            if (!allowed()) throw const ContentBlocked();
          }

          require();
          final body = await readBookSpeechBody(
            books,
            book,
            chapter,
            active,
            work,
            selection: selection,
          );
          require();
          if (!matchesSource(body)) {
            throw const FormatException('正文显示版本已变化，请重新打开章节');
          }
          if (translation != null) {
            final adopted = BookAdoptedTranslations(books);
            final current = await adopted.load(book, chapter, body, require);
            if (!current.any(
              (item) =>
                  item.language == translation.language &&
                  item.digest == translation.digest,
            )) {
              throw const FormatException('已采用译文已变化，请重新打开译文');
            }
          }
          require();
        });
      });

  return (
    title: private ? '私密朗读' : book.title,
    isPrivate: private,
    location: (bookId: book.id, chapterId: chapter.id, edition: work?.scope),
    allowed: allowed,
    rules: Listenable.merge([
      books.policy,
      books.moduleChanges,
      books.sourceRiskChanges,
      books.readingCleanup,
      vault,
    ]),
    revisions: books.store.db.changesFor(
      const {'app_meta'},
      metadataDomains: const {MetadataDomain.books},
    ),
    verify: verify,
  );
}

Future<String> readBookSpeechBody(
  BooksRepository books,
  Book book,
  BookChapter chapter,
  CancellationToken token,
  BookWorkReading? work, {
  VersionAnchor? selection,
}) async {
  if (work != null) {
    final body = (await work.read(chapter, token)).body;
    if (selection != null &&
        !bookSpeechWorkChapter(work, chapter, body).resolves(selection)) {
      throw const FormatException('分支的朗读正文已变化，请重新选择');
    }
    return body;
  }
  if (selection != null) {
    final snapshot = await BookReadingSnapshotReader(
      books,
    ).readLocal(book, chapter, token);
    snapshot.locate(selection);
    return snapshot.body;
  }
  if (isArchivedBookWork(book)) {
    final archive = await books.localBooks.archivedWork(book, token.check);
    final edition = BookWorkReading.fromArchive(
      books: books,
      book: book,
      work: archive,
      branch: archive.primary,
      version: 0,
    );
    return (await edition.read(chapter, token)).body;
  }
  if (book.sourceId != 'local') {
    return (await BookReadingSnapshotReader(
      books,
    ).readLocal(book, chapter, token)).body;
  }
  final saved = await books.offlineText(book, chapter, token);
  token.check();
  if (saved.body case final body?) {
    final prepared = books.chapterPolicy.prepare(book, chapter, body);
    return cleanPreparedReadingText(books, book, book, chapter, prepared);
  }
  throw const FormatException('本地章节正文暂不可读');
}

VersionChapter bookSpeechWorkChapter(
  BookWorkReading work,
  BookChapter chapter,
  String body,
) => work.displayChapter(chapter, body);

PrepareReaderSpeechCache prepareBookCachedLocalSpeech(
  ReaderLocalSpeechCache cache,
  BooksRepository books,
  Book book,
  String version,
) => (source, lifetime) {
  final revision = cache.cache.clearRevision(book);
  bool allowed() =>
      !lifetime.isCancelled &&
      !source.isPrivate &&
      source.allowed() &&
      cache.cache.clearRevision(book) == revision;

  void require(CancellationToken active) {
    active.check();
    if (!allowed()) throw const RequestCancelled();
  }

  Future<void> verify(CancellationToken active) async {
    require(active);
    await source.verify(active);
    require(active);
  }

  return (
    access: (
      title: source.title,
      isPrivate: source.isPrivate,
      location: source.location,
      allowed: allowed,
      rules: source.rules,
      revisions: source.revisions,
      verify: verify,
    ),
    readClip: (sentence, active) async {
      await verify(active);
      return cache.readCached(
        book: book,
        displayVersion: version,
        sentence: sentence,
        check: () {
          require(active);
          if (!books.policy.textAllowed(sentence)) throw const ContentBlocked();
        },
      );
    },
  );
};
