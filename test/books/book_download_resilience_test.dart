import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/features/books/application/book_chapter_writer.dart';
import 'package:zero_player/features/books/domain/book_chapter_writing.dart';
import 'package:zero_player/features/books/data/book_download_coordinator.dart';
import 'package:zero_player/features/books/data/book_download_retry.dart';
import 'package:zero_player/features/books/data/book_html.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_css.dart';
import 'package:zero_player/features/books/data/legado/legado_worker.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_download_plan.dart';

import '../../test_support/book_editions_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'ready fallback starts before stalled sources and shares the search',
    () async {
      final fixture = await BookEditionsFixture.create(
        denyTargetFrom: 0,
        stallSlowCatalog: true,
        waitForSlowStart: true,
      );
      addTearDown(fixture.close);
      final repo = fixture.services.books;
      final catalog = await repo.chapters(fixture.book, CancellationToken());
      final task = fixture.services.bookDownloads.start(
        fixture.book,
        catalog,
        const BookDownloadPlan(1, 3, true),
      );
      await task.done.timeout(const Duration(seconds: 8));
      expect(fixture.slowWaiting, isTrue);
      expect(fixture.slowReleased, isFalse);
      expect(fixture.http.fastSearches, 1);
      expect(task.status, BookDownloadStatus.completed, reason: task.error);
      expect(task.savedChapterIds, hasLength(3));
    },
  );

  test(
    'the reader also accepts a usable edition before a slow search finishes',
    () async {
      final fixture = await BookEditionsFixture.create(
        denyTargetFrom: 0,
        waitForSlowStart: true,
      );
      addTearDown(fixture.close);
      final repo = fixture.services.books;
      final catalog = await repo.chapters(fixture.book, CancellationToken());
      final read = await repo
          .readWithFallback(fixture.book, catalog.first, CancellationToken())
          .timeout(const Duration(seconds: 8));
      expect(fixture.slowWaiting, isTrue);
      expect(fixture.slowReleased, isFalse);
      expect(read.sourceBook.sourceId, fixture.sources['fast']!.id);
      expect(read.text, contains('替代渠道的正文'));
    },
  );

  test('only unambiguous static Legado download links are accepted', () {
    final page = parseBookHtml(
      '<div class="op"><a href="/index">目录</a>'
      '<a href="/full.txt">TXT 下载</a></div>',
    );
    expect(
      staticBookDownloadHref(page, 'class.op.0@tag.a.-1@href'),
      '/full.txt',
    );
    expect(staticBookDownloadHref(page, 'text.TXT 下载@href'), '/full.txt');
    expect(staticBookDownloadHref(page, 'a@href'), isNull);
    expect(staticBookDownloadHref(page, 'a@href<js>1</js>@href'), isNull);
    expect(staticBookDownloadHref(page, '@get:{d}'), isNull);
  });

  _fallbackValidationTests();
  _selectiveRetryTests();
  _fullDownloadRetryTests();
}

void _fallbackValidationTests() {
  for (final valid in [true, false]) {
    test(
      'full TXT download verifies every heading and preserves origins, valid=$valid',
      () async {
        final fixture = await BookEditionsFixture.create(
          directText:
              '第1章 标题0\n第一段正文\n第2章 标题1\n第二段正文\n第3章 标题${valid ? 2 : 4}\n第三段正文',
          serveTargetChapters: true,
        );
        addTearDown(fixture.close);
        final repo = fixture.services.books;
        final catalog = await repo.chapters(fixture.book, CancellationToken());
        final manager = fixture.services.bookDownloads;
        const plan = BookDownloadPlan(
          1,
          3,
          false,
          fullBook: true,
          preferDirect: true,
        );
        final task = manager.start(fixture.book, catalog, plan);
        await task.done.timeout(const Duration(seconds: 10));
        expect(task.status, BookDownloadStatus.completed, reason: task.error);
        expect(fixture.http.directRequests, 1);
        expect(fixture.targetChapterRequests, valid ? 0 : 3);
        final proof = await repo.store.provenText(fixture.book, catalog[1]);
        expect(
          proof!.evidence.originChapter.uri.path,
          valid ? '/book.txt' : '/chapter/1',
        );
        if (valid) {
          expect(proof.body, '第二段正文');
          final session = await BookChapterWriter(
            repo,
            fixture.book,
            CancellationToken(),
            () => true,
          ).prepare(ChapterWritingMode.next, catalog[1].id);
          expect(session.prompt.primary.quote, '第二段正文');
        }
        final resume = manager.start(fixture.book, catalog, plan);
        await resume.done;
        expect(
          resume.status,
          BookDownloadStatus.completed,
          reason: resume.error,
        );
        expect(resume.total, 0);
        expect(fixture.http.directRequests, 1);
      },
    );
  }
}

