import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/data/book_download_coordinator.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_download_plan.dart';
import '../../test_support/book_editions_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'pausing during catalog discovery keeps an existing full plan intact',
    () async {
      final f = await BookEditionsFixture.create(serveTargetChapters: true);
      addTearDown(f.close);
      final books = f.services.books;
      final catalog = await books.chapters(f.book, CancellationToken());
      final store = books.store;
      await store.saveBook(f.book, chapters: catalog.skip(1).toList());
      final key = 'books_download:${f.book.id}';
      final previous = BookDownloadPlan(
        1,
        3,
        true,
        fullBook: true,
        chapterIds: catalog.map((c) => c.id).toList(),
      );
      await store.writeBookValue(f.book, key, previous.toJson());
      final task = f.services.bookDownloads.start(
        f.book,
        catalog.skip(1).toList(),
        const BookDownloadPlan(1, 2, false, fullBook: true),
      );
      task.pause();
      await task.done;
      expect(task.status, BookDownloadStatus.paused);
      expect(await store.readBookValue(f.book, key), previous.toJson());
      expect(f.targetChapterRequests, 0);
    },
  );

  test('short Retry-After also holds back other chapter workers', () async {
    final f = await BookEditionsFixture.create(
      serveTargetChapters: true,
      targetChapterCount: 5,
      targetTransientFailures: const {
        0: [429],
      },
    );
    addTearDown(f.close);
    f.http.transientWait = 1;
    final catalog = await f.services.books.chapters(
      f.book,
      CancellationToken(),
    );
    final task = f.services.bookDownloads.start(
      f.book,
      catalog,
      const BookDownloadPlan(1, 5, false),
    );
    await f.http.throttled.future.timeout(const Duration(seconds: 5));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(f.targetAttempts.keys, everyElement(lessThan(2)));
    await task.done;
    expect(task.status, BookDownloadStatus.completed);
    expect(f.targetAttempts, {0: 2, 1: 1, 2: 1, 3: 1, 4: 1});
  });

  test('one slow probe cannot stall the rest of a healthy book', () async {
    final f = await BookEditionsFixture.create(
      serveTargetChapters: true,
      targetChapterCount: 8,
    );
    addTearDown(f.close);
    f.http.stallTargetChapter = 0;
    final catalog = await f.services.books.chapters(
      f.book,
      CancellationToken(),
    );
    final task = f.services.bookDownloads.start(
      f.book,
      catalog,
      const BookDownloadPlan(1, 8, false),
    );
    final others = Completer<void>();
    task.addListener(() {
      if (task.finished >= 7 && !others.isCompleted) others.complete();
    });
    try {
      await f.http.stalled.future.timeout(const Duration(seconds: 5));
      await others.future.timeout(const Duration(seconds: 5));
      expect(task.savedChapterIds, catalog.skip(1).map((c) => c.id).toSet());
      expect(f.http.resumed.isCompleted, isFalse);
    } finally {
      f.releaseSlow();
      await task.done;
    }
    expect(task.status, BookDownloadStatus.completed);
    expect(f.targetAttempts, {for (var i = 0; i < 8; i++) i: 1});
  });

  test(
    'parallel books share slots, cancellation removes waiting chapters',
    () async {
      final f = await BookEditionsFixture.create(serveTargetChapters: true);
      addTearDown(f.close);
      final catalog = await f.services.books.chapters(
        f.book,
        CancellationToken(),
      );
      final gate = Completer<void>();
      final occupied = Completer<void>();
      var peak = 0, active = 0;
      final calls = <String>[];
      final manager = BookDownloadCoordinator(
        f.services.books,
        maxConcurrency: 2,
        downloadChapter: (book, chapter, token) async {
          calls.add(book.id);
          active++;
          if (active > peak) peak = active;
          if (active == 2 && !occupied.isCompleted) occupied.complete();
          try {
            await gate.future;
            token.check();
          } finally {
            active--;
          }
        },
      );
      addTearDown(manager.close);
      const plan = BookDownloadPlan(1, 3, false);
      Book other(int i) => Book(
        f.book.sourceId,
        BookKind.text,
        '书$i',
        '作者',
        f.book.uri.resolve('/$i'),
      );
      final first = manager.start(f.book, catalog, plan);
      await occupied.future.timeout(const Duration(seconds: 5));
      final paused = manager.start(other(2), catalog, plan);
      final last = manager.start(other(3), catalog, plan);
      final prepared = Completer<void>();
      last.addListener(() {
        if (last.total == 3 && !prepared.isCompleted) prepared.complete();
      });
      try {
        await prepared.future.timeout(const Duration(seconds: 5));
        await Future<void>.delayed(Duration.zero);
        paused.pause();
        await paused.done.timeout(const Duration(seconds: 3));
        expect(paused.status, BookDownloadStatus.paused);
        expect(calls, [f.book.id, f.book.id]);
      } finally {
        gate.complete();
        await Future.wait([first.done, paused.done, last.done]);
      }
      expect(peak, 2);
      expect(last.finished, 3);
      expect(calls.where((id) => id == other(3).id), hasLength(3));
      expect(calls, hasLength(6));
    },
  );
}
