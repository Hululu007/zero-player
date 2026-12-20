import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/data/book_download_coordinator.dart';
import 'package:zero_player/features/books/domain/book_download_plan.dart';
import '../../test_support/book_editions_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'a single worker advances healthy chapters before a bounded retry, then resumes only the gap',
    () async {
      final f = await BookEditionsFixture.create(
        serveTargetChapters: true,
        targetTransientFailures: const {
          0: [503, 503],
        },
      );
      addTearDown(f.close);
      final repo = f.services.books;
      final chapters = await repo.chapters(f.book, CancellationToken());
      final manager = BookDownloadCoordinator(repo, maxConcurrency: 1);
      addTearDown(manager.close);
      final order = <int>[];
      final clock = Stopwatch()..start();
      final times = <int>[];
      f.http.beforeChapter = (i) async {
        order.add(i);
        times.add(clock.elapsedMilliseconds);
      };
      const plan = BookDownloadPlan(1, 3, false, retryCount: 1);
      final task = manager.start(f.book, chapters, plan);
      await task.done;
      expect(order, [0, 1, 2, 0]);
      expect(times.last - times.first, greaterThanOrEqualTo(245));
      expect(task.status, BookDownloadStatus.partial);
      expect(task.failures, 1);
      expect(task.finished, 3);
      final resumed = manager.start(f.book, chapters, plan);
      await resumed.done;
      expect(resumed.status, BookDownloadStatus.completed);
      for (final chapter in chapters) {
        expect(
          await repo.readText(
            f.book,
            chapter,
            CancellationToken(),
            offlineOnly: true,
          ),
          isNotEmpty,
        );
      }
      expect(order, [0, 1, 2, 0, 0]);
    },
  );
  test(
    'pause cancels a delayed retry without dropping healthy chapters',
    () async {
      final f = await BookEditionsFixture.create(
        serveTargetChapters: true,
        targetTransientFailures: const {
          0: [503],
        },
      );
      addTearDown(f.close);
      final repo = f.services.books;
      final chapters = await repo.chapters(f.book, CancellationToken());
      final manager = BookDownloadCoordinator(repo, maxConcurrency: 1);
      addTearDown(manager.close);
      final task = manager.start(
        f.book,
        chapters,
        const BookDownloadPlan(1, 2, false),
      );
      task.addListener(() {
        if (task.finished == 1 && !task.token.isCancelled) task.pause();
      });
      await task.done;
      expect(task.status, BookDownloadStatus.paused);
      expect(f.targetAttempts, {0: 1, 1: 1});
      expect(task.savedChapterIds, [chapters[1].id]);
    },
  );
  for (final stopDownload in [true, false]) {
    test('shared chapter cancellation, stopDownload=$stopDownload', () async {
      final f = await BookEditionsFixture.create(serveTargetChapters: true);
      addTearDown(f.close);
      final repo = f.services.books;
      final chapters = await repo.chapters(f.book, CancellationToken());
      final entered = Completer<void>(), release = Completer<void>();
      f.http.beforeChapter = (_) async {
        if (!entered.isCompleted) entered.complete();
        await release.future;
      };
      final token = CancellationToken();
      Future<String> read() => repo.readText(f.book, chapters.first, token);
      BookDownloadTask start() => f.services.bookDownloads.start(
        f.book,
        chapters,
        const BookDownloadPlan(1, 1, false),
      );
      final first = stopDownload ? start() : null;
      final reading = stopDownload ? null : read();
      await entered.future;
      final task = first ?? start();
      final result = reading ?? read();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      if (stopDownload) {
        task.pause();
        await task.done.timeout(const Duration(seconds: 1));
        expect(task.status, BookDownloadStatus.paused);
        release.complete();
        expect(await result, isNotEmpty);
        expect(await repo.store.savedText(f.book), isEmpty);
      } else {
        final cancelled = expectLater(result, throwsA(isA<RequestCancelled>()));
        token.cancel();
        await cancelled.timeout(const Duration(seconds: 1));
        release.complete();
        await task.done;
        expect(task.status, BookDownloadStatus.completed);
        expect(
          await repo.readText(
            f.book,
            chapters.first,
            CancellationToken(),
            offlineOnly: true,
          ),
          isNotEmpty,
        );
      }
      expect(f.targetChapterRequests, 1);
    });
  }
  test('different versions never borrow a chapter response', () async {
    final f = await BookEditionsFixture.create(serveTargetChapters: true);
    addTearDown(f.close);
    final repo = f.services.books;
    final chapter = (await repo.chapters(f.book, CancellationToken())).first;
    final gate = Completer<void>();
    f.http.beforeChapter = (_) async {
      if (f.targetChapterRequests == 2) gate.complete();
      await gate.future.timeout(const Duration(seconds: 3));
    };
    await Future.wait([
      for (final version in [
        chapter,
        chapter.forDownload(formattedTitle: '修订'),
      ])
        repo.readText(f.book, version, CancellationToken()),
    ]);
    expect(f.targetChapterRequests, 2);
  });
  test('measure simultaneous readers and manual download', () async {
    final f = await BookEditionsFixture.create(
      serveTargetChapters: true,
      targetChapterCount: 24,
    );
    addTearDown(f.close);
    final repo = f.services.books;
    final chapters = await repo.chapters(f.book, CancellationToken());
    final gate = Completer<void>();
    f.http.beforeChapter = (_) => gate.future;
    final reads = List.generate(
      3,
      (_) => repo.readText(f.book, chapters.first, CancellationToken()),
    );
    final manager = BookDownloadCoordinator(repo, maxConcurrency: 8);
    addTearDown(manager.close);
    final task = manager.start(
      f.book,
      chapters,
      const BookDownloadPlan(1, 1, false),
    );
    await Future<void>.delayed(const Duration(milliseconds: 300));
    gate.complete();
    await Future.wait(reads);
    await task.done;
    final same = f.targetChapterRequests;
    int active = 0, peak = 0;
    final widths = <int>[];
    f.http.beforeChapter = (i) async {
      active++;
      if (active > peak) peak = active;
      widths.add(active);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      active--;
    };
    final time = Stopwatch()..start();
    final others = manager.start(
      f.book,
      chapters,
      const BookDownloadPlan(2, 24, false),
    );
    await others.done;
    // ignore: avoid_print
    print(
      'same=$same widths=$widths peak=$peak elapsed=${time.elapsedMilliseconds}ms',
    );
    expect(others.savedChapterIds, hasLength(23));
    expect(same, 1);
  });
}
