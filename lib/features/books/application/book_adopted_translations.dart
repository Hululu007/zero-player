import '../../../core/network/cancellation_token.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../data/book_adopted_translation_store.dart';
import '../data/book_store.dart' show BookStoreOffline;
import '../data/books_repository.dart';
import '../domain/book.dart';
import '../domain/book_adopted_translation.dart';
import '../domain/book_adopted_translation_history.dart';
import '../domain/book_text_version.dart';
import 'book_chapter_translation.dart';
import 'book_reading_assistant.dart';
import 'book_reading_snapshot.dart';

final class BookAdoptedTranslations {
  const BookAdoptedTranslations(this.books);
  final BooksRepository books;

  Future<void> adopt({
    required Book book,
    required BookChapter chapter,
    required BookReadingSnapshot snapshot,
    required String language,
    required List<BookTranslationBlock> translated,
    required void Function() check,
    bool keepProofreading = false,
    ChapterTranslationSettings? settings,
  }) async {
    check();
    final target = language.trim();
    final expected = snapshot.chapter
        .blocks(BookReadingAssistant.chapterBlockLength)
        .iterator;
    final aligned = <AdoptedTranslationBlock>[];
    for (final (index, block) in translated.indexed) {
      if (!expected.moveNext() ||
          index != block.index ||
          translated.length != block.total ||
          _anchorKey(expected.current) != _anchorKey(block.original)) {
        throw _outdated;
      }
      final range = snapshot.locate(block.original);
      aligned.add((start: range.start, end: range.end, text: block.translated));
    }
    if (aligned.isEmpty || expected.moveNext()) throw _outdated;
    final value = AdoptedChapterTranslation.decode(
      AdoptedChapterTranslation(
        target,
        versionTextDigest(snapshot.body),
        aligned,
        origin: settings == null
            ? null
            : (proof: snapshot.proofFingerprint, settings: settings),
      ).toJson(),
    );
    void require() {
      check();
      books.requireBook(book, chapter);
      if (!_allowed(value)) throw const ContentBlocked();
    }

    await BookAdoptedTranslationStore(
      books.store,
    ).save(book, chapter, value, require, keepProofreading: keepProofreading);
  }

  Future<List<AdoptedChapterTranslation>> load(
    Book book,
    BookChapter chapter,
    String body,
    void Function() check,
  ) async => [
    for (final item in await currentVersions(book, chapter, body, check))
      item.value,
  ];

  Future<List<AdoptedTranslationRevision>> currentVersions(
    Book book,
    BookChapter chapter,
    String body,
    void Function() check,
  ) async => [
    for (final history in await _histories(book, chapter, body, check))
      if (_readable(history.current.value, body)) history.current,
  ];

  Future<List<String>> olderSources(
    Book book,
    BookChapter chapter,
    String body,
    void Function() check,
  ) async {
    check();
    books.requireBook(book, chapter);
    final current = versionTextDigest(body);
    final saved = await BookAdoptedTranslationStore(
      books.store,
    ).sources(book, chapter);
    check();
    return saved
        .where((source) => source != current && _digest.hasMatch(source))
        .toList();
  }

  Future<BookReadingSnapshot?> olderSnapshot(
    Book book,
    BookChapter chapter,
    String source,
    CancellationToken token,
    void Function() check,
  ) async {
    token.check();
    check();
    books.requireBook(book, chapter);
    if (!_digest.hasMatch(source)) throw const FormatException('旧正文摘要无效');
    final histories = await BookAdoptedTranslationStore(
      books.store,
    ).histories(book, chapter, source, check);
    final readable = histories
        .where((item) => _allowed(item.current.value))
        .toList();
    if (readable.isEmpty) return null;
    final proofs = {
      for (final item in readable) ?item.current.value.origin?.proof,
      if (readable.any((item) => item.current.value.origin == null))
        ...await books.store.provenTextVersions(book, chapter),
    };
    final reader = BookReadingSnapshotReader(books);
    for (final proof in proofs) {
      check();
      try {
        final snapshot = await reader.readLocalVersion(
          book,
          chapter,
          proof,
          token,
        );
        check();
        if (versionTextDigest(snapshot.body) == source &&
            books.policy.textAllowed(snapshot.body) &&
            readable.any(
              (item) => _readable(item.current.value, snapshot.body),
            )) {
          return snapshot;
        }
      } on FormatException {
        // Missing bodies and current reading rules can make an old proof unusable.
      }
    }
    check();
    return null;
  }

  Future<List<AdoptedTranslationRevisionLabel>> history(
    Book book,
    BookChapter chapter,
    String body,
    String language,
    void Function() check,
  ) async {
    final series = await _find(book, chapter, body, language, check);
    check();
    if (!_readable(series.current.value, body)) throw const ContentBlocked();
    return series.labels;
  }

  Future<AdoptedTranslationRevision> readRevision(
    Book book,
    BookChapter chapter,
    String body,
    String language,
    int number,
    void Function() check,
  ) async {
    final series = await _find(book, chapter, body, language, check);
    final revision = series.revision(number);
    check();
    if (revision == null) throw const FormatException('找不到该译文修订');
    if (!_readable(revision.value, body)) {
      throw const ContentBlocked('当前规则限制读取此译文修订');
    }
    return revision;
  }

  Future<AdoptedTranslationRevision> correct({
    required Book book,
    required BookChapter chapter,
    required String body,
    required AdoptedTranslationRevision expected,
    required Map<int, String> changes,
    required void Function() check,
  }) {
    void require() {
      check();
      books.requireBook(book, chapter);
      if (!_readable(expected.value, body)) throw const ContentBlocked();
    }

    require();
    if (expected.value.source != versionTextDigest(body)) throw _outdated;
    return BookAdoptedTranslationStore(books.store).correct(
      book,
      chapter,
      expected,
      Map.unmodifiable(changes),
      require,
      (value) {
        if (!_readable(value, body)) throw const ContentBlocked();
      },
    );
  }

  Future<AdoptedTranslationHistory> _find(
    Book book,
    BookChapter chapter,
    String body,
    String language,
    void Function() check,
  ) async {
    final records = await _histories(book, chapter, body, check);
    return records.where((item) => item.language == language).firstOrNull ??
        (throw const FormatException('当前正文版本没有此语言的译文'));
  }

  Future<List<AdoptedTranslationHistory>> _histories(
    Book book,
    BookChapter chapter,
    String body,
    void Function() check,
  ) => BookAdoptedTranslationStore(books.store).histories(
    book,
    chapter,
    versionTextDigest(body),
    () {
      check();
      books.requireBook(book, chapter);
    },
  );

  bool _readable(AdoptedChapterTranslation value, String body) =>
      value.rangesFit(body) && _allowed(value);

  bool _allowed(AdoptedChapterTranslation item) =>
      books.policy.textAllowed(item.language) &&
      item.blocks.every((block) => books.policy.textAllowed(block.text));

  static (String, String, int, int) _anchorKey(VersionAnchor anchor) =>
      (anchor.displayVersion, anchor.paragraphId, anchor.start, anchor.end);

  static const _outdated = FormatException('请先完成当前正文版本的全部翻译段落');
  static final _digest = RegExp(r'^[a-f0-9]{64}$');
}
