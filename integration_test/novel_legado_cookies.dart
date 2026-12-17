part of 'novel_legado_native_test.dart';

void _legadoCookies() {
  testWidgets(
    'reviewed temporary cookies link search, redirect, POST, TOC and offline download',
    (_) async {
      final temp = await VerifiedTempDirectory.create('legado-site-');
      const host = 'cookie-book.fixture.example';
      BookSource record(String revision) => parseBookSourceRecord({
        'bookSourceName': '连续页面',
        'bookSourceUrl': 'https://$host/',
        'enabledCookieJar': true,
        'approvedSiteCookies': true,
        'bookSourceComment': revision,
        'searchUrl': r'''{{cookie.removeCookie(source.getKey())}}
/start?q={{key}}''',
        'ruleSearch': {
          'bookList': 'li',
          'name': 'a@text',
          'bookUrl': r'''a@href##$##,{"method":"POST","body":"book=1"}''',
        },
        'ruleBookInfo': {'intro': 'p@text', 'tocUrl': '#list@href'},
        'ruleToc': {
          'chapterList': 'li',
          'chapterName': 'a@text',
          'chapterUrl': 'a@href',
        },
        'ruleContent': {'content': 'article@text'},
      });
      final source = record('版本甲');
      final sent = <String>[];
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
                const kind = BookKind.text;
                final token = CancellationToken();
                Future<BookSourceEntry> current() async =>
                    (await repo.sourceEntry(kind, source.id))!;
                Future<void> enable() async => repo.setSourcesEnabled(
                  kind,
                  {source.id},
                  true,
                  reviewed: [await current()],
                );
                Future<List<Book>> search() async => (await repo.find(
                  kind,
                  '春秋',
                  token,
                  sourceId: source.id,
                )).books;
                final subscription = Uri.parse(
                  'https://sources.fixture.example/pack.json',
                );
                await repo.importSources([source], subscription: subscription);
                await enable();
                expect((await current()).siteCookies, isFalse);
                expect(
                  (await current()).source.legado!.enabledCookieJar,
                  isTrue,
                );
                expect(await search(), isEmpty);
                expect(sent, ['GET /start -', 'GET /results -']);
                await repo.setLegadoCookies(await current(), true);
                expect((await current()).siteCookies, isTrue);
                sent.clear();
                final hit = (await search()).single;
                final book = await repo.details(hit, token);
                expect(book.description, '故事简介');
                final chapters = await repo.chapters(book, token);
                expect(chapters.map((c) => c.title), ['第一章', '第二章']);
                expect(sent, [
                  'GET /start -',
                  'GET /results step=1',
                  'POST /book step=1',
                  'GET /toc step=2',
                ]);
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
                  reason: '${task.error} $sent',
                );
                expect(
                  sent,
                  containsAll([
                    'GET /read/1 page=ok; step=2',
                    'GET /read/2 page=ok; step=2',
                  ]),
                );
                final requests = site.requests.length;
                for (final chapter in chapters) {
                  final offline = await repo.offlineText(book, chapter, token);
                  expect(offline.body, '春秋${chapter.uri.pathSegments.last}正文');
                }
                expect(site.requests, hasLength(requests));
                sent.clear();
                expect(await search(), hasLength(1));
                expect(sent.first, 'GET /start -');
                final data = jsonEncode([
                  source.toJson(),
                  book.toJson(),
                  chapters.map((c) => c.toJson()).toList(),
                  await repo.store.read('books_source:${source.id}'),
                ]);
                expect(data, isNot(contains('step=2')));
                expect(data, isNot(contains('page=ok')));
                await repo.setLegadoCookies(await current(), false);
                sent.clear();
                expect(await search(), isEmpty);
                expect(sent, ['GET /start -', 'GET /results -']);
                await repo.setLegadoCookies(await current(), true);
                sent.clear();
                expect(await search(), hasLength(1));
                expect(sent.first, 'GET /start -');
                await repo.setSourcesEnabled(kind, {source.id}, false);
                await enable();
                expect((await current()).siteCookies, isFalse);
                final before = await current();
                await repo.setLegadoCookies(before, true);
                final update = await repo.importSources([
                  record('版本乙'),
                ], subscription: subscription);
                expect(update.updated, 1);
                expect((await current()).siteCookies, isFalse);
                await expectLater(
                  repo.setLegadoCookies(before, true),
                  throwsFormatException,
                );
              } finally {
                await app.close();
              }
            },
            host: host,
            respond: (req) async {
              final path = req.uri.path;
              final cookie = req.headers.value('cookie') ?? '-';
              sent.add('${req.method} $path $cookie');
              final response = req.response;
              response.headers.contentType = ContentType.html;
              if (path == '/start') {
                response.statusCode = 302;
                response.headers.set('location', '/results');
                response.headers.add(
                  'set-cookie',
                  'step=1; Path=/; Secure; HttpOnly',
                );
              } else if (path == '/results' && cookie == 'step=1') {
                response.write('<li><a href="/book">春秋</a></li>');
              } else if (path == '/book' &&
                  (cookie == 'step=1' || cookie == 'step=2')) {
                await req.drain<void>();
                response.headers.add(
                  'set-cookie',
                  'step=2; Path=/; Secure; HttpOnly',
                );
                response.write('<p>故事简介</p><a href="/toc" id="list">目录</a>');
              } else if (path == '/toc' && cookie == 'step=2') {
                response.headers.add(
                  'set-cookie',
                  'page=ok; Path=/read; Max-Age=240; Secure',
                );
                response.write(
                  '<li><a href="/read/1">第一章</a></li><li><a href="/read/2">第二章</a></li>',
                );
              } else if (path.startsWith('/read/') &&
                  cookie == 'page=ok; step=2') {
                response.write('<article>春秋${path.substring(6)}正文</article>');
              } else {
                response.write('<p>请重新搜索</p>');
              }
              await response.close();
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
