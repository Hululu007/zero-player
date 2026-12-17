part of 'book_discovery_category_policy_test.dart';

BookSource _pagedHtmlSource() => BookSource.fromJson({
  'name': '分页阅读源',
  'url': 'https://chapter-pages.example/',
  'kind': 'text',
  'format': 'html',
  'search': '/search/{key}',
  'rules': {
    'list': '.bookbox',
    'title': 'a@text',
    'book': 'a@href',
    'chapters': '.chapter',
    'chapterTitle': '@text',
    'chapterUrl': '@href',
    'content': '.body@text',
    'nextContent': '.next@href',
  },
});

void _chapterPagingTests() {
  _chapterBudgetTests();
  _lastChapterTests();
  for (final legado in [false, true]) {
    final name = legado ? 'Legado' : 'HTML';
    BookSource sourceForTest() =>
        legado ? _readingSource('chapter-pages.example') : _pagedHtmlSource();

    test(
      '$name batch saves distinct pages even with identical text and retries only a failed page',
      () async {
        await _withFixture((f) async {
          final source = sourceForTest();
          await f.install(source);
          final book = _readingBook(source);
          final chapters = [
            for (int i = 1; i <= 12; i++)
              BookChapter('第$i章', source.endpoint.resolve('/chapter/$i')),
          ];
          for (int i = 1; i <= chapters.length; i++) {
            f.pages['/chapter/$i'] = '<p class="body">第$i章正文</p>';
          }
          for (final (i, count) in [(5, 10), (10, 22)]) {
            for (var page = 1; page <= count; page++) {
              final path = page == 1 ? '/chapter/$i' : '/chapter/$i/$page';
              final next = page < count
                  ? '<a class="next" href="/chapter/$i/${page + 1}">下一页</a>'
                  : '<a class="next" href="/outside">下一章</a>';
              f.pages[path] =
                  '<p class="body">正文第${(page - 1) % 11 + 1}页</p>$next';
            }
          }
          f.failures['/chapter/10/18'] = [503];
          final task = f.services.bookDownloads.start(
            book,
            chapters,
            const BookDownloadPlan(1, 12, false, retryCount: 1),
          );
          await task.done;
          expect(
            task.savedChapterIds,
            hasLength(12),
            reason: '${task.error} ${task.failedChapters.values}',
          );
          final paths = f.requests.map((r) => r.$2.path);
          expect(paths, isNot(contains('/outside')));
          expect(paths.where((p) => p == '/chapter/10/18'), hasLength(2));
          expect(paths.where((p) => p == '/chapter/10'), hasLength(1));
          expect(paths, hasLength(10 + 10 + 22 + 1));
          for (final (i, count) in [(5, 10), (10, 22)]) {
            final saved = await f.repo.store.provenText(book, chapters[i - 1]);
            expect(
              saved?.body,
              List.generate(
                count,
                (index) => '正文第${index % 11 + 1}页',
              ).join('\n\n'),
            );
          }
        });
      },
    );
    _chapterCycleTests(name, sourceForTest);
    _chapterIndexTests(name, sourceForTest);
    _partialIndexTests(name, sourceForTest);
  }

  _pageOrderTests();
  _refreshChapterTests();
  _chapterLoopAndLimitTests();
}

