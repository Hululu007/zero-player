import 'dart:convert';

import '../../../core/persistence/metadata_domain.dart';
import '../domain/book.dart';
import '../domain/book_adopted_translation.dart';
import '../domain/book_adopted_translation_history.dart';
import 'book_resource_limits.dart';
import 'book_store.dart';

final class BookAdoptedTranslationStore {
  const BookAdoptedTranslationStore(this.store);
  final BookStore store;

  static String keyPrefix(Book book) =>
      'books_variants:${book.id}:translations:';

  String _key(Book book, BookChapter chapter, String source) =>
      '${keyPrefix(book)}${chapter.id}:$source';

  Future<Set<String>> sources(Book book, BookChapter chapter) =>
      store.bookValueSuffixes(book, _key(book, chapter, ''));

  Future<List<AdoptedChapterTranslation>> load(
    Book book,
    BookChapter chapter,
    String source,
    void Function() check,
  ) async => [
    for (final history in await histories(book, chapter, source, check))
      history.current.value,
  ];

  Future<List<AdoptedTranslationHistory>> histories(
    Book book,
    BookChapter chapter,
    String source,
    void Function() check,
  ) async {
    check();
    final raw = await store.readBookValue(book, _key(book, chapter, source));
    check();
    return decodeHistories(raw, source);
  }

  static List<AdoptedTranslationHistory> decodeHistories(
    Object? raw,
    String source,
  ) {
    final histories = switch (raw) {
      null => const <AdoptedTranslationHistory>[],
      final List values => [
        for (final value in values)
          AdoptedTranslationHistory.initial(
            AdoptedChapterTranslation.decode(value),
          ),
      ],
      {'version': 1, 'histories': final List values} =>
        values.map(AdoptedTranslationHistory.decode).toList(),
      _ => throw const FormatException('已采用的译文记录无效'),
    };
    final languages = <String>{};
    if (histories.any(
      (item) => item.source != source || !languages.add(item.language),
    )) {
      throw const FormatException('已采用的译文版本无效');
    }
    return histories;
  }

  static Object encodeHistories(List<AdoptedTranslationHistory> histories) =>
      histories.any((item) => item.hasRevisions)
      ? {
          'version': 1,
          'histories': [for (final item in histories) item.toJson()],
        }
      : [for (final item in histories) item.initial.toJson()];

  Future<void> restore(
    Book book,
    BookChapter chapter,
    String source,
    List<AdoptedTranslationHistory> histories,
  ) => store.writeBookValue(
    book,
    _key(book, chapter, source),
    encodeHistories(histories),
  );

  Future<void> save(
    Book book,
    BookChapter chapter,
    AdoptedChapterTranslation translation,
    void Function() check, {
    bool keepProofreading = false,
  }) => store.db.atomic(
    () async {
      final previous = await histories(
        book,
        chapter,
        translation.source,
        check,
      );
      final existing = previous
          .where((item) => item.language == translation.language)
          .firstOrNull;
      final next =
          existing?.adopt(translation, keepProofreading: keepProofreading) ??
          AdoptedTranslationHistory.initial(translation);
      if (identical(next, previous.firstOrNull) ||
          keepProofreading && identical(next, existing)) {
        return;
      }
      await _save(book, chapter, next, previous, check);
    },
    tables: {'app_meta'},
    metadataDomains: {MetadataDomain.books},
  );

  Future<AdoptedTranslationRevision> correct(
    Book book,
    BookChapter chapter,
    AdoptedTranslationRevision expected,
    Map<int, String> edits,
    void Function() check,
    void Function(AdoptedChapterTranslation) requireText,
  ) => store.db.atomic(
    () async {
      final value = expected.value;
      final previous = await histories(book, chapter, value.source, check);
      final existing = previous
          .where((item) => item.language == value.language)
          .firstOrNull;
      final current = existing?.current;
      if (current == null ||
          current.number != expected.number ||
          !current.value.sameRevision(value)) {
        throw const FormatException('当前译文已变化，请重新打开后校对');
      }
      final corrected = existing!.correct(edits);
      final revised = corrected.current;
      void guard() {
        check();
        requireText(revised.value);
      }

      guard();
      if (!identical(corrected, existing)) {
        await _save(book, chapter, corrected, previous, guard);
      }
      return revised;
    },
    tables: {'app_meta'},
    metadataDomains: {MetadataDomain.books},
  );

  Future<void> _save(
    Book book,
    BookChapter chapter,
    AdoptedTranslationHistory next,
    List<AdoptedTranslationHistory> previous,
    void Function() check,
  ) async {
    final data = encodeHistories([
      next,
      for (final item in previous)
        if (item.language != next.language) item,
    ]);
    if (utf8.encode(jsonEncode(data)).length >
        BookResourceLimits.readingBytes) {
      throw const FormatException('此章节的已采用译文超过存储上限');
    }
    check();
    store.db.beforeCommit(check);
    await store.writeBookValue(book, _key(book, chapter, next.source), data);
  }
}
