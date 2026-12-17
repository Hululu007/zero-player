part of 'novel_legado_native_test.dart';

void _legadoFiles() {
  testWidgets(
    'legacy text catalogs select download mirrors from their original rows',
    (_) async {
      final sources = <BookSource>[];
      if (Platform.isWindows) {
        _originalRule('www.zxcs.info', 'class.downfile');
        for (final row in _originalSources!) {
          if (row['ruleToc'] is! Map ||
              !(row['ruleToc'] as Map).toString().contains(
                RegExp('downfile|地址栏下载'),
              )) {
            continue;
          }
          final source = parseBookSourceRecord(row, stageSearchSites: true);
          if (source.legado!.fileIndex) sources.add(source);
        }
        expect(sources, hasLength(13));
      } else {
        sources.add(
          parseBookSourceRecord({
            'bookSourceUrl': 'https://www.iswsk.com',
            'bookSourceName': '下载列表',
            'searchUrl': '/search?q={{key}}',
            'ruleSearch': {
              'bookList': 'li',
              'name': 'a@text',
              'bookUrl': 'a@href',
            },
            'ruleBookInfo': {'tocUrl': 'class.col-xs-5 btn btn-info@href'},
            'ruleToc': {
              'chapterList': 'class.col-md-6 text-center@tag.a.0||',
              'chapterName': "{{'点击地址栏下载'}}",
              'chapterUrl': "{{'https://www.iswsk.com'}}{{@@href}}",
            },
            'ruleContent': {'content': ''},
          }),
        );
      }
      const rows =
          '''<div class="downfile col-md-6 text-center"><a href="/novel.txt">TXT下载</a></div>
      <div class="button"><a href="/novel.txt">文字</a></div>
      <div class="button"><a href="/other">返回首页</a></div>''';
      const link =
          '<div id="download"><a class="col-xs-5 btn btn-info" href="/list">下载小说</a></div>';
      for (final s in sources) {
        final book = Book(
          s.id,
          BookKind.text,
          '春秋',
          '甲',
          s.endpoint.resolve('/detail'),
        );
        Future<LegadoPage> parse(int page, String body) => runLegadoJob(
          LegadoJob(
            s,
            page == 1 ? book.uri : s.endpoint.resolve('/list'),
            LegadoOperation.downloads,
            page: page,
            book: book,
            input: body,
          ),
          CancellationToken(),
        );
        final landing = s.legado!.rules['toc']?.isNotEmpty == true;
        final first = await parse(1, landing ? link : rows);
        expect(first.separateToc, landing, reason: s.name);
        if (landing) expect(first.links.single, '/list');
        final files = landing ? await parse(2, rows) : first;
        expect(files.links.map((v) => s.endpoint.resolve(v).path), [
          '/novel.txt',
        ], reason: s.name);
      }
    },
  );

  for (final file in [false, true]) {
    testWidgets(
      'reviewed download script resolves a list, follows a helper and saves a ${file ? 'file-only' : 'chapter'} book',
      (_) async {
        const host = 'download.fixture.example';
        // Both common forms use the list result from getStringList. The
        // second form also declares the type of the extensionless target.
        final rule = file
            ? r'''text.进入小说下载地址@href
<js>
url=book.origin+result[0];
java.ajax(url);
</js>
text.TXT小说下载@href
##$##,{"type": "txt"}'''
            : '''text.TXT下载@href
<js>
java.ajax(result[0])
</js>
text.下载@href''';
        final sourceRow = {
          'bookSourceName': '春秋书库',
          'bookSourceType': file ? 3 : 0,
          'bookSourceUrl': 'https://$host/',
          'searchUrl': '/search?q={{key}}',
          'ruleSearch': {
            'bookList': 'li',
            'bookUrl': 'a@href',
            'name': 'a@text',
          },
          'ruleBookInfo': {
            'init': '#bookinfo',
            'name': 'h1@text',
            'downloadUrls': rule,
          },
          if (!file)
            'ruleToc': {
              'chapterList': 'li a',
              'chapterName': 'text',
              'chapterUrl': 'href',
            },
          if (!file) 'ruleContent': {'content': 'article@text'},
        };
        final temp = await VerifiedTempDirectory.create('legado-files-');
        final token = CancellationToken();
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
                  final source = (await repo.subscribe(
                    'https://$host/list',
                    token,
                  )).parsed.sources.single;
                  final entry = (await repo.sourceEntry(
                    BookKind.text,
                    source.id,
                  ))!;
                  expect(entry.enabled, isFalse);
                  expect(legadoReviewReasons(entry).join(), contains('TXT'));
                  await repo.setSourcesEnabled(
                    BookKind.text,
                    {source.id},
                    true,
                    reviewed: [entry],
                  );
                  final book = (await repo.find(
                    BookKind.text,
                    '春秋',
                    token,
                    sourceId: source.id,
                  )).books.single;
                  final catalog = await repo.chapters(book, token);
                  expect(catalog.map((c) => c.title), ['第一章', '第二章']);
                  expect(site.requests.map((u) => u.path), [
                    '/list',
                    '/search',
                    '/info',
                    if (file) ...['/select', '/body'],
                  ]);
                  expect(repo.canOfferDirectText(book), !file);
                  final task = services.bookDownloads.start(
                    book,
                    catalog,
                    BookDownloadPlan(
                      1,
                      2,
                      false,
                      fullBook: true,
                      preferDirect: !file,
                      retryCount: 0,
                    ),
                  );
                  await task.done;
                  expect(
                    task.status,
                    BookDownloadStatus.completed,
                    reason: task.error,
                  );
                  expect(task.savedChapterIds, hasLength(2));
                  final count = site.requests.length;
                  for (final part in catalog) {
                    final saved = await repo.offlineText(
                      book,
                      BookChapter.fromJson(part.toJson()),
                      token,
                    );
                    expect(saved.body, contains('整本文件${part.title}'));
                  }
                  expect(site.requests, hasLength(count));
                  expect(site.requests.skip(count - 3).map((u) => u.path), [
                    '/info',
                    '/select',
                    file ? '/body' : '/book.txt',
                  ]);
                } finally {
                  await services.close();
                }
              },
              host: host,
              respond: (req) async {
                final res = req.response;
                res.headers.contentType = ContentType.html;
                switch (req.uri.path) {
                  case '/list':
                    res.headers.contentType = ContentType.json;
                    res.write(jsonEncode([sourceRow]));
                  case '/search':
                    res.write('<li><a href="/info">春秋</a></li>');
                  case '/info':
                    res.write(
                      '<div id="bookinfo"><h1>春秋</h1><a href="/select">${file ? '进入小说下载地址' : 'TXT下载'}</a></div>'
                      '<li><a href="/1">第一章</a></li><li><a href="/2">第二章</a></li>',
                    );
                  case '/select':
                    res.write(
                      file
                          ? '<a href="/body">TXT小说下载</a>'
                          : '<a href="/book.txt">下载</a>',
                    );
                  case '/body':
                  case '/book.txt':
                    res.headers.contentType = ContentType.binary;
                    res.add(utf8.encode('第一章\n整本文件第一章\n第二章\n整本文件第二章'));
                  default:
                    res.statusCode = 404;
                }
                await res.close();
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
}