void _partialIndexTests(String name, BookSource Function() sourceForTest) {
  const count = 7;
  final paths = [for (int i = 1; i <= count; i++) '/p/$i'];
  String body(String edition, int page) => '$edition第$page页';
  String expected(String edition) =>
      [for (int i = 1; i <= count; i++) body(edition, i)].join('\n\n');
  void publish(_Fixture f, String edition, Iterable<int> Function(int) index) {
    for (int i = 1; i <= count; i++) {
      final links = index(i).map((n) => '<a class="next" href="/p/$n">$n</a>');
      f.pages['/p/$i'] =
          '<p class="body">${body(edition, i)}</p><nav>${links.join()}</nav>';
    }
  }

  for (final refresh in [false, true]) {
    for (final conflict in [false, true]) {
      final operation = refresh ? 'refresh' : 'initial download';
      final kind = conflict ? 'conflicting' : 'sliding';
      test('$name $kind page index on $operation', () async {
        await _withFixture((f) async {
          final source = sourceForTest();
          await f.install(source);
          final book = _readingBook(source);
          final chapter = BookChapter(
            '正文',
            source.endpoint.resolve(paths.first),
          );
          Future<String?> saved() async =>
              (await f.repo.store.provenText(book, chapter))?.body;
          if (refresh) {
            publish(f, '原版', (i) => [if (i < count) i + 1]);
            final old = await _downloadChapterCopy(f, book, chapter);
            expect(old.status, BookDownloadStatus.completed);
            expect(await saved(), expected('原版'));
            f.requests.clear();
          }

          publish(f, '新版', (i) {
            if (conflict && i == 1) return [1, 2, 3, 4, 5, 6, 7];
            if (conflict && i == 2) return [1, 2, 4, 3, 7];
            return {1, if (i > 1) i - 1, i, if (i < count) i + 1, count};
          });
          final task = await _downloadChapterCopy(
            f,
            book,
            chapter,
            refresh: refresh,
          );
          final requested = f.requests.map((r) => r.$2.path);
          if (conflict) {
            expect(await saved(), refresh ? expected('原版') : isNull);
            expect(task.status, BookDownloadStatus.partial);
            expect(task.savedChapterIds, isEmpty);
            expect(
              task.failedChapters[chapter.id],
              BookChapterPages.unclearOrder,
            );
            final reasons =
                await f.repo.store.readBookValue(
                      book,
                      'books_download_failures:${book.id}',
                    )
                    as Map;
            expect(
              bookDownloadFailureReason(reasons[chapter.id]),
              BookChapterPages.unclearOrder,
            );
            expect(requested, paths.take(2));
          } else {
            expect(await saved(), expected('新版'));
            expect(requested, paths);
            expect(task.status, BookDownloadStatus.completed);
            expect(task.savedChapterIds, {chapter.id});
          }
        });
      });
    }
  }
}

void _pageOrderTests() {
  List<String> walk(Map<String, List<String>> indexes) {
    final pages = BookChapterPages<String>();
    final order = <String>[];
    String? current = 'start';
    while (current != null) {
      pages.begin(current);
      order.add(current);
      current = pages.next(indexes[current] ?? const [], (key) => key);
    }
    return order;
  }

  test(
    'page index keeps omitted links until later pages resolve the order',
    () {
      expect(
        walk({
          'start': ['start', 'z', 'x', 'b', 'end'],
          'z': ['z', 'x', 'y', 'end'],
          'x': ['x', 'y', 'b'],
        }),
        ['start', 'z', 'x', 'y', 'b', 'end'],
      );
    },
  );

  test('page index follows sliding windows through the last allowed page', () {
    for (final count in [3, 7, 15, BookChapterPages.maxPages]) {
      final keys = ['start', for (int i = 1; i < count; i++) 'p$i'];
      for (final radius in [1, 2, 4]) {
        for (final includeCurrent in [true, false]) {
          final indexes = <String, List<String>>{};
          for (var i = 0; i < count; i++) {
            indexes[keys[i]] = [
              for (var j = 0; j < count; j++)
                if ((includeCurrent || j != i) &&
                    (j == 0 || j == count - 1 || (i - j).abs() <= radius))
                  keys[j],
            ];
          }
          expect(
            walk(indexes),
            keys,
            reason: 'pages=$count radius=$radius current=$includeCurrent',
          );
        }
      }
    }
  });

  test(
    'page index rejects ambiguous next pages and out-of-order past pages',
    () {
      for (final index in [
        ['b', 'c'],
        ['b', 'start', 'end'],
        ['start', 'c', 'b', 'end'],
      ]) {
        expect(
          () => walk({
            'start': ['start', 'b', 'end'],
            'b': index,
          }),
          throwsA(isA<BookChapterPageException>()),
        );
      }
    },
  );
}

