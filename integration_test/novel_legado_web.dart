part of 'novel_legado_native_test.dart';

BookSource _webSource() {
  const link = r"a@href##$##,{'webView':true}";
  return parseBookSourceRecord({
    'bookSourceName': '动态书源',
    'bookSourceUrl': 'https://catalogue.fixture.example',
    'searchUrl': '/find?q={{key}},{"webView":true}',
    'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': link},
    'ruleToc': {
      'chapterList': 'li',
      'chapterName': 'a@text',
      'chapterUrl': link,
    },
    'ruleContent': {
      'webJs': 'document.querySelector("main").innerHTML',
      'content': 'p@text',
      'nextContentUrl': link,
    },
  });
}

void _webPages() {
  testWidgets(
    'scripted pages use isolated DOM, controlled timers and extraction',
    (_) async {
      final source = _webSource();
      Future<String> render(String script, int delay) async {
        final result = await runLegadoJob(
          LegadoJob(
            source,
            source.endpoint,
            LegadoOperation.renderPage,
            input: '''<main><div id="box" data-name="标题"></div></main>
        <script>
        const box=document.getElementById('box');
        box.innerHTML='<span>'+box.dataset.name+'</span>';
        document.addEventListener('DOMContentLoaded',()=>box.append('就绪'));
        window.onload=()=>Promise.resolve().then(()=>box.append('完成'));
        setTimeout(()=>box.append('延迟'),250);
        setTimeout(()=>box.append('太迟'),3000);
        </script>''',
            web: LegadoWebOptions(script, delay),
          ),
          CancellationToken(),
        );
        return result.content;
      }

      const extract = "document.getElementById('box').textContent";
      expect(await render(extract, 0), '标题就绪完成');
      expect(await render(extract, 250), '标题就绪完成延迟');
      expect(
        await render(
          "[typeof sendMessage,typeof java,typeof process,document.cookie,location.hostname].join('|')",
          0,
        ),
        'undefined|undefined|undefined||catalogue.fixture.example',
      );
      expect(await render('', 0), contains('<span>标题</span>就绪完成延迟'));
      await expectLater(
        render("while(true){}", 0),
        throwsA(isA<FormatException>()),
      );
    },
  );

  testWidgets(
    'webView consent gates dynamic search, async TOC and offline paged download',
    (_) async {
      final temp = await VerifiedTempDirectory.create('legado-web-');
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
                final source = _webSource();
                final token = CancellationToken();
                expect(source.hasLegadoWeb, isTrue);
                expect(source.needsScriptReview, isTrue);
                expect((await repo.importSources([source])).added, 1);
                Future<BookSourceEntry> entry() async =>
                    (await repo.sourceEntry(BookKind.text, source.id))!;
                expect((await entry()).rulesReviewed, isFalse);
                await repo.setSourcesEnabled(BookKind.text, {source.id}, true);
                Future<List<Book>> find() async => (await repo.find(
                  BookKind.text,
                  '春天',
                  token,
                  sourceId: source.id,
                )).books;
                expect(await find(), isEmpty);
                expect(site.requests.where((u) => u.path != '/find'), isEmpty);
                await repo.setSourcesEnabled(BookKind.text, {source.id}, false);
                await repo.probe(
                  source,
                  '春天',
                  token,
                  reviewedSearch: await entry(),
                );
                expect((await entry()).rulesReviewed, isFalse);
                expect((await entry()).enabled, isFalse);
                expect(
                  (await entry()).health,
                  startsWith('可用'),
                  reason: site.requests.toString(),
                );
                final start = site.requests.length;
                await repo.setSourcesEnabled(
                  BookKind.text,
                  {source.id},
                  true,
                  reviewed: [await entry()],
                );
                expect((await entry()).rulesReviewed, isTrue);
                final book = (await find()).single;
                expect(book.title, '春天');
                final chapters = await repo.chapters(book, token);
                final chapter = BookChapter.fromJson(chapters.single.toJson());
                expect(chapter.id, BookChapter(chapter.title, chapter.uri).id);
                expect(chapter.request, contains('webView'));
                final task = services.bookDownloads.start(
                  book,
                  chapters,
                  const BookDownloadPlan(1, 1, false, retryCount: 0),
                );
                await task.done;
                expect(
                  task.status,
                  BookDownloadStatus.completed,
                  reason: task.error,
                );
                final count = site.requests.length;
                final body = (await repo.offlineText(
                  book,
                  chapter,
                  token,
                )).body;
                expect(
                  body?.replaceAll(RegExp(r'\s+'), ''),
                  '第一页春风越过山岗，沿着岸边的小路吹进远处的田野。第二页河岸上的柳树长出了嫩芽，一群燕子从南边飞来。',
                );
                expect(site.requests, hasLength(count));
                final paths = site.requests.skip(start).map((u) => u.path);
                expect(
                  paths,
                  containsAllInOrder([
                    '/find',
                    '/book',
                    '/toc.js',
                    '/catalog',
                    '/c1',
                    '/text',
                    '/c2',
                  ]),
                );
                expect(paths.where((p) => p == '/text'), hasLength(1));
                expect(paths.where((p) => p == '/c1'), hasLength(1));
                expect(
                  site.requests.where((u) => u.path == '/denied'),
                  isEmpty,
                );
                await repo.setSourcesEnabled(BookKind.text, {source.id}, false);
                expect((await entry()).rulesReviewed, isFalse);
              } finally {
                await services.close();
              }
            },
            respond: (request) async {
              final r = request.response;
              r.headers.contentType = ContentType.html;
              switch (request.uri.path) {
                case '/find':
                  r.write('''<body><ul><script>
              document.write('<li><a href="/book">春天</a></li>');
              </script></ul></body>''');
                case '/book':
                  r.write(
                    '''<ul></ul><script src="https://other.example/denied"></script>
              <script src="/toc.js" defer></script>''',
                  );
                case '/toc.js':
                  r.headers.contentType = ContentType(
                    'application',
                    'javascript',
                    charset: 'utf-8',
                  );
                  r.write('''fetch('/catalog').then(r=>r.json()).then(row=>{
              const el=document.createElement('li');
              el.innerHTML='<a href="'+row.link+'">'+row.title+'</a>';
              document.querySelector('ul').appendChild(el);
            });''');
                case '/catalog':
                  r.headers.contentType = ContentType.json;
                  r.write('{"link":"/c1","title":"第一章"}');
                case '/c1':
                  r.write(
                    '''<p>提取范围之外</p><main><p></p><a href="/c2">下一页</a></main>
              <script>const x=new XMLHttpRequest();
              x.open('GET','/text'); x.onload=()=>document.querySelector('main p').innerText=x.responseText;
              x.send();</script>''',
                  );
                case '/text':
                  r.write('第一页春风越过山岗，沿着岸边的小路吹进远处的田野。');
                case '/c2':
                  r.write(
                    '''<main><p></p></main>
            <script>setTimeout(()=>document.querySelector('p').textContent='第二页河岸上的柳树长出了嫩芽，一群燕子从南边飞来。',50);</script>''',
                  );
                default:
                  r.statusCode = 404;
              }
              await r.close();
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
