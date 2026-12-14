import 'dart:convert';

import '../../../core/persistence/metadata_domain.dart';
import '../data/book_store.dart';
import '../domain/book.dart';
import '../domain/book_assistant.dart';
import '../domain/book_text_version.dart';

final class BookGlossaryTerm {
  const BookGlossaryTerm({
    required this.source,
    required this.language,
    required this.translation,
    this.locked = false,
  });

  final String source;
  final String language;
  final String translation;
  final bool locked;

  (String, String) get identity => (language.toLowerCase(), source);
  List<Object> get fields => [source, language, translation, locked];

  BookGlossaryTerm normalized() {
    final next = BookGlossaryTerm(
      source: source.trim(),
      language: language.trim(),
      translation: translation.trim(),
      locked: locked,
    );
    final fields = [next.source, next.language, next.translation];
    if (fields.any(
      (value) =>
          value.isEmpty ||
          value.length > 120 ||
          value.contains(RegExp(r'[\u0000-\u001f]')),
    )) {
      throw const FormatException('请输入完整的术语、目标语言和译名，每项最多 120 字符');
    }
    return next;
  }
}

final class BookGlossarySnapshot {
  BookGlossarySnapshot._(List<BookGlossaryTerm> terms)
    : terms = List.unmodifiable(terms);

  final List<BookGlossaryTerm> terms;
  static final empty = BookGlossarySnapshot._([]);
  late final String revision = versionTextDigest(jsonEncode(entries));
  List<List<Object>> get entries => [for (final term in terms) term.fields];

  Iterable<BookGlossaryTerm> forLanguage(String language) {
    final target = language.trim().toLowerCase();
    return terms.where((term) => term.language.toLowerCase() == target);
  }

  List<BookAssistantTerm> forText(String language, String text) => [
    for (final term in forLanguage(language))
      if (text.contains(term.source))
        (source: term.source, translation: term.translation),
  ];
}

/// Each task can reopen the exact term list that it used when it was created.
final class BookTranslationGlossary {
  const BookTranslationGlossary(this.store);
  final BookStore store;
  static const maxTerms = 64;

  String _prefix(Book book) => 'books_translation_glossary:${book.id}:';

  Future<BookGlossarySnapshot> load(
    Book book,
    void Function() check, {
    String? revision,
  }) async {
    check();
    final prefix = _prefix(book);
    final id = revision ?? await store.readBookValue(book, '${prefix}current');
    check();
    if (id == null || id == BookGlossarySnapshot.empty.revision) {
      return BookGlossarySnapshot.empty;
    }
    if (id is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(id)) {
      throw const FormatException('术语表版本无效');
    }
    final data = await store.readBookValue(book, '$prefix$id');
    check();
    final snapshot = _decode(data);
    if (snapshot.revision != id) throw const FormatException('术语表校验失败');
    return snapshot;
  }

  Future<BookGlossarySnapshot> save({
    required Book book,
    required BookGlossarySnapshot previous,
    required Iterable<BookGlossaryTerm> terms,
    required void Function() check,
  }) => store.db.atomic(
    () async {
      final current = await load(book, check);
      if (current.revision != previous.revision) {
        throw const FormatException('术语表已变化，请重新打开后保存');
      }
      final next = _build(terms);
      _checkLocks(current, next);
      final prefix = _prefix(book);
      check();
      if (next.revision == current.revision) return current;
      if (next.terms.isNotEmpty) {
        await store.writeBookValue(
          book,
          '$prefix${next.revision}',
          next.entries,
        );
      }
      await store.writeBookValue(book, '${prefix}current', next.revision);
      store.db.beforeCommit(check);
      return next;
    },
    tables: {'app_meta'},
    metadataDomains: {MetadataDomain.books},
  );

  static void _checkLocks(
    BookGlossarySnapshot before,
    BookGlossarySnapshot after,
  ) {
    final changed = {for (final term in after.terms) term.identity: term};
    for (final term in before.terms.where((term) => term.locked)) {
      final next = changed[term.identity];
      if (next == null ||
          next.translation != term.translation ||
          next.language != term.language) {
        throw const FormatException('请先解除术语锁定，再修改译名或移除条目');
      }
    }
  }

  static BookGlossarySnapshot _decode(Object? data) {
    if (data is! List || data.length > maxTerms) {
      throw const FormatException('术语表记录无效');
    }
    return _build(
      data.map(
        (row) => switch (row) {
          [
            final String source,
            final String language,
            final String translation,
            final bool locked,
          ] =>
            BookGlossaryTerm(
              source: source,
              language: language,
              translation: translation,
              locked: locked,
            ),
          _ => throw const FormatException('术语表记录无效'),
        },
      ),
    );
  }

  static BookGlossarySnapshot _build(Iterable<BookGlossaryTerm> terms) {
    final stable = terms.map((term) => term.normalized()).toList();
    if (stable.length > maxTerms) throw const FormatException('术语表最多保存 64 项');
    if (stable.map((term) => term.identity).toSet().length != stable.length) {
      throw const FormatException('同一原词在每种目标语言中只能保留一条译名');
    }
    stable.sort((left, right) {
      final language = left.identity.$1.compareTo(right.identity.$1);
      return language == 0 ? left.source.compareTo(right.source) : language;
    });
    return BookGlossarySnapshot._(stable);
  }
}