void _chapterIndexTests(String name, BookSource Function() sourceForTest) {
  for (final (first, count, repeated) in [
    (1, 15, false),
    (2, 15, false),
    (1, 3, false),
    (2, 129, false),
    (1, 15, true),
  ]) {
    final kind = repeated ? 'repeated' : 'first-page';
    test('$name $kind index $first–$count is consumed in order', () async {
      await _withFixture((f) async {
        final source = sourceForTest();
        await f.install(source);
        final book = _readingBook(source);
        final chapter = BookChapter('正文', source.endpoint.resolve('/p/1'));
        final links = [
          for (var i = first; i <= count; i++)
            '<a class="next" href="$i">$i</a>',
          '<a class="next" href="/outside">下一章</a>',
        ].join();
        for (var i = 1; i <= count; i++) {
          f.pages['/p/$i'] =
              '<p class="body">第$i页</p>${i == 1 || repeated ? links : ''}';
        }
        final task = f.services.bookDownloads.start(book, [
          chapter,
        ], const BookDownloadPlan(1, 1, false, retryCount: 0));
        await task.done;
        final saved = await f.repo.store.provenText(book, chapter);
        final paths = f.requests.map((r) => r.$2.path);
        if (count > BookChapterPages.maxPages) {
          expect(task.status, BookDownloadStatus.partial);
          expect(task.failedChapters[chapter.id], BookChapterPages.tooMany);
          expect(saved, isNull);
          expect(paths, ['/p/1']);
          return;
        }
        expect(task.status, BookDownloadStatus.completed);
        expect(task.savedChapterIds, {chapter.id});
        expect(paths, [for (var i = 1; i <= count; i++) '/p/$i']);
        expect(
          saved?.body,
          List.generate(count, (i) => '第${i + 1}页').join('\n\n'),
        );
      });
    });
  }

  _indexedRefreshTest(name, sourceForTest);
}

void _indexedRefreshTest(String name, BookSource Function() sourceForTest) {
  test(
    '$name indexed refresh keeps old text on a middle-page failure',
    () async {
      await _withFixture((f) async {
        final source = sourceForTest();
        await f.install(source);
        final book = _readingBook(source);
        final chapter = BookChapter('正文', source.endpoint.resolve('/1'));
        f.pages['/1'] = '<p class="body">旧副本</p>';
        await _downloadChapterCopy(f, book, chapter);
        f.requests.clear();
        for (var i = 1; i <= 4; i++) {
          f.pages['/$i'] = '<p class="body">第$i页</p>';
        }
        f.pages['/1'] =
            '${f.pages['/1']}<nav>'
            '<a class="next" href="/2">2</a>'
            '<a class="next" href="/3">3</a>'
            '<a class="next" href="/4">4</a></nav>';
        f.failures['/3'] = [503];
        final failed = await _downloadChapterCopy(
          f,
          book,
          chapter,
          refresh: true,
        );
        expect(failed.status, BookDownloadStatus.partial);
        expect(failed.failedChapters, contains(chapter.id));
        expect(failed.savedChapterIds, isEmpty);
        expect(f.requests.map((r) => r.$2.path), ['/1', '/2', '/3']);
        expect((await f.repo.store.provenText(book, chapter))?.body, '旧副本');

        f.requests.clear();
        f.pages['/2'] = '${f.pages['/2']}<a class="next" href="/3">下一页</a>';
        final retried = await _downloadChapterCopy(
          f,
          book,
          chapter,
          refresh: true,
        );
        expect(retried.status, BookDownloadStatus.completed);
        expect(f.requests.map((r) => r.$2.path), ['/1', '/2', '/3', '/4']);
        expect(
          (await f.repo.store.provenText(book, chapter))?.body,
          '第1页\n\n第2页\n\n第3页\n\n第4页',
        );
      });
    },
  );
}

Future<BookDownloadTask> _downloadChapterCopy(
  _Fixture f,
  Book book,
  BookChapter chapter, {
  bool refresh = false,
}) async {
  final task = f.services.bookDownloads.start(
    book,
    [chapter],
    BookDownloadPlan(
      1,
      1,
      false,
      retryCount: 0,
      chapterIds: [chapter.id],
      refreshText: refresh,
    ),
    selectedChapter: chapter,
    keepPlan: false,
  );
  await task.done;
  return task;
}