void _selectiveRetryTests() {
  test(
    'alternate-only retry skips the original even when it would succeed',
    () async {
      final f = await BookEditionsFixture.create(serveTargetChapters: true);
      addTearDown(f.close);
      final books = f.services.books;
      final catalog = await books.chapters(f.book, CancellationToken());
      final task = f.services.bookDownloads.start(
        f.book,
        catalog,
        BookDownloadPlan(1, 3, true, chapterIds: [catalog[1].id]),
        keepPlan: false,
        otherSourcesOnly: true,
      );
      await task.done;
      expect(task.status, BookDownloadStatus.completed);
      expect(f.targetChapterRequests, 0);
      expect(
        (await books.store.provenText(
          f.book,
          catalog[1],
        ))!.evidence.origin.sourceId,
        f.sources['fast']!.id,
      );
    },
  );

  test('selective retry drops only a fully verified original plan', () async {
    final f = await BookEditionsFixture.create(
      serveTargetChapters: true,
      targetTransientFailures: {
        0: [404],
        2: [404],
      },
    );
    addTearDown(f.close);
    final repo = f.services.books;
    final catalog = await repo.chapters(f.book, CancellationToken());
    final manager = f.services.bookDownloads;
    final first = manager.start(
      f.book,
      catalog,
      const BookDownloadPlan(1, 3, false),
    );
    await first.done;
    expect(first.failures, 2);
    for (final i in [0, 2]) {
      final task = manager.start(
        f.book,
        catalog,
        BookDownloadPlan(1, 3, false, chapterIds: [catalog[i].id]),
        keepPlan: false,
      );
      await task.done;
      final raw = await repo.store.readBookValue(
        f.book,
        'books_download:${f.book.id}',
      );
      expect(raw, i == 0 ? isNotNull : isNull);
    }
    expect(f.targetAttempts, {0: 2, 1: 1, 2: 2});
  });
}

