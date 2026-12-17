part of 'novel_legado_native_test.dart';

final _batchSubscription = Uri.parse(
  'https://catalogue.fixture.example/sources.json',
);

const _batchRule = r'''<js>
const data = JSON.parse(java.ajax('/bulk?from='+chapters.get(0).index+'&count='+chapters.size()));
</js><js>
if(java.cacheContent({index:0},'错误章节') || java.cacheContent(0,'不应按下标匹配') ||
   java.cacheContent('/outside','未选章节')) throw Error('unexpected target');
for (let i=result.length-1; i>=0; --i) {
  const item=result.get(i);
  if (item.index===3) continue;
  const key = i%2===0 ? item : item.getAbsoluteURL();
  const body = '<p>'+item.title+'</p><p>'+data[i]+'</p>';
  if (!java.cacheContent(key,body)) throw Error('not saved');
}
</js>''';

BookSource _batchSource([String code = _batchRule]) => parseBookSourceRecord({
  'bookSourceName': '批量正文示例',
  'bookSourceUrl': 'https://catalogue.fixture.example',
  'searchUrl': '/search?q={{key}}',
  'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
  'ruleToc': {
    'chapterList': '-li',
    'chapterName': 'a@text',
    'chapterUrl': 'a@href',
    'formatJs': '''(++gInt)+' '+title''',
  },
  'ruleContent': {
    'content': 'p@text',
    'contentBatch': code,
    'replaceRegex': r'##^{{book.durChapterTitle}}\s+',
  },
});

Future<void> _withBatchSite(
  Future<void> Function(
    AppServices,
    BookSource,
    Book,
    PublicationCatalogueFixture,
  )
  use, {
  Future<void> Function()? beforeResponse,
  BookSource? volumeSource,
  int? filtered,
  bool throttle = false,
}) async {
  final temp = await VerifiedTempDirectory.create('legado-batch-');
  try {
    await HttpOverrides.runWithHttpOverrides(
      () => withPublicationCatalogue(
        (site) async {
          final services = AppServices.scoped(
            temp.directory,
            AppDatabase.memory(),
          );
          try {
            await services.settings.load();
            await services.supervision.load();
            final repo = services.books;
            final token = CancellationToken();
            final source = volumeSource ?? _batchSource();
            expect(source.hasLegadoBatch, isTrue);
            expect(
              (await repo.importSources([
                source,
              ], subscription: _batchSubscription)).added,
              1,
            );
            final entry = (await repo.sources(
              BookKind.text,
            )).singleWhere((e) => e.source.id == source.id);
            expect(entry.rulesReviewed, isFalse);
            await repo.setSourcesEnabled(
              BookKind.text,
              {source.id},
              true,
              reviewed: [entry],
            );
            final found = await repo.find(
              BookKind.text,
              '书名',
              token,
              sourceId: source.id,
            );
            final book = found.books.single;
            expect(repo.legadoBatchSize(book), 16);
            await use(services, source, book, site);
          } finally {
            await services.close();
          }
        },
        respond: (request) async {
          final response = request.response;
          final uri = request.uri;
          response.headers.contentType = ContentType.html;
          if (uri.path == '/search') {
            response.write('<li><a href="/book">书名</a></li>');
          } else if (volumeSource != null && uri.path == '/book') {
            response.write(
              '<div class="dir"><h2>甲</h2><a href="/part/1">一</a>'
              '<a href="/part/2" data-time="昨天">二</a></div><a class="next" href="/more">后页</a>',
            );
          } else if (volumeSource != null && uri.path == '/more') {
            response.write(
              '<div class="dir"><a href="/part/2" data-time="昨天">二新</a>'
              '<h2>乙</h2><a href="/part/3" data-time="今天" data-price="2">三</a></div>',
            );
          } else if (uri.path == '/book') {
            response.write(
              [
                for (var i = 18; i >= 0; i--)
                  '<li><a href="/part/$i">章节$i</a></li>',
              ].join(),
            );
          } else if (uri.path == '/bulk') {
            await beforeResponse?.call();
            if (throttle) {
              response.statusCode = HttpStatus.tooManyRequests;
              response.headers.set(HttpHeaders.retryAfterHeader, '60');
              await response.close();
              return;
            }
            final first = int.parse(uri.queryParameters['from']!);
            final count = int.parse(uri.queryParameters['count']!);
            response.headers.contentType = ContentType.json;
            response.write(
              jsonEncode([
                for (var i = first; i < first + count; i++)
                  i == filtered ? '普通上下文中提到色情一词' : '合并正文$i',
              ]),
            );
          } else if (uri.path.startsWith('/part/')) {
            response.write('<p>单章正文${uri.pathSegments.last}</p>');
          } else {
            response.statusCode = 404;
          }
          await response.close();
        },
      ),
      _LocalNetwork(),
    );
  } finally {
    await temp.delete();
  }
}

