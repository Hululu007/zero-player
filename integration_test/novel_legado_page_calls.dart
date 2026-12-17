part of 'novel_legado_native_test.dart';

void _webAddressCalls() {
  testWidgets(
    'page callbacks discover the book, catalog and both offline chapter payloads',
    (_) async {
      const host = 'page-events.fixture.example';
      final source = parseBookSourceRecord({
        'bookSourceName': '网页事件',
        'bookSourceUrl': 'https://$host/',
        'searchUrl': '/search?q={{key}}',
        'ruleSearch': {
          'bookList': 'li',
          'name': 'a@text',
          'bookUrl':
              r'''@js:java.webViewGetOverrideUrl(null,'/to-book',null,'.*/book')''',
        },
        'ruleBookInfo': {
          'intro': 'p@text',
          'tocUrl':
              r'''@js:java.webViewGetOverrideUrl(result,baseUrl,"document.querySelector('a').click()",'.*/catalog',true,200)''',
        },
        'ruleToc': {
          'chapterList': 'li',
          'chapterName': 'a@text',
          'chapterUrl': 'a@href',
        },
        'ruleContent': {
          'content': r'''@js:
        const target=java.webViewGetSource(result,baseUrl,
          "document.querySelector('button').click()",'.*/payload/(first|second)',true,25);
        java.ajax(target)''',
        },
      });
      final visited = <String>[];
      await _verifySelectorDownload(host, source, (req) async {
        final res = req.response;
        final path = req.uri.path;
        visited.add(path);
        res.headers.contentType = ContentType.html;
        switch (path) {
          case '/search':
            res.write('<li><a>春秋</a></li>');
          case '/to-book':
            res.statusCode = 302;
            res.headers.set(HttpHeaders.locationHeader, '/book');
          case '/book':
            res.write(
              '''<p>故事简介</p><a href="/premature">目录</a>
            <script>setTimeout(()=>{document.querySelector('a').href='/catalog'},250)</script>''',
            );
          case '/catalog':
            res.write(
              '<li><a href="/first">第一章</a></li><li><a href="/second">第二章</a></li>',
            );
          case '/first':
          case '/second':
            res.write('''<a href="/payload/wrong">不会读取</a>
            <button onclick="fetch('/payload$path')">正文</button>''');
          case '/payload/first':
            res.write('<p>第一章正文</p><p>末段</p>');
          case '/payload/second':
            res.write('<p>第二章正文</p><p>末段</p>');
          default:
            res.statusCode = 404;
        }
        await res.close();
      });
      expect(
        visited.where((p) => p.startsWith('/payload/')),
        unorderedEquals(['/payload/first', '/payload/second']),
      );
      expect(visited, isNot(contains('/premature')));
      expect(visited, contains('/to-book'));
    },
  );

  testWidgets(
    'navigation captures actual actions and respects canceled clicks and event order',
    (_) async {
      final source = _webSource();
      Future<String> match(String html, [String trigger = '']) async {
        final page = await runLegadoJob(
          LegadoJob(
            source,
            source.endpoint,
            LegadoOperation.renderPage,
            input: html,
            web: LegadoWebOptions(
              trigger,
              0,
              overrideUrlRegex: r'(?i)https://[^/]+/READ/\d+',
            ),
          ),
          CancellationToken(),
        );
        return page.links.single;
      }

      final base = source.endpoint.origin;
      expect(
        await match('''<img src="/read/9"><a href="/read/1"><b>前往</b></a>
      <script>document.querySelector('a').onclick=e=>{
        e.preventDefault();setTimeout(()=>location.assign('/read/2'),10);
      }</script>''', "document.querySelector('b').click()"),
        '$base/read/2',
      );
      expect(
        await match('''<script>document.location="/read/3"</script>'''),
        '$base/read/3',
      );
      expect(
        await match('''<script>location.href="/read/4"</script>'''),
        '$base/read/4',
      );
      expect(
        await match(
          '''<meta http-equiv="refresh" content="1;url='/read/5'">''',
        ),
        '$base/read/5',
      );
      expect(
        await match('''<script>window.location.replace('/read/6')</script>'''),
        '$base/read/6',
      );
      expect(
        await match(
          '''<a href="/read/7" onclick="return false">取消</a>
      <meta http-equiv="REFRESH" content="1; URL=/read/8">''',
          "document.querySelector('a').click()",
        ),
        '$base/read/8',
      );
      await expectLater(
        match(
          '''<script>window.location='/read/9/trailing'</script>''',
          "'/read/4'",
        ),
        throwsFormatException,
      );
    },
  );

  testWidgets(
    'page events need matching authorization and cannot follow rejected navigation',
    (_) async {
      const host = 'webguard.fixture.example';
      var approved = false;
      final chapter = BookChapter('第一章', Uri.https(host, '/read'));
      final token = CancellationToken();
      await HttpOverrides.runWithHttpOverrides(
        () => withPublicationCatalogue(
          (site) async {
            final http = MediaHttpClient();
            try {
              final client = LegadoBookClient(
                DocumentClient(http),
                allowPage: (src, uri) => approved && uri.host == host,
              );
              Future<String> read(String code) => client.text(
                parseBookSourceRecord({
                  'bookSourceName': '页面地址',
                  'bookSourceUrl': 'https://$host/',
                  'searchUrl': '/s',
                  'ruleContent': {'content': '@js:$code'},
                }),
                chapter,
                token,
              );
              const rule =
                  r'''const a=java.webViewGetSource(null,'/page',null,'.*/chapter/1');
          const b=java.webViewGetOverrideUrl(null,'/page',null,'.*/chapter/.*',true);
          const c=java.webViewGetSource(null,'/page',null,'.*/chapter/2',true);
          [a,b,c].map(x=>x.split('/').pop()).join('·')''';
              await expectLater(read(rule), throwsFormatException);
              expect(site.requests.map((v) => v.path), ['/read']);
              approved = true;
              expect(await read(rule), '1·3·2');
              expect(
                site.requests.where((v) => v.path == '/page'),
                hasLength(1),
              );
              for (final bad in [
                "java.webViewGetOverrideUrl(null,'/outside',null,'.*')",
                "java.webViewGetOverrideUrl(null,'/redirect',null,'.*/never')",
                "java.webViewGetOverrideUrl(null,'/sensitive',null,'.*')",
                "java.webViewGetSource(null,'/bad',null,'')",
                "java.webViewGetSource(null,'/bad',null,'.*',false,10001)",
                "java['webViewGetOverrideUrl'](null,'/bad',null,'.*')",
                "java.webViewGetSource(null,'https://other.example/bad',null,'.*')",
              ]) {
                await expectLater(read(bad), throwsFormatException);
              }
              await expectLater(
                read("java.webViewGetSource(null,'/revoke',null,'.*')"),
                throwsA(anyOf(isA<FormatException>(), isA<RequestCancelled>())),
              );
              expect(approved, isFalse);
              expect(
                site.requests.where(
                  (v) => v.path.startsWith('/chapter/') || v.path == '/bad',
                ),
                isEmpty,
              );
            } finally {
              http.close();
            }
          },
          host: host,
          respond: (req) async {
            final res = req.response;
            res.headers.contentType = ContentType.html;
            switch (req.uri.path) {
              case '/read':
                res.write('<p>第一章</p>');
              case '/page':
                res.write(
                  '''<img src="/chapter/1"><script>location.href="/chapter/3"</script><img src="/chapter/2">''',
                );
              case '/outside':
              case '/redirect':
              case '/sensitive':
                res.statusCode = 302;
                res.headers.set(
                  HttpHeaders.locationHeader,
                  switch (req.uri.path) {
                    '/outside' => 'https://elsewhere.example/chapter/4',
                    '/sensitive' => '/chapter/4?token=denied',
                    _ => '/chapter/4',
                  },
                );
              case '/revoke':
                approved = false;
                res.write('<img src="/chapter/5">');
              default:
                res.statusCode = 404;
            }
            await res.close();
          },
        ),
        _LocalNetwork(),
      );
    },
  );
}