void _fullDownloadRetryTests() {
  test(
    'full download expands a single visible page without a shelf entry',
    () async {
      final f = await BookEditionsFixture.create(
        serveTargetChapters: true,
        targetCatalogPages: 4,
      );
      addTearDown(f.close);
      final catalog = await f.services.books.chapters(
        f.book,
        CancellationToken(),
      );
      final task = f.services.bookDownloads.start(
        f.book,
        catalog.take(2).toList(),
        const BookDownloadPlan(1, 2, false, fullBook: true),
      );
      await task.done;
      expect(task.status, BookDownloadStatus.completed, reason: task.error);
      expect(f.targetChapterRequests, 12);
      expect(task.chapters.map((c) => c.id), catalog.map((c) => c.id));
    },
  );

  test(
    'tail beyond shelf window downloads independently and survives resume',
    () async {
      final f = await BookEditionsFixture.create(
        serveTargetChapters: true,
        targetChapterCount: 6001,
        targetCatalogPages: 4,
      );
      addTearDown(f.close);
      final manager = f.services.bookDownloads;
      final task = manager.start(
        f.book,
        [],
        const BookDownloadPlan(24003, 24004, false),
      );
      await task.done;
      expect(task.status, BookDownloadStatus.completed, reason: task.error);
      expect(f.targetAttempts, {24003: 1, 24004: 1});
      final entry = (await f.services.books.store.entry(f.book))!;
      expect(entry.chapters.length, 24004);
      expect(entry.catalogOmitted, 0);
      final ids = entry.chapters.map((c) => c.id).toList();
      expect(
        BookDownloadPlan.fromJson(
          BookDownloadPlan(1, 24004, false, chapterIds: ids).toJson(),
        )!.chapterIds,
        ids,
      );
      final resume = manager.start(
        f.book,
        entry.chapters.take(2).toList(),
        BookDownloadPlan(24003, 24004, false, chapterIds: ids.sublist(24002)),
      );
      await resume.done;
      expect(resume.status, BookDownloadStatus.completed);
      expect(resume.total, 0);
      expect(f.targetChapterRequests, 2);
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  _transientFailuresTests();
  _largeCatalogTests();
}

void _transientFailuresTests() {
  test('recovers transient failures with three default retries', () async {
    final fixture = await BookEditionsFixture.create(
      serveTargetChapters: true,
      targetTransientFailures: const {
        1: [503, 429, 504],
      },
    );
    addTearDown(fixture.close);
    final repo = fixture.services.books;
    final catalog = await repo.chapters(fixture.book, CancellationToken());
    final plan = BookDownloadPlan.fromJson({
      'first': 1,
      'last': 3,
      'fallback': false,
    })!;
    final task = fixture.services.bookDownloads.start(
      fixture.book,
      catalog,
      plan,
    );
    await task.done;
    expect(task.status, BookDownloadStatus.completed);
    expect(fixture.targetAttempts, {0: 1, 1: 4, 2: 1});
    expect(await repo.store.savedText(fixture.book), hasLength(3));
  });

  test('cancellation interrupts the retry delay', () async {
    final token = CancellationToken();
    final first = Completer<void>();
    var requests = 0;
    final task = retryBookChapter(token, 3, () async {
      requests++;
      first.complete();
      throw const RemoteFailure(FailureKind.network, 'disconnected');
    });
    final result = expectLater(task, throwsA(isA<RequestCancelled>()));
    await first.future;
    token.cancel();
    await result;
    expect(requests, 1);
  });

  test('a disabled retry count sends one attempt', () async {
    var attempts = 0;
    await expectLater(
      retryBookChapter(CancellationToken(), 0, () async {
        attempts++;
        throw const RemoteFailure(FailureKind.http, 'busy', status: 503);
      }),
      throwsA(isA<RemoteFailure>()),
    );
    expect(attempts, 1);
  });
}

void _largeCatalogTests() {
  test('parses a 6205 chapter single-page Legado catalog in order', () async {
    final source = parseBookSourceRecord({
      'bookSourceName': '长目录测试',
      'bookSourceUrl': 'https://books.example',
      'searchUrl': '/search?key={{key}}',
      'ruleSearch': {
        'bookList': '.book',
        'name': 'a@text',
        'bookUrl': 'a@href',
      },
      'ruleToc': {
        'chapterList': '.catalog@a',
        'chapterName': '@text',
        'chapterUrl': '@href',
      },
      'ruleContent': {'content': '.content'},
    });
    final book = Book(source.id, BookKind.text, '测试长目录', '', source.endpoint);
    final html = StringBuffer('<div class="catalog">');
    for (var i = 1; i <= 6205; i++) {
      html.write('<a href="/chapter/$i">第$i章</a>');
    }
    html.write('</div>');
    final result = await runLegadoJob(
      LegadoJob(
        source,
        book.uri,
        LegadoOperation.toc,
        input: html.toString(),
        book: book,
      ),
      CancellationToken(),
    );
    expect(result.chapters, hasLength(6205));
    expect(result.chapters.first.uri.path, '/chapter/1');
    expect(result.chapters.last.uri.path, '/chapter/6205');
  });

  test(
    'downloads and reads the tail of a saved 6205 chapter catalog',
    () async {
      final fixture = await BookEditionsFixture.create(
        targetChapterCount: 6205,
        serveTargetChapters: true,
      );
      addTearDown(fixture.close);
      final repo = fixture.services.books;
      final catalog = await repo.chapters(fixture.book, CancellationToken());
      expect(catalog, hasLength(6205));
      final task = fixture.services.bookDownloads.start(
        fixture.book,
        catalog,
        const BookDownloadPlan(6204, 6205, false),
      );
      await task.done;
      expect(task.status, BookDownloadStatus.completed, reason: task.error);
      expect(
        task.savedChapterIds,
        catalog.skip(6203).map((item) => item.id).toSet(),
      );
      expect((await repo.store.entry(fixture.book))!.chapters, hasLength(6205));
      expect(
        await repo.readText(fixture.book, catalog.last, CancellationToken()),
        isNotEmpty,
      );
      expect(fixture.targetChapterRequests, 2);
    },
  );
}
