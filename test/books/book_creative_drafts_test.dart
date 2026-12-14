import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/data/book_creative_drafts.dart';
import 'package:zero_player/features/books/data/book_vault.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_text_version.dart';
import 'package:zero_player/features/books/presentation/book_creative_dialog.dart';

import '../../test_support/mobile_app_fixture.dart';

const _original = '原作选区：沿着能看见的路往前走。';
const _edited = '试写内容：在路口停下来听雨。';
const _later = '试写内容：雨停后继续上路。';
const _password = 'fixture-password';

void main() {
  test(
    'creative drafts follow the shelf vault and roll back a locked save',
    _vaultRoundTrip,
  );
  testWidgets(
    'declining an imported copy performs no work or write',
    _confirmCopy,
  );
  testWidgets(
    'a saved historical draft can be exported while the latest draft stays available',
    _exportHistory,
  );
}

Future<void> _vaultRoundTrip() async {
  final root = await Directory.systemTemp.createTemp('creative-vault-');
  final dbFile = File('${root.path}/fixture.sqlite');
  var services = AppServices.scoped(root, AppDatabase(dbFile));
  try {
    await services.settings.load();
    final book = _book();
    final key = 'books_creative:${book.id}';
    var drafts = _drafts(services, book);
    expect(await drafts.open(), isNull);
    expect(await drafts.open(createCopy: true), _original);
    await drafts.save(_edited, expected: _original);
    await expectLater(
      drafts.save('旧草稿', expected: _original),
      throwsFormatException,
    );
    final store = services.books.store;
    await store.vault.create(_password);
    await store.moveToVault(book);
    expect(await store.read(key), isNull);
    final ciphertext =
        (await services.db.rows('SELECT value FROM app_meta WHERE key=?', [
              '${BookVault.dataPrefix}$key',
            ])).single['value']
            as String;
    expect(ciphertext, isNot(contains(_original)));
    expect(ciphertext, isNot(contains(_edited)));

    await services.close();
    services = AppServices.scoped(root, AppDatabase(dbFile));
    await services.settings.load();
    drafts = _drafts(services, book);
    await expectLater(drafts.open(), throwsA(isA<VaultLockedException>()));
    final restored = services.books.store;
    expect(await restored.vault.unlock(_password), isTrue);
    expect(await drafts.open(), _edited);
    expect(await drafts.revisionHistory(), [_original]);
    final lockedDuringSave = _drafts(
      services,
      book,
      validate: () async => restored.vault.lock(),
    );
    await expectLater(
      lockedDuringSave.save('禁止保存', expected: _edited),
      throwsA(isA<VaultLockedException>()),
    );
    expect(await restored.vault.unlock(_password), isTrue);
    expect(await drafts.open(), _edited);
    expect(await drafts.revisionHistory(), [_original]);
    await restored.moveOutOfVault(book);
    expect(await drafts.open(), _edited);
    expect(
      await services.db.rows('SELECT value FROM app_meta WHERE key=?', [
        '${BookVault.dataPrefix}$key',
      ]),
      isEmpty,
    );
  } finally {
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _exportHistory(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  await tester.runAsync(fixture.initialize);
  addTearDown(() => fixture.finish(tester));
  final drafts = _drafts(fixture.services, _book());
  await tester.runAsync(() async {
    await drafts.open(createCopy: true);
    await drafts.save(_edited, expected: _original);
    await drafts.save(_later, expected: _edited);
    await drafts.save(_later, expected: _later);
    expect(await drafts.revisionHistory(), [_original, _edited]);
  });
  final exported = <String>[];
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showBookCreativeDraft(
              context,
              drafts,
              location: '第一章',
              accessChanges: fixture.services.contentPolicy,
              confirmCopy: false,
              exportDraft: (_, text) async => exported.add(text),
            ),
            child: const Text('创意改写'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('创意改写'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('查看草稿历史'));
  await fixture.waitFor(
    tester,
    () => find.text('草稿版本 2').evaluate().isNotEmpty,
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('草稿版本 2'));
  await tester.pumpAndSettle();
  expect(find.text(_edited), findsOneWidget);
  await tester.tap(find.text('另存此版本'));
  await tester.pumpAndSettle();
  expect(exported, [_edited]);
  expect(
    tester.widget<TextField>(find.byType(TextField)).controller!.text,
    _later,
  );
  expect(await tester.runAsync(drafts.open), _later);
  await fixture.finish(tester);
}

Future<void> _confirmCopy(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  await tester.runAsync(fixture.initialize);
  addTearDown(() => fixture.finish(tester));
  final services = fixture.services;
  final file = File('${services.root.path}/original.txt');
  final (book, digest) = (await tester.runAsync(() async {
    await file.writeAsString(_original);
    return (
      await services.books.localBooks.importLocal(file),
      await sha256.bind(file.openRead()).first,
    );
  }))!;
  var validations = 0;
  final drafts = _drafts(
    services,
    book,
    validate: () async {
      validations++;
    },
  );
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showBookCreativeDraft(
              context,
              drafts,
              location: '第一章',
              accessChanges: services.contentPolicy,
              confirmCopy: true,
            ),
            child: const Text('创意改写'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('创意改写'));
  await tester.pumpAndSettle();
  expect(find.text('创建创意副本？'), findsOneWidget);
  await tester.tap(find.text('取消'));
  await tester.pumpAndSettle();
  expect(validations, 0);
  final key = 'books_creative:${book.id}';
  expect(await services.books.store.read(key), isNull);

  await tester.tap(find.text('创意改写'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('创建创意副本'));
  await tester.pumpAndSettle();
  expect(validations, 1);
  expect(find.text('扇动蝴蝶的翅膀'), findsOneWidget);
  expect(
    tester.widget<SelectableText>(find.byType(SelectableText)).data,
    _original,
  );
  expect(await services.books.store.read(key), isNotNull);
  expect(
    await tester.runAsync(() => sha256.bind(file.openRead()).first),
    digest,
  );
  await fixture.finish(tester);
}

Book _book() =>
    Book('local', BookKind.text, '本机书', '', Uri.parse('book:creative-sample'));

BookCreativeDrafts _drafts(
  AppServices services,
  Book book, {
  Future<void> Function()? validate,
}) => BookCreativeDrafts(
  store: services.books.store,
  book: book,
  selection: VersionChapter(
    baseId: book.id,
    chapterId: 'one',
    revision: 'v1',
    displayPolicyVersion: 'current',
    paragraphs: [const VersionParagraph('one', _original)],
  ).anchor('one', 0, _original.length),
  check: (_) {},
  validateSource: validate ?? () async {},
);