void _legadoPageCalls() {
  _webAddressCalls();
  testWidgets(
    'web field rules keep JSON rows, templates and page resources through offline download',
    (_) async {
      const host = 'fields.fixture.example';
      final source = parseBookSourceRecord({
        'bookSourceName': '动态字段',
        'bookSourceUrl': 'https://$host/',
        'searchUrl': '/search?q={{key}}',
        'ruleSearch': {
          'bookList': r'@WebJS:window.books',
          'name': r'@webjs:JSON.parse(result).name',
          'bookUrl': r'''@webjs:JSON.parse(result).path + '/{{$.id}}' ''',
        },
        'ruleBookInfo': {
          'init':
              r'@webjs:({about:document.querySelector("p").textContent,url:document.querySelector("a").getAttribute("href")})',
          'intro': r'$.about',
          'tocUrl': r'@webjs:JSON.parse(result).url',
        },
        'ruleToc': {
          'chapterList': r'@webjs:JSON.stringify(window.parts)',
          'nextTocUrl': r'@webjs:window.parts ? [] : null',
          'chapterName':
              r'$.name<js>java.log(result)</js>@webjs:JSON.parse(result).trim()##前缀',
          'chapterUrl': r'@webjs:"/"+JSON.parse(result).path',
        },
        'ruleContent': {
          'content': r'''p@text@webjs:document.readyState === 'complete' ?
              JSON.parse(window.result) + '正文' : null''',
          'nextContentUrl': r'a@href@webjs:JSON.parse(result)',
        },
      });
      var resources = 0, pages = 0;
      await _verifySelectorDownload(host, source, (req) async {
        final res = req.response;
        res.headers.contentType = ContentType.html;
        switch (req.uri.path) {
          case '/search':
            res.write(
              '<script>window.books=[{name:"春秋",id:27,path:"/book"}]</script>',
            );
          case '/book/27':
            res.write('<p>故事简介</p><a href="/toc">目录</a>');
          case '/toc':
            pages++;
            res.write('<script src="/toc.js"></script>');
          case '/toc.js':
            resources++;
            res.write(
              'window.parts=[{name:"前缀第一章",path:"first"},{name:"第二章",path:"second"}]',
            );
          case '/first':
            res.write('<p>第一章</p><a href="/more">下一页</a>');
          case '/second':
            res.write('<p>第二章</p><a href="/more">下一页</a>');
          case '/more':
            res.write('<p>末段</p>');
          default:
            res.statusCode = 404;
        }
        await res.close();
      }, expectedBody: (title) => '$title正文\n\n末段正文');
      expect(pages, greaterThan(0));
      expect(resources, pages);
    },
  );

  testWidgets('web field DOM is scoped to its selected row', (_) async {
    final source = parseBookSourceRecord({
      'bookSourceName': '逐行目录',
      'bookSourceUrl': 'https://rows.fixture.example/',
      'searchUrl': '/search',
      'ruleToc': {
        'chapterList': 'li',
        'chapterName': r'@webjs:document.querySelector("a").textContent',
        'chapterUrl': r'a@href@js:java.log(result)',
      },
      'ruleContent': {'content': 'article@text'},
    });
    final page = await runLegadoJob(
      LegadoJob(
        source,
        source.endpoint,
        LegadoOperation.toc,
        input: '<li><a href="/a">第一章</a></li><li><a href="/b">第二章</a></li>',
      ),
      CancellationToken(),
      webRuleResources: const {},
    );
    expect(page.chapters.map((c) => c.title), ['第一章', '第二章']);
    expect(page.chapters.map((c) => c.uri.path), ['/a', '/b']);
  });

  testWidgets(
    'web field execution requires current review even during resource replay',
    (_) async {
      const host = 'field-review.fixture.example';
      final source = parseBookSourceRecord({
        'bookSourceName': '网页提取',
        'bookSourceUrl': 'https://$host/',
        'searchUrl': '/search',
        'ruleContent': {
          'content': r'''p@text@webjs:
          typeof java === "undefined" && typeof result === "string" && window.loaded ?
          JSON.parse(result) + window.suffix : null''',
        },
      });
      final chapter = BookChapter('第一章', Uri.https(host, '/read'));
      final token = CancellationToken();
      var approved = false, revoke = false;
      await HttpOverrides.runWithHttpOverrides(
        () => withPublicationCatalogue(
          (site) async {
            final http = MediaHttpClient();
            try {
              final client = LegadoBookClient(
                DocumentClient(http),
                allowPage: (src, uri) => approved && uri.host == host,
              );
              Future<String> read() => client.text(source, chapter, token);
              await expectLater(read(), throwsFormatException);
              expect(site.requests.map((u) => u.path), ['/read']);
              approved = true;
              expect(await read(), '章名“甲”及正文');
              expect(site.requests.skip(1).map((u) => u.path), [
                '/read',
                '/same.js',
              ]);
              revoke = true;
              await expectLater(read(), throwsA(isA<RequestCancelled>()));
              expect(approved, isFalse);
            } finally {
              http.close();
            }
          },
          host: host,
          respond: (req) async {
            final res = req.response;
            res.headers.contentType = ContentType.html;
            if (req.uri.path == '/read') {
              res.write(
                '<p>章名“甲”</p><script src="/same.js"></script>'
                '<script src="https://elsewhere.example/deny.js"></script>'
                '<script>window.onload=()=>{window.loaded=typeof result==="undefined"}</script>',
              );
            } else if (req.uri.path == '/same.js') {
              if (revoke) approved = false;
              res.write('window.suffix="及正文"');
            } else {
              res.statusCode = 404;
            }
            await res.close();
          },
        ),
        _LocalNetwork(),
      );
    },
  );

  testWidgets('java.webView evaluates input HTML and guarded URL calls in isolation', (
    _,
  ) async {
    const host = 'pages.fixture.example';
    BookSource rule(String code) => parseBookSourceRecord({
      'bookSourceName': '页面正文',
      'bookSourceUrl': 'https://$host/',
      'searchUrl': '/search?q={{key}}',
      'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
      'ruleContent': {'content': '@js:$code'},
    });
    var approved = false;
    var cancelDuringLoad = false;
    final chapter = BookChapter('第一章', Uri.https(host, '/read/1'));
    final token = CancellationToken();
    await HttpOverrides.runWithHttpOverrides(
      () => withPublicationCatalogue(
        (site) async {
          final http = MediaHttpClient();
          try {
            final client = LegadoBookClient(
              DocumentClient(http),
              allowPage: (source, uri) => approved && uri.host == host,
            );
            Future<String> read(String code) =>
                client.text(rule(code), chapter, token);
            const code =
                '''const one=java.webView(result,baseUrl,"document.querySelector('p').textContent");
const two=java.webView(null,'/section',"document.querySelector('h1').textContent");
const three=java.webView(null,'/section',"document.querySelector('h2').textContent",true);
[one,two,three].join('·')''';
            expect(rule(code).needsScriptReview, isTrue);
            await expectLater(read(code), throwsFormatException);
            expect(site.requests.map((u) => u.path), ['/read/1']);
            approved = true;
            expect(await read(code), '春·夏·秋');
            expect(site.requests.skip(1).map((u) => u.path), [
              '/read/1',
              '/read/chapter.js',
              '/section',
            ]);
            for (final unsupported in [
              "java.webView(null,'https://elsewhere.example/secret',null)",
              "java.webView(null,'/form,{method:\"POST\"}',null)",
              "const open=java['webView'];open(null,'/hidden',null)",
            ]) {
              await expectLater(read(unsupported), throwsFormatException);
            }
            await expectLater(
              read("java.webView(null,'/redirect',null)"),
              throwsA(
                isA<RemoteFailure>().having(
                  (e) => e.kind,
                  'kind',
                  FailureKind.invalid,
                ),
              ),
            );
            expect(site.requests.skip(4).map((u) => u.path), [
              '/read/1',
              '/read/1',
              '/read/1',
              '/read/1',
              '/redirect',
            ]);
            const open = "java.startBrowser('/visit','untrusted');'已读'";
            const wait =
                "const r=java.startBrowserAwait('/visit','untrusted');r.url()+' '+r.body()";
            expect(rule(wait).needsScriptReview, isTrue);
            final prompts = <Uri>[];
            Future<String> interactive(
              String script, {
              bool accept = true,
              bool revoke = false,
            }) => withLegadoBrowser(rule(script).id, (
              src,
              uri,
              refetch,
              token,
            ) async {
              prompts.add(uri);
              if (revoke) approved = false;
              return accept;
            }, () => read(script));
            expect(await read(open), '已读');
            await expectLater(read(wait), throwsFormatException);
            expect(await interactive(open), '已读');
            await expectLater(
              interactive(wait, accept: false),
              throwsFormatException,
            );
            await expectLater(
              interactive(wait, revoke: true),
              throwsFormatException,
            );
            approved = true;
            for (final bad in [
              "java['startBrowserAwait']('/visit','x').body()",
              "java.startBrowserAwait('https://other.example/visit','x').body()",
              "java.startBrowserAwait('/visit','x',false).body()",
              "java.startBrowserAwait('/visit','x',true,'<p>').body()",
            ]) {
              await expectLater(interactive(bad), throwsFormatException);
            }
            expect(site.requests.where((r) => r.path == '/visit'), isEmpty);
            expect(await interactive(wait), 'https://$host/visit 公开内容');
            expect(prompts, List.filled(4, Uri.https(host, '/visit')));
            expect(
              site.requests.where((r) => r.path == '/visit'),
              hasLength(1),
            );
            cancelDuringLoad = true;
            await expectLater(
              read("java.webView(null,'/section',null)"),
              throwsA(anyOf(isA<FormatException>(), isA<RequestCancelled>())),
            );
          } finally {
            http.close();
          }
        },
        host: host,
        respond: (req) async {
          final res = req.response;
          res.headers.contentType = ContentType.html;
          switch (req.uri.path) {
            case '/read/1':
              res.write(
                '<p></p><script src="chapter.js"></script><script src="https://elsewhere.example/foreign.js"></script>',
              );
            case '/read/chapter.js':
              res.write('document.querySelector("p").textContent = "春"');
            case '/visit':
              res.write('公开内容');
            case '/section':
              if (cancelDuringLoad) approved = false;
              res.write('<h1>夏</h1><h2>秋</h2>');
            case '/redirect':
              res.statusCode = 302;
              res.headers.set(
                HttpHeaders.locationHeader,
                'https://$host/hidden',
              );
            default:
              res.statusCode = 404;
          }
          await res.close();
        },
      ),
      _LocalNetwork(),
    );
  });
}
