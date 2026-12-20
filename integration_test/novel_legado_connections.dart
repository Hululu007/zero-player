part of 'novel_legado_native_test.dart';

void _scriptRate() {
  testWidgets('only approved text scripts pace the current source', (_) async {
    await HttpOverrides.runWithHttpOverrides(
      () => withPublicationCatalogue(
        (site) async {
          final source = parseBookSourceRecord({
            'bookSourceName': '调频测试',
            'bookSourceUrl': 'https://catalogue.fixture.example',
            'concurrentRate': '10/1000',
            'searchUrl': '/find?q={{key}}',
            'ruleSearch': {
              'bookList': 'li',
              'name': 'a@text',
              'bookUrl': 'a@href',
            },
            'ruleContent': {
              'content':
                  "p@text@js:source.putConcurrent(20000);source.putConcurrent('1/30000');source.putConcurrent('0');result",
            },
          });
          expect(source.needsScriptReview, isTrue);
          final http = MediaHttpClient();
          try {
            for (final approved in [false, true]) {
              final network = DocumentClient(http);
              final token = CancellationToken();
              final client = LegadoBookClient(
                network,
                allowPage: (s, u) => approved,
              );
              final chapter = BookChapter(
                '第一章',
                source.endpoint.resolve('/chapter'),
              );
              expect(await client.text(source, chapter, token), contains('春天'));
              final wait = waitForLegadoCapacity(network, source, token);
              expect(wait != null, approved);
              if (wait != null) {
                final check = expectLater(
                  wait,
                  throwsA(isA<RequestCancelled>()),
                );
                token.cancel();
                await check;
              }
            }
          } finally {
            http.close();
          }
        },
        respond: (request) async {
          request.response.headers.contentType = ContentType.html;
          request.response.write('<p>春天</p>');
          await request.response.close();
        },
      ),
      _LocalNetwork(),
    );
  });
}

void _scriptConnections() {
  _scriptRate();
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
                  java.get('surl') && java.get('listed')==='1' && !java.get('privateRow') ? java.get('surl').replace('p=1','p='+page) : '/empty';
                }''',
                  'ruleSearch': {
                    'bookList': 'li<js>java.put("listed",page);result</js>',
                    'name': 'a@text@js:java.put("privateRow",result);result',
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
                    'content': '''p@text@js:
                       var urls = ['/aux/3','/aux/1','/aux/4','/aux/1','/aux/2'];
                       const suffix='?t='+new Date().getTime()+'&r='+Math.random();
                       var pages = java.ajaxAll(urls.map(url=>url+suffix));
                       result + source.getVariable() + pages.map(x=>x.code() === 200 ? x.body() : '').join('')''',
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
                expect(hits.single.variables['listed'], '1');
                expect(hits.single.variables['privateRow'], '春秋1');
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
                  '正文共享作者31412',
                );
                expect(
                  visits.where((v) => v.startsWith('GET /aux/')),
                  hasLength(4),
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
                case '/aux/1':
                case '/aux/2':
                case '/aux/3':
                case '/aux/4':
                  if (req.uri.path == '/aux/3') {
                    await Future<void>.delayed(
                      const Duration(milliseconds: 20),
                    );
                  }
                  res.write(req.uri.pathSegments.last);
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

  testWidgets(
    'approved GBK search submits once and reuses the resulting search ID',
    (_) async {
      const origin = 'https://catalogue.fixture.example';
      final temp = await VerifiedTempDirectory.create('legado-form-result-');
      final token = CancellationToken();
      final actions = <String>[];
      final forms = <String>[];
      var location = '/result?searchid=71';
      var code = 302;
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
                  'bookSourceName': '书名查询',
                  'bookSourceUrl': origin,
                  'searchUrl': r'''@js:(()=>{
                if(page>1) return java.get('surl')+'&page='+(page-1);
                let address = source.getKey().replace(/\/$/,'')+'/search/index.php,'+JSON.stringify({
                  "body":"keyboard="+key+"&show=title",
                  "charset":"GBK","method":"POST"
                });
                return java.put("surl",String(java.connect(address).raw().request().url()));
              })()''',
                  'ruleSearch': {
                    'bookList': 'li',
                    'name': 'a@text',
                    'bookUrl': 'a@href',
                  },
                  'ruleContent': {'content': 'p@text'},
                });
                expect(source.needsSearchReview, isTrue);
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
                Future<List<Book>> find(int page) async => (await repo.find(
                  BookKind.text,
                  '剑来',
                  token,
                  sourceId: source.id,
                  searchPages: {source.id: page},
                  onSourceFailure: (_, e) => errors.add('$e'),
                )).books;
                final first = await find(1);
                expect(first, hasLength(1), reason: '$errors $actions');
                expect(first.single.uri.path, '/book1');
                expect((await find(2)).single.uri.path, '/book2');
                expect(forms, ['keyboard=%BD%A3%C0%B4&show=title']);
                expect(actions, [
                  'POST /search/index.php',
                  'GET /result?searchid=71',
                  'GET /result?searchid=71&page=1',
                ]);
                for (final bad in [
                  (302, 'https://unreviewed.example/search'),
                  (302, '/private?token=secret'),
                  (303, 'http://catalogue.fixture.example/result'),
                  (307, '/replay'),
                  (308, '/replay'),
                ]) {
                  (code, location) = bad;
                  actions.clear();
                  expect(await find(1), isEmpty, reason: location);
                  expect(actions, ['POST /search/index.php']);
                }
              } finally {
                await services.close();
              }
            },
            respond: (req) async {
              final res = req.response;
              actions.add('${req.method} ${req.uri}');
              if (req.uri.path == '/search/index.php') {
                forms.add(await utf8.decoder.bind(req).join());
                res.statusCode = code;
                res.headers.set('Location', location);
              } else if (req.uri.path == '/result') {
                res.headers.contentType = ContentType.html;
                final page = req.uri.queryParameters.containsKey('page')
                    ? 2
                    : 1;
                res.write('<li><a href="/book$page">剑来$page</a></li>');
              } else {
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
