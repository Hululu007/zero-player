import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/application/book_translation_glossary.dart';
import 'package:zero_player/features/books/data/book_store.dart';
import 'package:zero_player/features/books/data/book_vault.dart';
import 'package:zero_player/features/books/domain/book.dart';

final _book = Book(
  'terms',
  BookKind.text,
  '术语夹具',
  '',
  Uri.https('reader.fixture', '/book'),
);
const _term = BookGlossaryTerm(
  source: '星桥',
  language: 'English',
  translation: 'Star Bridge',
  locked: true,
);

void main() {
  test(
    'a locked term is only changed after unlocking and old tasks can reload its version',
    () async {
      final glossary = _library();
      final empty = await glossary.load(_book, () {});
      expect(empty.terms, isEmpty);
      final locked = await _save(glossary, empty, [_term]);
      expect(locked.forText(' english ', '站在星桥上'), [
        (source: '星桥', translation: 'Star Bridge'),
      ]);
      expect(locked.forText('日本語', '站在星桥上'), isEmpty);
      expect(locked.forText('English', '桥边'), isEmpty);
      await expectLater(_save(glossary, empty, [_term]), throwsFormatException);
      await expectLater(_save(glossary, locked, []), throwsFormatException);
      final unlocked = await _save(glossary, locked, [
        const BookGlossaryTerm(
          source: '星桥',
          language: 'English',
          translation: 'Star Bridge',
        ),
      ]);
      final edited = await _save(glossary, unlocked, [
        const BookGlossaryTerm(
          source: '星桥',
          language: 'English',
          translation: 'Bridge of Stars',
        ),
      ]);
      expect((await glossary.load(_book, () {})).revision, edited.revision);
      final pinned = await glossary.load(
        _book,
        () {},
        revision: locked.revision,
      );
      expect(pinned.entries, locked.entries);
      expect(pinned.terms.single.locked, isTrue);
    },
  );

  test(
    'invalid entries and policy withdrawal leave the prior revision in place',
    () async {
      final glossary = _library();
      final empty = await glossary.load(_book, () {});
      await expectLater(
        _save(glossary, empty, [_term, _term]),
        throwsFormatException,
      );
      var checks = 0;
      await expectLater(
        glossary.save(
          book: _book,
          previous: empty,
          terms: [_term],
          check: () {
            if (++checks > 3) throw StateError('Policy withdrawn');
          },
        ),
        throwsStateError,
      );
      expect((await glossary.load(_book, () {})).terms, isEmpty);
      expect(
        await glossary.store.db.rows(
          "SELECT 1 FROM app_meta WHERE key GLOB 'books_translation_glossary:*'",
        ),
        isEmpty,
      );
    },
  );
  test(
    'glossary pointers and history migrate together into the vault',
    _vaultMigration,
  );
}

Future<void> _vaultMigration() async {
  final glossary = _library();
  final store = glossary.store;
  await store.saveBook(_book, favorite: true);
  final pinned = await _save(glossary, BookGlossarySnapshot.empty, [_term]);
  await store.vault.create('glossary-test-password');
  await store.moveToVault(_book);
  store.vault.lock();
  expect(
    await store.db.rows(
      "SELECT key FROM app_meta WHERE key GLOB 'books_translation_glossary:*'",
    ),
    isEmpty,
  );
  final secure = await store.db.rows(
    'SELECT value FROM app_meta WHERE key GLOB ?',
    ['${BookVault.dataPrefix}books_translation_glossary:*'],
  );
  expect(secure, hasLength(2));
  expect(secure.toString(), isNot(contains(_term.translation)));
  void check() {
    if (!store.vault.unlocked) throw const RequestCancelled();
  }

  await expectLater(
    glossary.load(_book, check, revision: pinned.revision),
    throwsA(isA<RequestCancelled>()),
  );
  expect(await store.vault.unlock('glossary-test-password'), isTrue);
  expect((await glossary.load(_book, check)).entries, pinned.entries);
  expect(
    (await glossary.load(_book, check, revision: pinned.revision)).entries,
    pinned.entries,
  );
}

Future<BookGlossarySnapshot> _save(
  BookTranslationGlossary glossary,
  BookGlossarySnapshot previous,
  List<BookGlossaryTerm> terms,
) => glossary.save(book: _book, previous: previous, terms: terms, check: () {});

BookTranslationGlossary _library() {
  final store = BookStore(AppDatabase.memory());
  addTearDown(() async {
    store.vault.dispose();
    await store.db.close();
  });
  return BookTranslationGlossary(store);
}
