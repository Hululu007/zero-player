part of 'novel_legado_native_test.dart';

void _legadoPageCalls() {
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