void _batchDownloads() {
  _volumeDownloads();
  testWidgets(
    'server throttling pauses a batch without a burst of chapter retries',
    (_) async {
      await _withBatchSite((services, source, book, site) async {
        final chapters = await services.books.chapters(
          book,
          CancellationToken(),
        );
        final task = services.bookDownloads.start(
          book,
          chapters,
          const BookDownloadPlan(1, 5, false),
        );
        await task.done;
        expect(task.status, BookDownloadStatus.paused, reason: task.error);
        expect(task.error, contains('429'));
        expect(task.savedChapterIds, isEmpty);
        expect(site.requests.where((u) => u.path == '/bulk'), hasLength(1));
        expect(
          site.requests.where((u) => u.path.startsWith('/part/')),
          isEmpty,
        );
      }, throttle: true);
    },
  );

  testWidgets(
    'disabling a batch source during its response revokes every pending chapter',
    (_) async {
      final entered = Completer<void>(), release = Completer<void>();
      await _withBatchSite(
        (services, source, book, site) async {
          final repo = services.books;
          final chapters = await repo.chapters(book, CancellationToken());
          final task = services.bookDownloads.start(
            book,
            chapters,
            const BookDownloadPlan(1, 5, false),
          );
          try {
            await Future.any([
              entered.future,
              task.done,
            ]).timeout(const Duration(seconds: 12));
            expect(entered.isCompleted, isTrue, reason: task.error);
            await repo.setSourcesEnabled(BookKind.text, {source.id}, false);
          } finally {
            release.complete();
          }
          await task.done;
          expect(task.status, BookDownloadStatus.paused, reason: task.error);
          expect(task.savedChapterIds, isEmpty);
          expect(
            site.requests.where((u) => u.path.startsWith('/part/')),
            isEmpty,
          );
          expect(
            (await repo.sourceEntry(BookKind.text, source.id))!.rulesReviewed,
            isFalse,
          );
        },
        beforeResponse: () {
          if (!entered.isCompleted) entered.complete();
          return release.future;
        },
      );
    },
  );

  testWidgets(
    'full download saves only selected chapters, retries missing entries and reuses offline contents',
    (_) async {
      await _withBatchSite((services, source, book, site) async {
        final repo = services.books;
        final token = CancellationToken();
        final chapters = await repo.chapters(book, token);
        expect(chapters.first.title, '1 章节0');
        expect(chapters.last.index, 18);
        final downloads = services.bookDownloads;
        const full = BookDownloadPlan(
          1,
          19,
          false,
          fullBook: true,
          retryCount: 0,
        );
        final task = downloads.start(book, chapters, full);
        await task.done;
        expect(task.status, BookDownloadStatus.completed, reason: task.error);
        expect(task.finished, 19);
        expect(task.savedChapterIds, hasLength(19));
        final bulk = site.requests.where((u) => u.path == '/bulk');
        expect(bulk.map((u) => u.query), [
          'from=0&count=16',
          'from=16&count=3',
        ]);
        expect(
          site.requests
              .where((u) => u.path.startsWith('/part/'))
              .map((u) => u.path),
          ['/part/3'],
        );
        for (final (i, chapter) in chapters.indexed) {
          final restored = BookChapter.fromJson(chapter.toJson());
          expect(
            (await repo.offlineText(book, restored, token)).body,
            i == 3 ? '单章正文3' : '合并正文$i',
          );
        }
        final resume = downloads.start(book, chapters, full);
        await resume.done;
        expect(resume.status, BookDownloadStatus.completed);
        expect(bulk, hasLength(2));
        final updated = _batchSource(
          'java.cacheContent(chapters.first(),"changed")',
        );
        expect(
          (await repo.importSources([
            updated,
          ], subscription: _batchSubscription)).updated,
          1,
        );
        final changed = await repo.sourceEntry(BookKind.text, source.id);
        expect(changed?.enabled, isFalse);
        expect(changed?.rulesReviewed, isFalse);
      });
    },
  );

  testWidgets(
    'batch filtering isolates blocked chapters and ordinary enablement cannot authorize the script',
    (_) async {
      await _withBatchSite((services, source, book, site) async {
        final repo = services.books;
        final token = CancellationToken();
        final chapters = await repo.chapters(book, token);
        final downloads = services.bookDownloads;
        final task = downloads.start(
          book,
          chapters,
          const BookDownloadPlan(5, 8, false, retryCount: 0),
        );
        await task.done;
        expect(task.status, BookDownloadStatus.partial, reason: task.error);
        expect(task.blockedChapters.keys, [chapters[5].id]);
        expect(task.finished, 4);
        expect(task.savedChapterIds, hasLength(3));
        expect(
          site.requests.where((u) => u.path.startsWith('/part/')),
          isEmpty,
        );
        expect(
          site.requests.where((u) => u.path == '/bulk').single.query,
          'from=4&count=4',
        );
        await repo.setSourcesEnabled(BookKind.text, {source.id}, false);
        await repo.saveSource(source, {'enabled': true});
        await repo.sources(BookKind.text);
        expect(repo.legadoBatchSize(book), 0);
        final normal = downloads.start(
          book,
          chapters,
          const BookDownloadPlan(1, 2, false, retryCount: 0),
        );
        await normal.done;
        expect(
          normal.status,
          BookDownloadStatus.completed,
          reason: normal.error,
        );
        expect(site.requests.where((u) => u.path == '/bulk'), hasLength(1));
        expect(
          (await repo.offlineText(book, chapters.first, token)).body,
          '单章正文0',
        );
      }, filtered: 5);
    },
  );

  testWidgets('pausing an in-flight batch cannot write a late response', (
    _,
  ) async {
    final entered = Completer<void>(), release = Completer<void>();
    await _withBatchSite(
      (services, source, book, site) async {
        final token = CancellationToken();
        final chapters = await services.books.chapters(book, token);
        final task = services.bookDownloads.start(
          book,
          chapters,
          const BookDownloadPlan(1, 2, false, retryCount: 0),
        );
        try {
          await Future.any([
            entered.future,
            task.done,
          ]).timeout(const Duration(seconds: 12));
          expect(entered.isCompleted, isTrue, reason: task.error);
          task.pause();
        } finally {
          release.complete();
        }
        await task.done;
        expect(task.status, BookDownloadStatus.paused);
        expect(task.savedChapterIds, isEmpty);
        expect(
          (await services.books.offlineText(book, chapters.first, token)).body,
          isNull,
        );
        expect(
          site.requests.where((u) => u.path.startsWith('/part/')),
          isEmpty,
        );
      },
      beforeResponse: () {
        if (!entered.isCompleted) entered.complete();
        return release.future;
      },
    );
  });
}

