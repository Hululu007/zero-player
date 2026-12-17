part of 'novel_legado_native_test.dart';

void _legadoSelectors() {
  testWidgets(
    'a recursive JSON catalog with per-chapter scripts keeps the first and last URL',
    (_) async {
      const host = 'catalog.fixture.example';
      final s = parseBookSourceRecord({
        'bookSourceName': '分卷',
        'bookSourceUrl': 'https://$host',
        'ruleToc': {
          'chapterList': r'$..[?(@.hasContent)]',
          'chapterName': r'$.name',
          'chapterUrl': r'''$.id@js:
          if(globalThis.previousId)throw Error('row state leaked');
          globalThis.previousId=result;
          baseUrl.replace(/index.html/,result)+'.html';''',
        },
        'ruleContent': {'content': r'$.data.content'},
      });
      final input = jsonEncode({
        'volumes': [
          for (var i = 0; i < 3; i++)
            {
              'list': [
                {'name': '卷$i'},
                for (var k = 1; k <= 200; k++)
                  {
                    'name': '第${i * 200 + k}章',
                    'id': i * 200 + k,
                    'hasContent': 1,
                  },
              ],
            },
        ],
      });
      final timer = Stopwatch()..start();
      final page = await runLegadoJob(
        LegadoJob(
          s,
          Uri.https(host, '/index.html'),
          LegadoOperation.toc,
          input: input,
        ),
        CancellationToken(),
      );
      debugPrint('600 scripted links in ${timer.elapsedMilliseconds} ms');
      expect(page.chapters, hasLength(600));
      for (final (index, item) in page.chapters.indexed) {
        expect(item.uri.path, '/${index + 1}.html');
        expect(item.title, '第${index + 1}章');
      }
    },
  );
  testWidgets(
    'JSON search, unquoted Open Graph and XPath full book survive offline reload',
    (_) async {
      const host = 'www.wzxywj.com';
      final source = parseBookSourceRecord(
        Platform.isWindows
            ? _originalRule(host, 'following-sibling::dd/a')
            : {
                'bookSourceName': '章节索引',
                'bookSourceUrl': 'https://$host',
                'searchUrl': '/api/search?q={{key}}',
                'ruleSearch': {
                  'bookList': r'$..search[*]',
                  'name': r'$.book_name',
                  'bookUrl': r'{{$.book_list_url}}',
                },
                'ruleBookInfo': {
                  'author': '[property=og:novel:author]@content',
                  'intro': '[property=og:description]@content',
                },
                'ruleToc': {
                  'chapterList':
                      '//*[@class="book"]//dt[2]/following-sibling::dd/a',
                  'chapterName': 'text',
                  'chapterUrl': 'href',
                },
                'ruleContent': {'content': 'id.content@p@html'},
              },
        stageSearchSites: true,
      );
      final temp = await VerifiedTempDirectory.create('legado-selectors-');
      final token = CancellationToken();
      try {
        await HttpOverrides.runWithHttpOverrides(
          () => withPublicationCatalogue(
            (site) async {
              final app = AppServices.scoped(
                temp.directory,
                AppDatabase.memory(),
              );
              try {
                await app.settings.load();
                await app.supervision.load();
                final repo = app.books;
                await repo.importSources([source]);
                final entry = (await repo.sourceEntry(
                  BookKind.text,
                  source.id,
                ))!;
                await repo.setSourcesEnabled(
                  BookKind.text,
                  {source.id},
                  true,
                  reviewed: [entry],
                );
                final errors = <String>[];
                final hits = await repo.find(
                  BookKind.text,
                  '春秋',
                  token,
                  sourceId: source.id,
                  onSourceFailure: (_, e) => errors.add(e.toString()),
                );
                expect(hits.books, hasLength(1), reason: errors.join(', '));
                final book = await repo.details(hits.books.single, token);
                expect(book.description, '故事简介');
                final chapters = await repo.chapters(book, token);
                expect(chapters.map((c) => c.title), ['第一章', '第二章']);
                expect(chapters.map((c) => c.uri.path), ['/first', '/second']);
                final task = app.bookDownloads.start(
                  book,
                  chapters,
                  const BookDownloadPlan(
                    1,
                    2,
                    false,
                    fullBook: true,
                    retryCount: 0,
                  ),
                );
                await task.done;
                expect(
                  task.status,
                  BookDownloadStatus.completed,
                  reason: task.error,
                );
                expect(
                  task.savedChapterIds,
                  containsAll(chapters.map((c) => c.id)),
                );
                final count = site.requests.length;
                for (final item in chapters) {
                  final part = BookChapter.fromJson(item.toJson());
                  final body = await repo.offlineText(
                    Book.fromJson(book.toJson()),
                    part,
                    token,
                  );
                  expect(body.body, '${item.title}正文\n\n末段');
                }
                expect(site.requests, hasLength(count));
                expect(
                  site.requests.where((u) => u.path == '/latest'),
                  isEmpty,
                );
              } finally {
                await app.close();
              }
            },
            host: host,
            respond: (req) async {
              final path = req.uri.path;
              req.response.headers.contentType = path == '/api/search'
                  ? ContentType.json
                  : ContentType.html;
              req.response.write(switch (path) {
                '/api/search' => jsonEncode({
                  'data': {
                    'search': [
                      {
                        'book_name': '春秋',
                        'author': '甲',
                        'book_list_url': '/book',
                      },
                    ],
                  },
                }),
                '/book' =>
                  '''<meta property="og:novel:book_name" content="春秋">
          <meta property="og:novel:author" content="甲">
          <meta property="og:description" content="故事简介">
          <div class="book"><dl><dt>最新</dt><dd><a href="/latest">第二章</a></dd>
          <dt>全部</dt><dd><a href="/first">第一章</a></dd><dd><a href="/second">第二章</a></dd></dl></div>''',
                '/first' || '/second' =>
                  '<article id="content"><p>${path == '/first' ? '第一章' : '第二章'}正文</p><p>末段</p></article>',
                _ => '',
              });
              await req.response.close();
            },
          ),
          _LocalNetwork(),
        );
      } finally {
        await temp.delete();
      }
    },
  );
}