void _refreshChapterTests() {
  test(
    'a manual refresh keeps the previous copy until a full chapter arrives',
    () async {
      await _withFixture((f) async {
        final source = _pagedHtmlSource();
        await f.install(source);
        final book = _readingBook(source);
        final chapter = BookChapter('正文', source.endpoint.resolve('/1'));
        f.pages['/1'] = '<p class="body">旧副本</p>';
        await _downloadChapterCopy(f, book, chapter);
        Future<String?> saved() async =>
            (await f.repo.store.provenText(book, chapter))?.body;
        expect(await saved(), '旧副本');
        f.pages['/1'] = '<p class="body">${'甲' * 500001}</p>';
        await _downloadChapterCopy(f, book, chapter, refresh: true);
        expect(await saved(), '旧副本');
        final complete = '${'甲' * 260000}结尾';
        f.pages['/1'] = '<p class="body">$complete</p>';
        await _downloadChapterCopy(f, book, chapter, refresh: true);
        expect(f.requests, hasLength(3));
        final text = await saved();
        expect(text?.length, complete.length);
        expect(text, endsWith('结尾'));
      });
    },
  );
}

void _chapterLoopAndLimitTests() {
  test(
    'redirect cycles and excessive HTML stop before another page is parsed',
    () {
      final pages = BookChapterPages();
      final first = Uri.https('chapter-pages.example', '/1');
      final next = first.resolve('/2');
      pages.begin(first.toString());
      pages.received(first, Document(first, const [0]));
      pages.begin(next.toString());
      expect(
        () => pages.received(next, Document(first, const [0])),
        throwsFormatException,
      );

      final large = BookChapterPages();
      final document = Document(first, List<int>.filled(1024 * 128, 0));
      for (
        var i = 0;
        i < BookChapterPages.maxBytes ~/ document.bytes.length;
        i++
      ) {
        large.received(first, document);
      }
      expect(() => large.received(first, document), throwsFormatException);
    },
  );

  test(
    'chapter limits include separators and stop before fetching page 129',
    () {
      final pages = BookChapterPages();
      for (int i = 1; i <= 128; i++) {
        expect(pages.begin('page$i'), i);
      }
      expect(() => pages.begin('page129'), throwsFormatException);
      pages.append('a' * (BookChapterPages.maxLength - 3));
      pages.append('b');
      expect(pages.text.length, BookChapterPages.maxLength);
      expect(() => pages.append('c'), throwsFormatException);
      expect(
        bookDownloadFailureReason(
          const FormatException('https://private.example/'),
        ),
        isNot(contains('private')),
      );
    },
  );
}

void _chapterBudgetTests() {
  for (final legado in [false, true]) {
    test(
      'complete single-page text and reject overflows, legado=$legado',
      () async {
        await _withFixture((f) async {
          final source = legado
              ? _readingSource('chapter-pages.example')
              : _pagedHtmlSource();
          await f.install(source);
          final book = _readingBook(source);
          for (final size in [
            249999,
            250000,
            250001,
            500000,
            500001,
            4100,
            5001,
          ]) {
            final chapter = BookChapter(
              '$size',
              source.endpoint.resolve('/$size'),
            );
            final pieces = size < 10000
                ? [...List.filled(size - 1, '甲'), '结尾']
                : ['甲' * (size - 2) + '结尾'];
            f.pages['/$size'] = pieces
                .map((part) => '<p class="body">$part</p>')
                .join();
            final task = f.services.bookDownloads.start(book, [
              chapter,
            ], const BookDownloadPlan(1, 1, false, retryCount: 0));
            await task.done;
            final saved = await f.repo.store.provenText(book, chapter);
            if (size == 500001 || size == 5001) {
              expect(saved, isNull);
              expect(task.failedChapters, contains(chapter.id));
            } else {
              expect(
                saved?.body.length,
                pieces.join('\n\n').length,
                reason: '$size ${task.failedChapters}',
              );
              expect(saved?.body, endsWith('结尾'));
            }
          }
        });
      },
    );
  }
  for (final count in [12, 13, 15, 128, 129]) {
    test('Legado retains the entire $count page index or rejects it', () async {
      await _withFixture((f) async {
        final source = _readingSource('chapter-pages.example');
        await f.install(source);
        final book = _readingBook(source);
        final path = '/${'chapter-' * 6}';
        final chapter = BookChapter('正文', source.endpoint.resolve('${path}1'));
        final links = [
          for (var i = 1; i <= count; i++)
            '<a class="next" href="$path$i">$i</a>',
        ].join();
        for (var i = 1; i <= count; i++) {
          f.pages['$path$i'] = '<p class="body">第$i页</p>$links';
        }
        final task = f.services.bookDownloads.start(book, [
          chapter,
        ], const BookDownloadPlan(1, 1, false, retryCount: 0));
        await task.done;
        final saved = await f.repo.store.provenText(book, chapter);
        if (count > BookChapterPages.maxPages) {
          expect(saved, isNull);
          expect(task.failedChapters, contains(chapter.id));
        } else {
          expect(f.requests, hasLength(count));
          expect(saved?.body, endsWith('第$count页'));
        }
      });
    });
  }
}

