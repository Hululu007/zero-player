import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../application/book_adopted_translations.dart';
import '../application/book_reading_snapshot.dart';
import '../application/book_translation_settings.dart';
import '../data/books_repository.dart';
import '../domain/book.dart';
import '../domain/book_adopted_translation.dart';
import '../domain/book_adopted_translation_history.dart';
import 'book_adopted_translations_dialog.dart';
import 'book_translation_navigation.dart';

Future<AdoptedTranslationExit?> openAdoptedChapterTranslations(
  BuildContext context, {
  required BooksRepository books,
  required Book book,
  required BookChapter chapter,
  required String body,
  required CancellationToken lifetime,
  required bool Function() allowed,
  required Listenable accessChanges,
  required Future<String> Function(CancellationToken, void Function()) readBody,
  String? initialLanguage,
  bool offerUpdate = false,
  bool offerOlder = false,
  bool olderSource = false,
  TranslationReaderNavigation? navigation,
  ReadAdoptedTranslationAloud? readAloud,
}) =>
    _VerifiedTranslationChapter(
      books,
      book,
      chapter,
      body,
      lifetime,
      allowed,
      readBody,
    ).open(
      context,
      initialLanguage: initialLanguage,
      accessChanges: accessChanges,
      offerUpdate: offerUpdate,
      offerOlder: offerOlder,
      olderSource: olderSource,
      navigation: navigation,
      readAloud: readAloud,
    );

final class _VerifiedTranslationChapter {
  _VerifiedTranslationChapter(
    this.books,
    this.book,
    this.chapter,
    this.body,
    this.lifetime,
    this.allowed,
    this.readBody,
  );

  final BooksRepository books;
  final Book book;
  final BookChapter chapter;
  final String body;
  final CancellationToken lifetime;
  final bool Function() allowed;
  final Future<String> Function(CancellationToken, void Function()) readBody;
  late final translations = BookAdoptedTranslations(books);

  Future<T> _withCurrent<T>(
    CancellationToken caller,
    Future<T> Function(CancellationToken, void Function()) action,
  ) => withLinkedCancellation(
    lifetime,
    caller,
    (linked) => books.runChapterModelWork(
      linked,
      (active) => books.store.db.transaction(() async {
        void require() {
          active.check();
          if (!allowed()) throw const RequestCancelled();
          books.requireBook(book, chapter);
        }

        require();
        if (await readBody(active, require) != body) {
          throw const FormatException('正文显示版本已变化，请重新打开本章');
        }
        require();
        final result = await action(active, require);
        require();
        return result;
      }),
    ),
  );

  Future<
    (
      List<AdoptedTranslationRevision>,
      List<String>,
      List<ChapterTranslationSettings>,
    )
  >
  _openRecords(bool offerOlder) => _withCurrent(lifetime, (_, require) async {
    final records = await translations.currentVersions(
      book,
      chapter,
      body,
      require,
    );
    final sources = offerOlder
        ? await translations.olderSources(book, chapter, body, require)
        : const <String>[];
    final settings = records.any((item) => item.value.origin != null)
        ? await _readTranslationSettings(books, book, require)
        : const <ChapterTranslationSettings>[];
    return (records, sources, settings);
  });

