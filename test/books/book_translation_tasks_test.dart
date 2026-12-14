import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/application/book_translation_tasks.dart';
import 'package:zero_player/features/books/data/book_store.dart';
import 'package:zero_player/features/books/data/book_vault.dart';
import 'package:zero_player/features/books/domain/book.dart';

final _book = Book(
  'translation-fixture',
  BookKind.text,
  '离线测试书',
  '',
  Uri.https('fixture.test', '/book'),
);
final _chapters = [
  for (var index = 1; index <= 2; index++)
    BookChapter('第 $index 章', Uri.https('fixture.test', '/chapter/$index')),
];

void main() {
  test(
    'an interrupted job survives restart and a stale attempt cannot rewrite it',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'translation-task-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/library.sqlite');
      final first = BookTranslationTasks(BookStore(AppDatabase(file)));
      final BookTranslationTask initial;
      try {
        initial = await _start(first);
        await first.progress(_book, initial, 1, () {});
      } finally {
        await _close(first);
      }

      final reopened = BookTranslationTasks(BookStore(AppDatabase(file)));
      addTearDown(() => _close(reopened));
      final saved = (await reopened.list(_book, () {})).single;
      expect(saved.id, initial.id);
      expect(saved.language, '英语');
      expect(saved.completedChapters, 1);
      expect(saved.completed, isFalse);
      final retry = await _start(reopened);
      expect(retry.attempt, initial.attempt + 1);
      await reopened.progress(_book, initial, 2, () {}, complete: true);
      expect((await reopened.list(_book, () {})).single.completed, isFalse);
      await reopened.progress(_book, retry, 2, () {}, complete: true);
      expect((await reopened.list(_book, () {})).single.completed, isTrue);
    },
  );

  test(
    'translation jobs follow book privacy across vault migration and lock',
    () async {
      final db = AppDatabase.memory();
      final store = BookStore(db);
      final tasks = BookTranslationTasks(store);
      addTearDown(() async {
        store.vault.dispose();
        await db.close();
      });
      await store.saveBook(_book, chapters: _chapters, favorite: true);
      final original = await _start(tasks);
      final key = BookTranslationTasks.storageKey(_book);
      final legacy = await store.read(key);
      expect(legacy, isNotNull);
      expect(await tasks.publicBookIds(), {_book.id});
      await store.vault.create('translation-password');
      await store.moveToVault(_book);
      expect(await store.read(key), isNull);
      final row = (await db.rows('SELECT value FROM app_meta WHERE key=?', [
        '${BookVault.dataPrefix}$key',
      ])).single;
      expect(row['value'], isNot(contains('英语')));
      await store.write(key, legacy);
      store.vault.lock();
      expect(await tasks.publicBookIds(), isEmpty);
      expect(await tasks.list(_book, () {}), isEmpty);
      expect(await store.vault.unlock('translation-password'), isTrue);
      expect(await store.read(key), isNull);
      expect((await tasks.list(_book, () {})).single.id, original.id);
    },
  );
}

Future<void> _close(BookTranslationTasks tasks) async {
  tasks.store.vault.dispose();
  await tasks.store.db.close();
}

Future<BookTranslationTask> _start(BookTranslationTasks tasks) => tasks.begin(
  book: _book,
  chapters: _chapters,
  whole: true,
  provider: 'fixture-provider',
  language: '英语',
  check: () {},
);
