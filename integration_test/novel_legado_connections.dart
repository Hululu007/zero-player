part of 'novel_legado_native_test.dart';

void _scriptConnections() {
  testWidgets(
    'reviewed response helpers follow search redirects once and preserve page and directory order',
    (_) async {
      const origin = 'https://catalogue.fixture.example';
      final temp = await VerifiedTempDirectory.create('legado-connection-');
      final token = CancellationToken();
      final visits = <String>[];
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
                final source = parseBookSourceRecord({
                  'bookSourceName': '分页目录示例',
                  'bookSourceUrl': origin,
                  'searchUrl': r'''@js:
                if (page === 1) {
                  var h = java.head('/jump',{});
                  if (h.statusCode() !== 302 || h.body() !== '' ||
                    h.header('Set-Cookie') !== null || h.header('x-private') !== null ||
                    h.header("Location") !== baseUrl.replace(/\/$/,'')+'/find?p=1') throw Error();
                  var g = java.get('/jump',{});
                  if (g.statusCode() !== 302 || g.headers().get('location') !== h.header('Location')) throw Error();
                  var response = java.connect('/jump');
                  if (!response.isSuccessful() || response.raw().code() !== 200 ||
                    !response.contentType().includes('html') || !response.body().includes('春秋')) throw Error();
                  var url = String(response.raw().request().url());
                  java.put("surl",url);
                  source.setVariable("共享作者");
                  url;
                } else {
                  java.get('surl') ? java.get('surl').replace('p=1','p='+page) : '/empty';
                }''',
                  'ruleSearch': {
                    'bookList': 'li',
                    'name': 'a@text',
                    'bookUrl': 'a@href',
                    'author': '@js:source.getVariable()',
                  },
                  'ruleBookInfo': {
                    'name': 'h1@text@js:book.setReverseToc(true); result',
                    'tocUrl':
                        '@js:book.getReverseToc() ? java.head("/index",{}).header("Location") : "/wrong"',
                  },
                  'ruleToc': {
                    'chapterList': 'li a',
                    'chapterName': 'text',
                    'chapterUrl': 'href',
                    'nextTocUrl': '#more@href',
                  },
                  'ruleContent': {
                    'content': 'p@text@js:result + source.getVariable()',
                    'nextContentUrl': 'a@href',
                  },
                });
                expect(source.needsScriptReview, isTrue);
                await repo.importSources([source]);
                Future<BookSourceEntry> entry() async =>
                    (await repo.sourceEntry(BookKind.text, source.id))!;
                final errors = <String>[];
                Future<List<Book>> search(String key, int page) async =>
                    (await repo.find(
                      BookKind.text,
                      key,
                      token,
                      sourceId: source.id,
                      searchPages: {source.id: page},
                      onSourceFailure: (_, e) => errors.add('$e'),
                    )).books;
                await repo.setSourcesEnabled(BookKind.text, {source.id}, true);
                expect(await search('春秋', 1), isEmpty);
                expect(visits, isEmpty);
                await repo.setSourcesEnabled(BookKind.text, {source.id}, false);
                await repo.setSourcesEnabled(
                  BookKind.text,
                  {source.id},
                  true,
                  reviewed: [await entry()],
                );
                expect((await entry()).rulesReviewed, isTrue);
                errors.clear();
                final hits = await search('春秋', 1);
                expect(hits, hasLength(1), reason: '$errors $visits');
                expect(hits.single.author, '共享作者');
                expect(
                  hits.single.variables,
                  isNot(contains('source.variable')),
                );
                expect(visits, [
                  'HEAD /jump',
                  'GET /jump',
                  'GET /jump',
                  'GET /find?p=1',
                ]);
                expect(await search('夏日', 2), isEmpty);
                expect(visits.last, 'GET /empty');
                final page = await search('春秋', 2);
                expect(page, hasLength(1), reason: '$errors $visits');
                expect(visits.last, 'GET /find?p=2');
                final book = page.single;
                expect(book.author, '共享作者');
                final chapters = await repo.chapters(book, token);
                expect(chapters.map((c) => c.title), [
                  '第一章',
                  '第二章',
                  '第三章',
                ], reason: visits.join(','));
                expect(chapters.first.nextChapterId, chapters[1].id);
                await repo.download(book, chapters.first, token);
                expect(
                  (await repo.offlineText(book, chapters.first, token)).body,
                  '正文共享作者',
                );
                expect(visits, contains('HEAD /index'));
                expect(visits, isNot(contains('GET /c2')));
                await repo.setSourcesEnabled(BookKind.text, {source.id}, false);
                await repo.setSourcesEnabled(BookKind.text, {source.id}, true);
                final before = visits.length;
                expect(await search('春秋', 1), isEmpty);
                expect(visits.length, before);
              } finally {
                await services.close();
              }
            },
            respond: (req) async {
              final res = req.response;
              visits.add('${req.method} ${req.uri}');
              res.headers.contentType = ContentType.html;
              switch (req.uri.path) {
                case '/jump':
                case '/index':
                  res.statusCode = 302;
                  res.headers.set(
                    'Location',
                    req.uri.path == '/jump' ? '/find?p=1' : '/toc',
                  );
                  res.headers.set('Set-Cookie', 'example=hidden');
                  res.headers.set('X-Private', 'hidden');
                case '/find':
                  res.write(
                    '<li><a href="/detail">春秋${req.uri.queryParameters['p']}</a></li>',
                  );
                case '/detail':
                  res.write('<h1>春秋</h1>');
                case '/toc':
                  res.write(
                    '<li><a href="/c3">第三章</a></li><li><a href="/c2">旧标题</a></li><a id="more" href="/more">下一页</a>',
                  );
                case '/more':
                  res.write(
                    '<li><a href="/c2">第二章</a></li><li><a href="/c1">第一章</a></li>',
                  );
                case '/c1':
                  res.write('<p>正文</p><a href="/c2">下一章</a>');
                case '/empty':
                  res.write('<div>无结果</div>');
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