  Future<AdoptedTranslationExit?> open(
    BuildContext context, {
    required String? initialLanguage,
    required Listenable accessChanges,
    required bool offerUpdate,
    required bool offerOlder,
    required bool olderSource,
    required TranslationReaderNavigation? navigation,
    required ReadAdoptedTranslationAloud? readAloud,
  }) async {
    final (records, sources, settings) = await _openRecords(offerOlder);
    if (!context.mounted || !allowed()) return null;
    Future<AdoptedTranslationExit?> openOlder(BuildContext dialog) =>
        _openOlderChapterTranslations(
          dialog,
          books: books,
          book: book,
          chapter: chapter,
          sources: sources,
          lifetime: lifetime,
          accessChanges: accessChanges,
          allowed: allowed,
          offerUpdate: offerUpdate,
          read: (source) => _withCurrent(
            lifetime,
            (active, require) => translations.olderSnapshot(
              book,
              chapter,
              source,
              active,
              require,
            ),
          ),
        );

    if (records.isEmpty ||
        initialLanguage != null &&
            !records.any(
              (record) => record.value.language == initialLanguage,
            )) {
      if (initialLanguage == null && sources.isNotEmpty) {
        return openOlder(context);
      }
      throw const FormatException('当前正文版本还没有已采用的译文');
    }
    return showAdoptedChapterTranslations(
      context,
      translations: records,
      body: body,
      initialLanguage: initialLanguage,
      accessChanges: accessChanges,
      allowed: allowed,
      readAloud: readAloud,
      settings: settings,
      olderSource: olderSource,
      offerUpdate: offerUpdate,
      navigation: navigation,
      openOlder: sources.isEmpty ? null : openOlder,
      correct: (previous, edits, caller) => _withCurrent(
        caller,
        (_, require) => translations.correct(
          book: book,
          chapter: chapter,
          body: body,
          expected: previous,
          changes: edits,
          check: require,
        ),
      ),
      history: (language, caller) => _withCurrent(
        caller,
        (_, require) =>
            translations.history(book, chapter, body, language, require),
      ),
      readRevision: (language, number, caller) => _withCurrent(
        caller,
        (_, require) => translations.readRevision(
          book,
          chapter,
          body,
          language,
          number,
          require,
        ),
      ),
    );
  }
}

Future<List<ChapterTranslationSettings>> _readTranslationSettings(
  BooksRepository books,
  Book book,
  void Function() require,
) async {
  final current = <ChapterTranslationSettings>[];
  for (final scene in configuredTranslationScenes) {
    try {
      final settings = await currentChapterTranslationSettings(
        books,
        book,
        require,
        scene: scene,
      );
      if (settings != null) current.add(settings);
    } on FormatException {
      // A saved translation remains readable if its configuration is damaged.
      require();
    }
  }
  return current;
}

Future<AdoptedTranslationExit?> _openOlderChapterTranslations(
  BuildContext context, {
  required BooksRepository books,
  required Book book,
  required BookChapter chapter,
  required List<String> sources,
  required CancellationToken lifetime,
  required Listenable accessChanges,
  required bool Function() allowed,
  required bool offerUpdate,
  required Future<BookReadingSnapshot?> Function(String) read,
}) async {
  final choices = <({String source, String excerpt})>[];
  for (final source in sources) {
    final snapshot = await read(source);
    if (!context.mounted || !allowed()) return null;
    if (snapshot != null) {
      choices.add((
        source: source,
        excerpt: String.fromCharCodes(snapshot.body.runes.take(80)),
      ));
    }
  }
  if (choices.isEmpty) {
    throw const FormatException('有旧正文译文，但原文在当前阅读规则下暂不可对照');
  }
  final source = choices.length == 1
      ? choices.single.source
      : await _chooseOlderSource(context, choices, allowed, accessChanges);
  if (source == null || !context.mounted || !allowed()) return null;
  final snapshot = await read(source);
  if (!context.mounted || !allowed()) return null;
  if (snapshot == null) throw const FormatException('旧正文版本已不可读取');
  return openAdoptedChapterTranslations(
    context,
    books: books,
    book: book,
    chapter: chapter,
    body: snapshot.body,
    lifetime: lifetime,
    accessChanges: accessChanges,
    allowed: () => allowed() && books.policy.textAllowed(snapshot.body),
    readBody: (active, require) async {
      final verified = await BookReadingSnapshotReader(
        books,
      ).readLocalVersion(book, chapter, snapshot.proofFingerprint, active);
      require();
      return verified.body;
    },
    offerUpdate: offerUpdate,
    olderSource: true,
  );
}

Future<String?> _chooseOlderSource(
  BuildContext context,
  List<({String source, String excerpt})> choices,
  bool Function() allowed,
  Listenable changes,
) => showDialog<String>(
  context: context,
  builder: (context) => ListenableBuilder(
    listenable: changes,
    builder: (context, _) => SimpleDialog(
      title: const Text('选择旧正文译文'),
      children: [
        if (!allowed())
          const Padding(padding: EdgeInsets.all(16), child: Text('当前规则限制访问')),
        if (allowed())
          for (final item in choices)
            SimpleDialogOption(
              onPressed: () {
                if (allowed()) Navigator.pop(context, item.source);
              },
              child: Text(
                item.excerpt,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            ),
      ],
    ),
  ),
);