void _volumeDownloads() {
  for (final reverse in [false, true]) {
    testWidgets(
      'formatted volumes count for script indexes but not the download queue (reverse=$reverse)',
      (_) async {
        final source = parseBookSourceRecord({
          'bookSourceName': '分卷批量示例',
          'bookSourceUrl': 'https://catalogue.fixture.example',
          'searchUrl': '/search?q={{key}}',
          'ruleSearch': {
            'bookList': 'li',
            'name': 'a@text',
            'bookUrl': 'a@href',
          },
          'ruleToc': {
            'chapterList': '${reverse ? '-' : ''}.dir@children',
            'chapterName': 'text',
            'chapterUrl': 'href',
            'isVolume': r'''@js:chapter.getUrl()==='' ? title : 'not' ''',
            'updateTime': 'data-time',
            'isVip': 'data-price',
            'isPay':
                r'''@js:!chapter.isVolume && chapter.isVip && chapter.getTag()==="今天"''',
            'nextTocUrl': 'a.next@href',
            'formatJs': r'''
              if (chapter.isVolume) {
                chapter.getUrl()===title+(title==='甲'?0:1)
                  ? title+'卷'+index : '卷号错误'
              } else {
                (++gInt)+'-'+chapter.getIndex()+'-'+chapter.getTitle()
              }
            ''',
          },
          'ruleContent': {
            'content': 'p@text',
            'contentBatch': r'''
              for (const row of chapters) {
                if (row.isVolume) throw Error("unexpected heading");
                if (row.getTag()==='昨天') continue;
                java.cacheContent(row, '<p>批量'+row.getIndex()+'-'+row.isPay+'</p>');
              }
            ''',
          },
        });
        await _withBatchSite((services, source, book, site) async {
          final repo = services.books;
          final token = CancellationToken();
          final chapters = await repo.chapters(book, token);
          expect(chapters.map((c) => c.index), reverse ? [0, 2, 3] : [1, 2, 4]);
          expect(
            chapters.map((c) => c.title),
            reverse
                ? ['1-0-三', '2-2-二', '3-3-一']
                : ['1-1-一', '2-2-二新', '3-4-三'],
          );
          expect(
            chapters.map((c) => c.volume),
            reverse ? ['乙卷2', '甲卷5', '甲卷5'] : ['甲卷1', '甲卷1', '乙卷4'],
          );
          final paid = chapters.singleWhere((c) => c.uri.path == '/part/3');
          expect(paid.isPaid && paid.isVip, isTrue);
          final task = services.bookDownloads.start(
            book,
            chapters,
            const BookDownloadPlan(1, 3, false, fullBook: true, retryCount: 0),
          );
          await task.done;
          expect(task.status, BookDownloadStatus.completed, reason: task.error);
          expect(
            task.savedChapterIds,
            unorderedEquals(chapters.map((c) => c.id)),
          );
          final requests = site.requests.length;
          expect(
            site.requests
                .where((u) => u.path.startsWith('/part/'))
                .map((u) => u.path),
            ['/part/2'],
          );
          expect(
            site.requests.where(
              (u) =>
                  u.path != '/search' &&
                  u.path != '/book' &&
                  u.path != '/more' &&
                  u.path != '/part/2',
            ),
            isEmpty,
          );
          for (final item in chapters) {
            final saved = BookChapter.fromJson(item.toJson());
            expect(
              (await repo.offlineText(book, saved, token)).body,
              item.uri.path == '/part/2'
                  ? '单章正文2'
                  : '批量${item.index}-${item.isPaid}',
            );
          }
          expect(site.requests, hasLength(requests));
        }, volumeSource: source);
      },
    );
  }
}
