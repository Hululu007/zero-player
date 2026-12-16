import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/diagnostics/performance_counters.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/data/book_download_coordinator.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_download_plan.dart';

import '../../test_support/book_editions_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'measure chapter transfer, verified resume and long catalog',
    () async {
      final fixture = await BookEditionsFixture.create(
        targetChapterCount: 120,
        serveTargetChapters: true,
      );
      addTearDown(fixture.close);
      final before = PerformanceCounters.enabled;
      addTearDown(() {
        PerformanceCounters.enabled = before;
        PerformanceCounters.reset();
      });
      final books = fixture.services.books;
      final book = fixture.book;
      final catalog = await books.chapters(book, CancellationToken());
      final manager = fixture.services.bookDownloads;
      fixture.chapterBody = '窗外是一片安静的山林，晨光穿过树叶落到溪边。' * 100;
      Future<void> measure(
        String label,
        List<BookChapter> input,
        BookDownloadPlan plan,
        int count,
      ) async {
        final requests = fixture.targetChapterRequests;
        PerformanceCounters.reset();
        PerformanceCounters.enabled = true;
        final clock = Stopwatch()..start();
        var last = 0, worst = 0, first = -1;
        void record() {
          final now = clock.elapsedMilliseconds;
          if (now - last > worst) worst = now - last;
          last = now;
        }

        final heartbeat = Timer.periodic(
          const Duration(milliseconds: 10),
          (_) => record(),
        );
        try {
          final task = manager.start(book, input, plan);
          task.addListener(() {
            if (first < 0 && task.finished > 0) {
              first = clock.elapsedMilliseconds;
            }
          });
          await task.done;
          record();
          expect(task.status, BookDownloadStatus.completed, reason: task.error);
          expect(task.savedChapterIds.length, count);
          expect(fixture.targetChapterRequests - requests, count);
          // ignore: avoid_print
          print(
            '$label total=${clock.elapsedMilliseconds}ms firstProgress=${first}ms maxTimerGap=${worst}ms ${PerformanceCounters.snapshot()}',
          );
        } finally {
          heartbeat.cancel();
        }
      }

      const plan = BookDownloadPlan(1, 120, false);
      await measure('online', catalog, plan, 120);
      await measure('resume', catalog, plan, 0);
      final long = List.generate(
        12000,
        (i) => BookChapter('章节$i', Uri.https('target.example', '/chapter/$i')),
      );
      await measure(
        'long catalog tail',
        long,
        const BookDownloadPlan(12000, 12000, false),
        1,
      );
    },
    skip: !const bool.fromEnvironment('BOOK_DOWNLOAD_BENCHMARK'),
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
