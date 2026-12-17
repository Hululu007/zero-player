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

void _webRequestOptions() {
  _webPageReadiness();
  _webWaitingChoices();
  testWidgets(
    'reviewed request and response scripts persist when downloading chapters',
    (_) async {
      final temp = await VerifiedTempDirectory.create('legado-url-');
      const host = 'catalogue.fixture.example';
      final source = parseBookSourceRecord({
        'bookSourceName': '请求与响应',
        'bookSourceUrl': 'https://$host',
        'searchUrl':
            '''/first?q={{key}},{"js":"java.put('query',key); result.replace('/first','/find') + '&p=' + page","bodyJs":"result.replace('TITLE',java.get('query'))"}''',
        'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
        'ruleToc': {
          'chapterList': 'li',
          'chapterName': 'a@text',
          'chapterUrl':
              r'''a@href##$##,{"js":"result + '/full'","bodyJs":"java.put('label',chapter.title);JSON.parse(result).html"}''',
        },
        'ruleContent': {'content': "p@text@js:java.get('label')+' '+result"},
      });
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
                await repo.importSources([source]);
                await repo.setSourcesEnabled(kind, {source.id}, true);
                await repo.find(kind, '秋风', token, sourceId: source.id);
                expect(site.requests, isEmpty);
                await repo.setSourcesEnabled(kind, {source.id}, false);
                await repo.setSourcesEnabled(
                  kind,
                  {source.id},
                  true,
                  reviewed: [(await repo.sourceEntry(kind, source.id))!],
                );
                final errors = <String>[];
                final books = (await repo.find(
                  kind,
                  '秋风',
                  token,
                  sourceId: source.id,
                  onSourceFailure: (_, error) => errors.add('$error'),
                )).books;
                expect(books, hasLength(1), reason: '$errors ${site.requests}');
                expect(books.single.title, '秋风');
                expect(site.requests.single.queryParameters, {
                  'q': '秋风',
                  'p': '1',
                });
                final chapters = await repo.chapters(books.single, token);
                expect(chapters, hasLength(1));
                final chapter = chapters.single;
                expect(chapter.uri.path, '/one/full');
                expect(chapter.request, isNot(contains('JSON.parse')));
                await repo.download(books.single, chapter, token);
                expect(
                  (await repo.offlineText(books.single, chapter, token)).body,
                  '第一章 正文',
                );
                expect(site.requests.map((uri) => uri.path), [
                  '/find',
                  '/book',
                  '/one/full',
                ]);
              } finally {
                await app.close();
              }
            },
            respond: (req) async {
              req.response.headers.contentType = ContentType.html;
              req.response.write(switch (req.uri.path) {
                '/find' => '<li><a href="/book">TITLE</a></li>',
                '/book' => '<li><a href="/one">第一章</a></li>',
                '/one/full' => '{"html":"<p>正文</p>"}',
                _ => 'unexpected',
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

  testWidgets(
    'approved resource matches and injected scripts preserve offline text and request order',
    (_) async {
      final temp = await VerifiedTempDirectory.create('legado-resources-');
      const host = 'catalogue.fixture.example';
      const link = r"a@href##$##,{'webView':true}";
      final source = parseBookSourceRecord({
        'bookSourceName': '网页资源',
        'bookSourceUrl': 'https://$host',
        'searchUrl': '/search?q={{key}},{"webView":true}',
        'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
        'ruleToc': {
          'chapterList': 'li',
          'chapterName': 'a@text',
          'chapterUrl': link,
        },
        'ruleContent': {
          'content': '@js:java.ajax(result)',
          'sourceRegex':
              r'(?i)https://catalogue\.fixture\.example/files/\d+\.txt',
        },
      });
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
                await repo.importSources([source]);
                await repo.setSourcesEnabled(
                  kind,
                  {source.id},
                  true,
                  reviewed: [(await repo.sourceEntry(kind, source.id))!],
                );
                final errors = <String>[];
                final books = (await repo.find(
                  kind,
                  '秋风',
                  token,
                  sourceId: source.id,
                  onSourceFailure: (_, error) => errors.add('$error'),
                )).books;
                expect(books, hasLength(1), reason: '$errors ${site.requests}');
                final book = books.single;
                final chapters = await repo.chapters(book, token);
                expect(chapters, hasLength(3));
                for (final chapter in chapters) {
                  await repo.download(book, chapter, token);
                }
                final count = site.requests.length;
                for (var i = 0; i < 3; i++) {
                  expect(
                    (await repo.offlineText(book, chapters[i], token)).body,
                    '正文${i + 1}',
                  );
                }
                expect(site.requests, hasLength(count));
                expect(site.requests.map((uri) => uri.path), [
                  '/search',
                  '/list.js',
                  '/book',
                  '/one',
                  '/files/1.txt',
                  '/two',
                  '/files/2.txt',
                  '/three',
                  '/helper.js',
                  '/files/3.txt',
                ]);
              } finally {
                await app.close();
              }
            },
            respond: (req) async {
              req.response.headers.contentType = ContentType.html;
              req.response.write(switch (req.uri.path) {
                '/search' =>
                  '''<main></main><script>
            setTimeout(()=>{
              const x=document.createElement('script');
              x.onload=()=>document.querySelector('main').innerHTML=window.rows;
              x.src='/list.js';document.head.appendChild(x);
            },30);
          </script>''',
                '/list.js' =>
                  '''window.rows='<li><a href="/book">秋风</a></li>';''',
                '/book' =>
                  '<li><a href="/one">第一章</a></li><li><a href="/two">第二章</a></li><li><a href="/three">第三章</a></li>',
                '/one' =>
                  '''<a href="/files/0.txt">普通链接</a>
            <img src="https://unconfirmed.example/files/0.txt">
            <img src="/files/7.txt.bak"><img src="/files/1.txt">
            <script src="/unused.js"></script>''',
                '/two' =>
                  '''<script>fetch('/files/2.txt')</script>
            <script src="/unused.js"></script>''',
                '/three' =>
                  '''<script>document.write('<scr'+'ipt src="/helper.js"></scr'+'ipt>')</script>''',
                '/helper.js' =>
                  '''const image=new Image();image.src='/files/3.txt';''',
                '/files/1.txt' => '正文1',
                '/files/2.txt' => '正文2',
                '/files/3.txt' => '正文3',
                _ => 'unexpected',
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

  testWidgets('resource webJs fires once and can trigger a delayed request', (
    _,
  ) async {
    final source = _webSource();
    Future<LegadoPage> capture(String js) => runLegadoJob(
      LegadoJob(
        source,
        source.endpoint,
        LegadoOperation.renderPage,
        input: '''<button id="read">加载</button><script>
          let clicks=0;
          document.querySelector('#read').addEventListener('click',event=>{
            event.preventDefault();
            clicks++;
            setTimeout(()=>{if(clicks===1)fetch('/files/4.txt');},450);
          });
        </script>''',
        web: LegadoWebOptions(js, 50, sourceRegex: r'.*/files/\d+\.txt'),
      ),
      CancellationToken(),
    );
    final result = await capture("document.querySelector('#read').click()");
    expect(result.links, ['https://catalogue.fixture.example/files/4.txt']);
    await expectLater(
      capture("'/files/4.txt'"),
      throwsA(isA<FormatException>()),
    );
  });
}

void _webAsyncPages() {
  Future<String> render(
    String html, {
    Map<String, String> documents = const {},
    String extract = "out.join('|')",
  }) async {
    final source = _webSource();
    final page = await runLegadoJob(
      LegadoJob(
        source,
        source.endpoint,
        LegadoOperation.renderPage,
        input: html,
        documents: documents,
        web: LegadoWebOptions(extract, 0),
      ),
      CancellationToken(),
    );
    return page.content;
  }

  testWidgets(
    'web page runs deferred scripts, ready events and virtual tasks in order',
    (_) async {
      expect(
        await render(
          '''<main><button>加载</button></main>
    <script>
      const out=[document.readyState],start=Date.now();
      document.onreadystatechange=()=>out.push(document.readyState);
      document.addEventListener('DOMContentLoaded',()=>{
        out.push('dom');
        queueMicrotask(()=>out.push('micro'));
      });
      addEventListener('DOMContentLoaded',e=>out.push(e.target===document?'bubble':'wrong'));
      const btn=document.querySelector('button');
      document.addEventListener('click',e=>out.push(e.target.closest('main').tagName),{once:true});
      const handler=e=>{e.preventDefault();out.push(e.detail);};
      btn.addEventListener('ready',handler);
      window.onload=()=>{
        out.push('load');
        btn.click();btn.click();
        out.push(btn.dispatchEvent(new CustomEvent('ready',{cancelable:true,detail:'detail'})));
      };
      cancelAnimationFrame(requestAnimationFrame(()=>out.push('cancelled')));
      requestAnimationFrame(t=>out.push(t));
      let i=0;
      const timer=setInterval(()=>{
        out.push(++i);
        if(i===3){
          clearInterval(timer);out.push(performance.now(),Date.now()-start,new Date().getTime()-performance.timeOrigin);
        }
      },10);
    </script><script defer src="/defer.js"></script>''',
          documents: const {
            'https://catalogue.fixture.example/defer.js':
                "out.push('defer-'+document.readyState)",
          },
        ),
        'loading|interactive|defer-interactive|dom|bubble|micro|complete|load|MAIN|detail|false|1|16|2|3|30|30|30',
      );
    },
  );

  testWidgets(
    'DOM observers batch subtree changes and support disconnect and takeRecords',
    (_) async {
      expect(
        await render('''<main><p data-x="0">甲</p></main>
      <script>
        const out=[],p=document.querySelector('p');
        const observer=new MutationObserver((records,self)=>{
          for(const r of records)out.push(r.type+':'+(r.oldValue??r.addedNodes[0]?.textContent??r.removedNodes[0].textContent));
          self.disconnect();
          p.remove();
        });
        observer.observe(document.body,{subtree:true,attributeOldValue:true,attributeFilter:['data-x'],childList:true,characterDataOldValue:true});
        p.dataset.x='1';out.push(observer.takeRecords()[0].attributeName);
        p.dataset.y='other';p.dataset.x='2';p.firstChild.nodeValue='乙';
        p.insertAdjacentHTML('beforeend','<b>丙</b>');
        p.querySelector('b').remove();
        out.push(p.isConnected);
        queueMicrotask(()=>out.push(p.isConnected));
      </script>'''),
        'data-x|true|attributes:1|characterData:甲|childList:丙|childList:丙|false',
      );
    },
  );

  testWidgets(
    'page GET supports response clones, abort, sync and async XHR without other requests',
    (_) async {
      expect(
        await render(
          '''<script>
      const out=[],x=new XMLHttpRequest(),aborted=new XMLHttpRequest();
      const aborter=new AbortController();
      fetch('/must-not-load',{signal:aborter.signal}).catch(e=>out.push(e.name));
      aborter.abort();
      aborted.open('GET','/must-not-load');
      aborted.onabort=()=>out.push('cancel');
      aborted.send();aborted.abort();
      const url=new URL('/q',document.baseURI);
      url.searchParams.set('q',atob(btoa('abc')));
      const sync=new XMLHttpRequest();
      sync.open('GET',url,false);sync.responseType='json';sync.send();
      out.push(sync.response.name);
      fetch(new Request(url)).then(async res=>{
        const a=await res.clone().json();
        const b=await res.arrayBuffer();
        out.push(res.status,res.url,a.name,JSON.parse(new TextDecoder().decode(b)).name);
      });
      x.onreadystatechange=()=>out.push(x.readyState);
      x.open('GET',url);x.responseType='json';
      x.send();
      x.onload=()=>out.push(x.response.name);
      x.onloadend=()=>out.push('done');
    </script>''',
          documents: const {
            'https://catalogue.fixture.example/q?q=abc': '{"name":"文字"}',
          },
        ),
        'cancel|文字|1|AbortError|200|https://catalogue.fixture.example/q?q=abc|文字|文字|2|3|4|文字|done',
      );
    },
  );

  testWidgets(
    'web page blocks foreign resources and writes and bounds repeated polling',
    (_) async {
      expect(
        await render('''<script>
      const out=[];
      fetch('/must-not-load',{method:'POST',body:'abc'}).catch(()=>out.push('blocked'));
      fetch('https://other.example/q').catch(()=>out.push('foreign'));
      const x=new XMLHttpRequest();
      try{x.open('POST','/must-not-load');}catch(_){out.push('denied');}
      x.open('GET','http://catalogue.fixture.example/q');x.send();x.onerror=()=>out.push('http');
    </script>'''),
        'denied|blocked|foreign|http',
      );
      await expectLater(
        render('<script>setInterval(()=>{},0)</script>', extract: 'null'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('定时任务'),
          ),
        ),
      );
    },
  );
}

void _webPages() {
  _webAsyncPages();
  _webRequestOptions();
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
        await render("($extract).endsWith('延迟')?$extract:null", 0),
        '标题就绪完成延迟',
      );
      expect(
        await render("({chapter:1,title:document.title})", 0),
        '{"chapter":1,"title":""}',
      );
      await expectLater(render('null', 0), throwsA(isA<FormatException>()));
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
                final query = site.requests
                    .skip(start)
                    .singleWhere((uri) => uri.path == '/text')
                    .queryParameters;
                expect(query['t'], matches(r'^\d{13}$'));
                expect(double.parse(query['r']!), inInclusiveRange(0, 1));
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
              document.write('<li></li>');
              let ticks=0;
              const timer=setInterval(()=>{
                if(++ticks===3){
                  clearInterval(timer);
                  document.querySelector('li').innerHTML='<a href="/book">春天</a>';
                }
              },100);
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
                  r.write('''const list=document.querySelector('ul');
              new MutationObserver((records,observer)=>{
                observer.disconnect();
                const row=JSON.parse(list.dataset.chapter);
                const el=document.createElement('li');
                el.innerHTML='<a href="'+row.link+'">'+row.title+'</a>';
                list.appendChild(el);
              }).observe(list,{attributes:true});
              if(document.readyState==='interactive'){
                const request=new Request(new URL('/catalog',document.baseURI));
                fetch(request).then(r=>r.text()).then(data=>list.dataset.chapter=data);
              }''');
                case '/catalog':
                  r.headers.contentType = ContentType.json;
                  r.write('{"link":"/c1","title":"第一章"}');
                case '/c1':
                  r.write(
                    '''<p>提取范围之外</p><main><p></p><a href="/c2">下一页</a></main>
              <script>const x=new XMLHttpRequest();
              x.open('GET','/text?t='+Date.now()+'&r='+Math.random());x.send();
              x.onload=()=>document.querySelector('main p').innerText=x.responseText;</script>''',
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

// Selector shapes from aoaostar's b778fe6b collection. Responses are local
// and contain neither a third-party script nor a real site address.
void _webPageReadiness() {
  testWidgets('a loading message cannot be downloaded as a complete chapter', (
    _,
  ) async {
    const host = 'loading.fixture.example';
    final source = parseBookSourceRecord({
      'bookSourceName': '待加载',
      'bookSourceUrl': 'https://$host/',
      'searchUrl': '/s',
      'ruleToc': {
        'chapterList': 'li',
        'chapterName': 'a@text',
        'chapterUrl': r"a@href##$##,{'webView': true}",
      },
      'ruleContent': {
        'content': '.con@html',
        'nextContentUrl': r"text.下一页@href##$##,{'webView': true}",
      },
    });
    await HttpOverrides.runWithHttpOverrides(
      () => withPublicationCatalogue(
        (site) async {
          final http = MediaHttpClient();
          try {
            final client = LegadoBookClient(
              DocumentClient(http),
              allowPage: (s, url) => url.host == host,
            );
            Future<String> read(String path) {
              final url = Uri.https(host, path);
              return client.text(
                source,
                BookChapter('第一章', url, request: '$url,{"webView":true}'),
                CancellationToken(),
              );
            }

            for (final path in ['/unfinished', '/first']) {
              await expectLater(
                read(path),
                throwsA(
                  isA<FormatException>().having(
                    (e) => e.message,
                    'loading',
                    contains('仍在加载'),
                  ),
                ),
              );
            }
            expect(await read('/story'), '正在加载，请稍候。屏幕上的字消失了。');
            expect(site.requests.map((r) => r.path), [
              '/unfinished',
              '/first',
              '/second',
              '/story',
            ]);
          } finally {
            http.close();
          }
        },
        host: host,
        respond: (req) async {
          final r = req.response;
          r.headers.contentType = ContentType.html;
          r.write(switch (req.uri.path) {
            '/first' => '<div class="con">第一页</div><a href="/second">下一页</a>',
            '/story' =>
              '''<div class="con">正在加载，请稍候。屏幕上的字消失了。</div>
           <script>setTimeout(()=>fetch("/should-not-run"),1300)</script>''',
            _ =>
              '''<div class="con">正在加载，请稍候…</div>
           <script>setTimeout(()=>fetch("/beyond-limit"),11000)</script>''',
          });
          await r.close();
        },
      ),
      _LocalNetwork(),
    );
  });

  testWidgets(
    'consecutive document writes produce one searchable item and preserve paging',
    (_) async {
      const host = 'written.fixture.example';
      final source = parseBookSourceRecord({
        'bookSourceName': '分段写入',
        'bookSourceUrl': 'https://$host',
        'searchUrl': r'/s?q={{key}},{"webView": true}',
        'ruleSearch': {
          'bookList': '.item',
          'name': 'a.1@text',
          'bookUrl': 'a.1@href',
          'author': 'span@text',
          'intro': 'dd@text',
        },
        'ruleBookInfo': {
          'intro': r'[property$=description]@content',
          'tocUrl': r'{{$.}}list.html',
        },
        'ruleToc': {
          'chapterList': 'dl@dd!0',
          'chapterName': 'a@text',
          'chapterUrl': 'a@href',
        },
        'ruleContent': {
          'content': '#chaptercontent@html',
          'nextContentUrl': 'text.下一@href',
          'replaceRegex': r'##（.*阅读模式.*）|请收藏.*com',
        },
      });
      final paths = <String>[];
      await _verifySelectorDownload(host, source, (req) async {
        final response = req.response;
        paths.add(req.uri.path);
        response.headers.contentType = ContentType.html;
        final body = switch (req.uri.path) {
          '/s' =>
            '''<body><script>
          document.write('<dl class="it');
          document.writeln('em"><dt>');
          document.write('<a href="/cover">封面</a>');
          document.write('<a href="/book/28/">春秋</a>');
          document.write('</dt><dd>节选</dd></dl>');
          document.querySelector('dd').textContent='已加载';
        </script></body>''',
          '/book/28/' => '<meta property="og:description" content="故事简介">',
          '/book/28/list.html' =>
            '<dl><dd>目录</dd><dd><a href="/first">第一章</a></dd><dd><a href="/second">第二章</a></dd></dl>',
          '/first' =>
            '<div id="chaptercontent">第一章正文</div><a href="/more">下一页</a><a href="/second">下一章</a>',
          '/more' =>
            '<div id="chaptercontent">末段</div><a href="/never">下一章</a>',
          '/second' => '<div id="chaptercontent"><p>第二章正文</p><p>末段</p></div>',
          _ => null,
        };
        if (body == null) {
          response.statusCode = 404;
        } else {
          response.write(body);
        }
        await response.close();
      });
      expect(paths, isNot(contains('/never')));
      expect(paths, isNot(contains('/cover')));
      expect(paths.where((p) => p == '/more'), hasLength(1));
    },
  );

  testWidgets(
    'ordinary webView waits for selected fields before saving a delayed chapter',
    (_) async {
      const host = 'late.fixture.example';
      final source = parseBookSourceRecord({
        'bookSourceName': '动态网页',
        'bookSourceUrl': 'https://$host',
        'searchUrl': r'/search?keys={{key}},{"webView": true}',
        'ruleSearch': {
          'bookList': '.booklist',
          'name': '.title@text',
          'bookUrl': r"a@href##$##,{'webView': true}",
          'author': '.author@text',
        },
        'ruleBookInfo': {
          'intro': r'[property$=description]@content',
          'name': r'[property$=book_name]@content',
          'tocUrl': r"text.完整章节列表@href##$##,{'webView': true}",
        },
        'ruleToc': {
          'chapterList': '#chapterlist@p!0:-1',
          'chapterName': 'a@text',
          'chapterUrl': r"a@href##$##,{'webView': true}",
        },
        'ruleContent': {'content': '#chaptercontent@html'},
      });
      final paths = <String>[];
      await _verifySelectorDownload(host, source, (req) async {
        final res = req.response;
        paths.add(req.uri.path);
        res.headers.contentType = ContentType.html;
        const tail = '<script>setTimeout(()=>fetch("/late"),7000)</script>';
        final body = switch (req.uri.path) {
          '/search' =>
            '''<div class="booklist"><a><b class="title"></b></a></div>
          <script>setTimeout(()=>document.querySelector('.title').textContent="春秋",1350);
          setTimeout(()=>document.querySelector('a').href='/book',1800);</script>$tail''',
          '/book' =>
            '''<meta property="og:novel:book_name" content="春秋">
          <meta property="og:description" content="故事简介">
          <a>完整章节列表</a>
          <script>setTimeout(()=>document.querySelector('a').href='/index',2120);</script>$tail''',
          '/index' =>
            '''<div id="chapterlist"><p>最新章节</p><p>目录</p></div>
          <script>setTimeout(()=>document.querySelector('#chapterlist').innerHTML=
          '<p>目录</p><p><a href="/first">第一章</a></p><p><a href="/second">第二章</a></p><p>末页</p>',3050);</script>$tail''',
          '/first' || '/second' =>
            '''<div id="chaptercontent"><p>正在加载，请稍候…</p></div>
          <script>setTimeout(async ()=>{
            const reply=await fetch('/text${req.uri.path}');
            document.getElementById('chaptercontent').innerHTML=await reply.text();
          }, 2600);</script>$tail''',
          '/text/first' => '<p>第一章正文</p><p>末段</p>',
          '/text/second' => '<p>第二章正文</p><p>末段</p>',
          _ => null,
        };
        if (body == null) {
          res.statusCode = 404;
        } else {
          res.write(body);
        }
        await res.close();
      });
      expect(paths, isNot(contains('/late')));
      expect(
        paths.where((p) => p.startsWith('/text/')),
        unorderedEquals(['/text/first', '/text/second']),
      );
    },
  );
}

void _webWaitingChoices() {
  testWidgets(
    'delayed chapter uses fallback markup before the cleanup script',
    (_) async {
      const host = 'fallback-html.fixture.example';
      final chapter = BookChapter(
        '第一章',
        Uri.https(host, '/text'),
        request: 'https://$host/text,{"webView":true}',
      );
      await HttpOverrides.runWithHttpOverrides(
        () => withPublicationCatalogue(
          (site) async {
            final http = MediaHttpClient();
            try {
              final client = LegadoBookClient(
                DocumentClient(http),
                allowPage: (s, url) => url.host == host,
              );
              Future<String> read(String rule) {
                final source = parseBookSourceRecord({
                  'bookSourceName': '备用页面',
                  'bookSourceUrl': 'https://$host',
                  'searchUrl': '/s',
                  'ruleToc': {
                    'chapterList': 'li',
                    'chapterName': 'a@text',
                    'chapterUrl': r"a@href##$##,{'webView': true}",
                  },
                  'ruleContent': {'content': rule},
                });
                return client.text(source, chapter, CancellationToken());
              }

              expect(
                await read(
                  'class.article@html||class.content@p@html||tag.article@html',
                ),
                '第一章正文',
              );
              expect(
                await read(r'''@css:.missing,.content@html
          <js>result.replace(/第一章/,'第二章') || '不可用'</js>'''),
                '第二章正文',
              );
              expect(await read('id.text@html||class.msg@html##广告'), '第三章正文');
              expect(site.requests.map((v) => v.path), [
                '/text',
                '/text',
                '/text',
              ]);
            } finally {
              http.close();
            }
          },
          host: host,
          respond: (req) async {
            final r = req.response;
            r.headers.contentType = ContentType.html;
            r.write('''<main></main><script>
      setTimeout(()=>document.querySelector("main").innerHTML=
        '<div class="content"><p>第一章正文</p></div><div class="msg">第三章广告正文</div>',2500);
      setTimeout(()=>fetch('/late'),5000);
      </script>''');
            await r.close();
          },
        ),
        _LocalNetwork(),
      );
    },
  );
}