void _lastChapterTests() {
  for (final saved in [false, true]) {
    test(
      'Legado last chapter stops at the first chapter after its own second page (saved: $saved)',
      () async {
        await _withFixture((f) async {
          final source = _readingSource('chapter-pages.example');
          await f.install(source);
          final book = _readingBook(source);
          final token = CancellationToken();
          f.pages['/book/1'] =
              '<a class="chapter" href="/first">第一章</a>'
              '<a class="chapter" href="/end">最终章</a>';
          f.pages['/end'] =
              '<p class="body">终章上</p>'
              '<a class="next" href="/end/2">下一页</a>';
          f.pages['/end/2'] =
              '<p class="body">终章下</p>'
              '<a class="next" href="/first">下一页</a>';
          f.pages['/first'] = '<p class="body">不应混入的首章</p>';
          if (saved) {
            final last = BookChapter('最终章', book.uri.resolve('/end'));
            final first = BookChapter(
              '第一章',
              book.uri.resolve('/first'),
              nextChapterId: last.id,
            );
            await f.repo.store.saveBook(
              book,
              chapters: [first, last],
              favorite: true,
              completeCatalog: true,
            );
          }
          final chapters = await f.repo.chapters(book, token);
          expect(chapters, hasLength(2));
          await f.repo.download(book, chapters.last, token);
          final offline = await f.repo.offlineText(book, chapters.last, token);
          expect(
            offline.body,
            '终章上\n\n终章下',
            reason: f.requests.map((r) => r.$2.path).join(' '),
          );
          expect(f.requests.map((r) => r.$2.path), [
            if (!saved) '/book/1',
            '/end',
            '/end/2',
          ]);
          expect(chapters.last.nextChapterId, chapters.first.id);
          expect(
            chapters.last.id,
            BookChapter('最终章', book.uri.resolve('/end')).id,
          );
        });
      },
    );
  }
}

void _chapterCycleTests(String name, BookSource Function() sourceForTest) {
  test(
    '$name cycle and exhausted retries never save truncated chapters',
    () async {
      await _withFixture((f) async {
        final source = sourceForTest();
        await f.install(source);
        final book = _readingBook(source);
        final chapters = [
          for (int i = 1; i <= 2; i++)
            BookChapter('第$i章', source.endpoint.resolve('/chapter/$i')),
        ];
        for (var i = 1; i <= 2; i++) {
          f.pages['/chapter/$i'] =
              '<p class="body">正文</p><a class="next" href="/more/$i">下一页</a>';
        }
        f.pages['/more/1'] =
            '<p class="body">下文</p><a class="next" href="/chapter/1">下一页</a>';
        f.failures['/more/2'] = [503, 503];
        final task = f.services.bookDownloads.start(
          book,
          chapters,
          const BookDownloadPlan(1, 2, false, retryCount: 1),
        );
        await task.done;
        expect(task.failedChapters[chapters.first.id], BookChapterPages.loop);
        expect(task.failedChapters, hasLength(2));
        expect(f.requests, hasLength(5));
        for (final chapter in chapters) {
          expect(await f.repo.store.provenText(book, chapter), isNull);
        }
        final raw =
            await f.repo.store.read('books_download_failures:${book.id}')
                as Map;
        expect(
          bookDownloadFailureReason(raw[chapters.first.id]),
          BookChapterPages.loop,
        );
      });
    },
  );
}
