import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/data/book_download_coordinator.dart';
import 'package:zero_player/features/books/data/book_download_evidence.dart';
import 'package:zero_player/features/books/data/book_store.dart';
import 'package:zero_player/features/books/domain/book_download_plan.dart';

import '../../test_support/book_editions_fixture.dart';

String _txt(String first) => '第1章 标题0\n$first\n第2章 标题1\n第二段正文\n第3章 标题2\n第三段正文';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('final cancellation rolls back both the record and pointer', () async {
    final fixture = await BookEditionsFixture.create();
    addTearDown(fixture.close);
    final books = fixture.services.books;
    final book = fixture.book;
    final store = books.store;
    final first = (await books.chapters(book, CancellationToken())).first;
    final guard = books.downloadGuard;
    final proof = await guard.capture(book, first, book, first);
    Future<void> validate() => guard.validate(proof);
    await store.saveProvenText(book, first, '旧版正文', proof, validate);
    final token = CancellationToken();
    var validations = 0;
    await expectLater(
      store.db.atomic(() async {
        await store.saveProvenText(book, first, '不应提交', proof, () async {
          validations++;
          await validate();
        }, checkBeforeCommit: token.check);
        token.cancel();
      }),
      throwsA(isA<RequestCancelled>()),
    );
    expect(validations, 1);
    expect((await store.provenText(book, first))!.body, '旧版正文');
    expect(await store.provenTextVersions(book, first), hasLength(1));
  });

  test(
    'reloading a same-ID proof retains different origin metadata and titles',
    () async {
      final f = await BookEditionsFixture.create(serveTargetChapters: true);
      addTearDown(f.close);
      final books = f.services.books;
      final chapter = (await books.chapters(f.book, CancellationToken())).first;
      final proof = await books.downloadGuard.capture(
        f.book,
        chapter,
        f.book,
        chapter,
      );
      final shared = BookDownloadEvidence.fromJson(proof.toJson());
      expect(shared.origin, same(shared.target));
      expect(shared.originChapter, same(shared.targetChapter));
      final changed = BookDownloadEvidence.fromJson({
        ...proof.toJson(),
        'origin': {...f.book.toJson(), 'category': '其他分类'},
        'originChapter': {...chapter.toJson(), 'title': '另一个标题'},
      });
      expect(changed.origin.id, changed.target.id);
      expect(changed.originChapter.id, changed.targetChapter.id);
      expect(changed.origin.category, '其他分类');
      expect(changed.originChapter.title, '另一个标题');
      expect(changed.targetChapter.title, chapter.title);
    },
  );

  for (final direct in [false, true]) {
    final route = direct ? 'TXT' : 'chapter';
    test(
      '$route repairs damaged versions without changing pinned text',
      () async {
        final fixture = await BookEditionsFixture.create(
          directText: direct ? _txt('第一段正文') : null,
          serveTargetChapters: true,
        );
        addTearDown(fixture.close);
        final book = fixture.book;
        final books = fixture.services.books;
        final store = books.store;
        final chapters = await books.chapters(book, CancellationToken());
        final first = chapters.first;
        final guard = books.downloadGuard;
        final previous = await guard.capture(book, first, book, first);
        await store.saveProvenText(
          book,
          first,
          '旧版正文',
          previous,
          () => guard.validate(previous),
        );
        final pinned = (await store.provenTextFingerprint(book, first))!;
        Future<BookDownloadTask> download({bool refresh = false}) async {
          final plan = BookDownloadPlan(
            1,
            3,
            false,
            fullBook: true,
            preferDirect: direct,
            refreshText: refresh,
          );
          final task = fixture.services.bookDownloads.start(
            book,
            chapters,
            plan,
          );
          await task.done;
          expect(task.status, BookDownloadStatus.completed, reason: task.error);
          return task;
        }

        await download(refresh: true);
        final fingerprints = await store.provenTextFingerprints(book);
        final expected = [
          for (final chapter in chapters)
            (await store.provenText(book, chapter))!.body,
        ];
        // Keep both current pointers. One record has bad JSON content, the
        // other was persisted with the wrong SQLite storage class.
        for (final (index, chapter) in chapters.take(2).indexed) {
          final key =
              'books_proven_text_record:${book.id}:${chapter.id}:${fingerprints[chapter.id]}';
          await store.db.customStatement(
            index == 0
                ? "UPDATE app_meta SET value='{}' WHERE key=?"
                : 'UPDATE app_meta SET value=zeroblob(4) WHERE key=?',
            [key],
          );
        }
        expect((await download()).savedChapterIds, {first.id, chapters[1].id});
        expect(await store.provenTextFingerprints(book), fingerprints);
        for (final (index, chapter) in chapters.indexed) {
          expect(
            (await store.provenText(book, chapter))!.body,
            expected[index],
          );
        }
        expect(
          (await store.provenText(book, first, fingerprint: pinned))!.body,
          '旧版正文',
        );
        expect(await store.provenTextVersions(book, first), hasLength(2));
        expect((await download()).total, 0);
        expect(fixture.http.directRequests, direct ? 2 : 0);
        expect(fixture.targetChapterRequests, direct ? 0 : 5);
      },
    );

    test(
      '$route pauses on SQLite FULL and resumes without changing source',
      () async {
        final body = '山间一场春雨。' * 9000;
        final fixture = await BookEditionsFixture.create(
          directText: direct ? _txt(body) : null,
          serveTargetChapters: true,
        );
        addTearDown(fixture.close);
        fixture.chapterBody = body;
        fixture.releaseSlow();
        final book = fixture.book;
        final books = fixture.services.books;
        final store = books.store;
        final db = store.db;
        final chapters = await books.chapters(book, CancellationToken());
        final manager = BookDownloadCoordinator(books, maxConcurrency: 1);
        addTearDown(manager.close);
        final plan = BookDownloadPlan(
          1,
          3,
          true,
          fullBook: true,
          preferDirect: direct,
        );
        final key = 'books_download:${book.id}';
        // Leave space for plan metadata but never the first large proof.
        await db.customStatement('VACUUM');
        final pages =
            (await db.rows('PRAGMA page_count')).single['page_count'] as int;
        final limit = pages + 8;
        final applied = await db.rows('PRAGMA max_page_count = $limit');
        expect(applied.single['max_page_count'], limit);
        try {
          final task = manager.start(book, chapters, plan);
          await task.done;
          expect(task.status, BookDownloadStatus.paused, reason: task.error);
          expect(task.error, contains('空间已满'));
          expect(task.savedChapterIds, isEmpty);
          expect(await store.provenChapters('text', book), isEmpty);
          expect(await store.provenTextVersions(book, chapters.first), isEmpty);
          expect(fixture.http.fastSearches, 0);
          expect(fixture.http.directRequests, direct ? 1 : 0);
          expect(fixture.targetChapterRequests, direct ? 0 : 1);
        } finally {
          await db.rows('PRAGMA max_page_count = ${pages + 1024}');
        }
        final saved = BookDownloadPlan.fromJson(
          await store.readBookValue(book, key),
        )!;
        expect(saved.chapterIds, chapters.map((c) => c.id));
        final resumed = manager.start(book, chapters, saved);
        await resumed.done;
        expect(
          resumed.status,
          BookDownloadStatus.completed,
          reason: resumed.error,
        );
        expect(resumed.savedChapterIds, hasLength(3));
        expect((await store.provenText(book, chapters.first))!.body, body);
        expect(await store.readBookValue(book, key), isNull);
      },
    );
  }
}
