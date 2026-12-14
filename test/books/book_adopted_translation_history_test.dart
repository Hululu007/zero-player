import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/application/book_adopted_translations.dart';
import 'package:zero_player/features/books/application/book_reading_assistant.dart';
import 'package:zero_player/features/books/application/book_reading_snapshot.dart';
import 'package:zero_player/features/books/data/book_adopted_translation_store.dart';
import 'package:zero_player/features/books/data/book_vault.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_adopted_translation.dart';
import 'package:zero_player/features/books/domain/book_adopted_translation_history.dart';
import 'package:zero_player/features/books/domain/book_text_version.dart';

import '../../test_support/book_fixture_source.dart';
import '../../test_support/mobile_app_fixture.dart';

const _body = '甲看见船队🙂。\n\n乙看见船队🙂。';
const _language = '英语';
const _corrected = 'B sees the fleet 🙂.';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'legacy adoption, sparse proofreading and re-adoption keep distinct revisions',
    _keepsHistory,
  );
  test(
    'an interrupted correction does not replace the visible version',
    _correctionRollsBack,
  );
  test(
    'vault moves and locks the whole correction history with the translation',
    _keepsHistoryPrivate,
  );
  test(
    'adoption records settings, preserves proofreading, and accepts unchanged text from a new recipe',
    _tracksSettings,
  );
  test(
    'an old adoption resolves its own downloaded body rather than the current pointer',
    _keepsOriginBody,
  );
}

final _settings = chapterTranslationSettings(
  'test-provider',
  versionTextDigest('fixture glossary'),
  versionTextDigest('fixture template'),
);

Future<void> _tracksSettings() async {
  final fixture = await _TranslationFixture.create();
  final legacy = (await fixture.current()).value;
  expect(legacy.origin, isNull);
  await fixture.adopt(settings: _settings);
  final first = await fixture.current();
  expect(first.number, 2);
  expect(first.value.digest, legacy.digest);
  expect(first.value.origin, (
    proof: fixture.snapshot.proofFingerprint,
    settings: _settings,
  ));
  final reviewed = await fixture.correct(first, {1: _corrected});
  expect(reviewed.value.origin, first.value.origin);
  await fixture.adopt(settings: _settings);
  expect((await fixture.current()).number, reviewed.number);

  final newer = chapterTranslationSettings(
    'different-model',
    _settings.glossary,
    _settings.prompt,
  );
  await fixture.adopt(settings: newer);
  final refreshed = await fixture.current();
  expect(refreshed.number, reviewed.number + 1);
  expect(refreshed.value.digest, first.value.digest);
  expect(refreshed.value.origin?.settings, newer);
  expect(
    (await fixture.read(reviewed.number)).value.blocks.last.text,
    _corrected,
  );
  expect(
    (await fixture.read(reviewed.number)).value.origin,
    first.value.origin,
  );
  expect(
    () => AdoptedChapterTranslation.decode([
      ...legacy.toJson(),
      ['malformed'],
    ]),
    throwsFormatException,
  );
}

Future<void> _keepsOriginBody() async {
  final fixture = await _TranslationFixture.create();
  final books = fixture.app.services.books;
  final translations = fixture.translations;
  final book = fixture.book;
  final chapter = fixture.chapter;
  final token = CancellationToken();
  final proof = (await books.store.provenText(book, chapter))!.evidence;
  final lease = books.downloadGuard.lease();
  const updated = '甲现在看见新码头🙂。';
  await books.store.saveProvenText(
    book,
    chapter,
    updated,
    proof,
    () => books.downloadGuard.validate(proof, expected: lease),
  );
  expect(
    await translations.currentVersions(book, chapter, updated, token.check),
    isEmpty,
  );
  final source = (await translations.olderSources(
    book,
    chapter,
    updated,
    token.check,
  )).single;
  expect(
    (await translations.olderSnapshot(
      book,
      chapter,
      source,
      token,
      token.check,
    ))?.body,
    _body,
  );
  await fixture.adopt(settings: _settings);
  final older = await translations.olderSnapshot(
    book,
    chapter,
    source,
    token,
    token.check,
  );
  expect(older?.body, _body);
  expect(older?.proofFingerprint, fixture.snapshot.proofFingerprint);
  await books.store.vault.create('old-translation-vault-test');
  await books.store.moveToVault(book);
  expect(await translations.olderSources(book, chapter, updated, token.check), [
    source,
  ]);
  books.store.vault.lock();
  expect(
    await translations.olderSources(book, chapter, updated, token.check),
    isEmpty,
  );
  expect(
    await translations.olderSnapshot(book, chapter, source, token, token.check),
    isNull,
  );
}

Future<void> _keepsHistory() async {
  final fixture = await _TranslationFixture.create();
  final first = await fixture.current();
  final store = fixture.app.services.books.store;
  expect(await store.read(fixture.key), [first.value.toJson()]);
  expect(first.number, 1);

  final revised = await fixture.correct(first, {1: _corrected});
  expect(revised.number, 2);
  expect(revised.proofread, isTrue);
  expect(revised.value.blocks.first, first.value.blocks.first);
  final last = revised.value.blocks.last;
  expect(last.text, _corrected);
  expect(_body.substring(last.start, last.end), '乙看见船队🙂。');
  final raw = await store.read(fixture.key) as Map;
  final history = (raw['histories'] as List).single as List;
  expect(history.last, [
    'proofread',
    [
      [1, _corrected],
    ],
  ]);
  expect((await fixture.correct(revised, {1: _corrected})).number, 2);
  await expectLater(
    fixture.correct(first, {0: 'Stale.'}),
    throwsFormatException,
  );

  final again = await fixture.correct(revised, {0: 'A sees them.'});
  expect(again.number, 3);
  expect(again.value.blocks.last.text, _corrected);
  await fixture.adopt();
  final adopted = await fixture.current();
  expect(adopted.number, 4);
  expect(adopted.value.digest, first.value.digest);
  expect(adopted.proofread, isFalse);
  await expectLater(
    fixture.correct(first, {0: 'Old editor.'}),
    throwsFormatException,
  );

  final summary = await fixture.translations.history(
    fixture.book,
    fixture.chapter,
    _body,
    _language,
    () {},
  );
  expect(summary, [
    (number: 4, proofread: false),
    (number: 3, proofread: true),
    (number: 2, proofread: true),
    (number: 1, proofread: false),
  ]);
  final previous = await fixture.read(2);
  expect(previous.value.digest, revised.value.digest);
  expect((await fixture.read(3)).value.digest, again.value.digest);
  expect((await fixture.read(1)).value.digest, first.value.digest);
}

