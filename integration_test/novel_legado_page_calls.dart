part of 'novel_legado_native_test.dart';

void _legadoPageCalls() {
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