Future<void> _correctionRollsBack() async {
  final fixture = await _TranslationFixture.create();
  final expected = await fixture.current();
  final store = fixture.app.services.books.store;
  final token = CancellationToken();
  final original = await store.read(fixture.key);
  await expectLater(
    store.db.atomic(() async {
      await fixture.correct(expected, {1: _corrected}, check: token.check);
      token.cancel();
    }),
    throwsA(isA<RequestCancelled>()),
  );
  expect(await store.read(fixture.key), original);
  expect((await fixture.current()).number, 1);
  await expectLater(
    fixture.correct(expected, {2: 'Out of range.'}),
    throwsFormatException,
  );
  await expectLater(
    fixture.correct(expected, {0: ' \n '}),
    throwsFormatException,
  );
  expect(await store.read(fixture.key), original);
}

Future<void> _keepsHistoryPrivate() async {
  final fixture = await _TranslationFixture.create();
  final first = await fixture.current();
  final revised = await fixture.correct(first, {1: _corrected});
  final store = fixture.app.services.books.store;
  const password = 'corrections-fixture-vault';
  await store.vault.create(password);
  await store.moveToVault(fixture.book);
  expect(await store.read(fixture.key), isNull);
  final rows = await store.db.rows('SELECT value FROM app_meta WHERE key = ?', [
    '${BookVault.dataPrefix}${fixture.key}',
  ]);
  expect(rows, hasLength(1));
  expect(rows.single['value'], isNot(contains(_corrected)));
  expect((await fixture.current()).value.digest, revised.value.digest);
  final session = store.vault.captureSession();
  store.vault.lock();
  await expectLater(fixture.read(2), throwsFormatException);
  await expectLater(
    fixture.correct(revised, {
      1: 'Must stay locked.',
    }, check: () => store.vault.checkSession(session)),
    throwsA(isA<VaultLockedException>()),
  );
  expect(await store.vault.unlock(password), isTrue);
  expect((await fixture.read(2)).value.blocks.last.text, _corrected);
  expect((await fixture.read(1)).value.digest, first.value.digest);
}

final class _TranslationFixture {
  const _TranslationFixture(this.app, this.book, this.chapter, this.snapshot);

  final MobileAppFixture app;
  final Book book;
  final BookChapter chapter;
  final BookReadingSnapshot snapshot;
  BookAdoptedTranslations get translations =>
      BookAdoptedTranslations(app.services.books);
  String get key =>
      '${BookAdoptedTranslationStore.keyPrefix(book)}${chapter.id}:'
      '${versionTextDigest(_body)}';

  static Future<_TranslationFixture> create() async {
    final app = MobileAppFixture();
    await app.initialize();
    addTearDown(app.dispose);
    final books = app.services.books;
    final source = bookFixtureSource('proofread-sample.example');
    final book = Book(
      source.id,
      BookKind.text,
      '译文校对样书',
      '',
      source.endpoint.resolve('/book'),
    );
    final chapter = BookChapter('序章', book.uri.resolve('/chapter'));
    await books.importSources([source]);
    await books.saveSource(source, {'enabled': true});
    await books.store.saveBook(book, chapters: [chapter], favorite: true);
    final proof = await books.downloadGuard.capture(
      book,
      chapter,
      book,
      chapter,
    );
    final lease = books.downloadGuard.lease();
    await books.store.saveProvenText(
      book,
      chapter,
      _body,
      proof,
      () => books.downloadGuard.validate(proof, expected: lease),
    );
    final snapshot = await BookReadingSnapshotReader(
      books,
    ).readLocal(book, chapter, CancellationToken());
    final fixture = _TranslationFixture(app, book, chapter, snapshot);
    await fixture.adopt();
    return fixture;
  }

  Future<void> adopt({ChapterTranslationSettings? settings}) {
    final anchors = snapshot.chapter
        .blocks(BookReadingAssistant.chapterBlockLength)
        .toList();
    return translations.adopt(
      book: book,
      chapter: chapter,
      snapshot: snapshot,
      language: _language,
      translated: [
        for (final (index, anchor) in anchors.indexed)
          (
            original: anchor,
            translated: 'Model segment ${index + 1}.',
            index: index,
            total: anchors.length,
          ),
      ],
      check: () {},
      settings: settings,
      keepProofreading: settings != null,
    );
  }

  Future<AdoptedTranslationRevision> current() async =>
      (await translations.currentVersions(book, chapter, _body, () {})).single;

  Future<AdoptedTranslationRevision> read(int number) =>
      translations.readRevision(book, chapter, _body, _language, number, () {});

  Future<AdoptedTranslationRevision> correct(
    AdoptedTranslationRevision expected,
    Map<int, String> changes, {
    void Function()? check,
  }) async => translations.correct(
    book: book,
    chapter: chapter,
    body: _body,
    expected: expected,
    changes: changes,
    check: check ?? () {},
  );
}
