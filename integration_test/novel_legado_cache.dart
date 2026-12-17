part of 'novel_legado_native_test.dart';

// Desktop tests exercise the original, unmodified data. The full catalog is
// deliberately not packaged in the mobile test application.
List<Map>? _originalSources;
Map _originalRule(String host, String marker) {
  List<Map> read() {
    final folder = File(Platform.resolvedExecutable).parent;
    var dir = folder;
    for (var i = 0; i < 10; i++) {
      final file = File(
        '${dir.path}/assets/catalogs/books/legado/catalog.json.bz2',
      );
      if (file.existsSync()) {
        final data = BZip2Decoder().decodeBytes(file.readAsBytesSync());
        return (jsonDecode(utf8.decode(data))['records'] as List).cast<Map>();
      }
      dir = dir.parent;
    }
    throw StateError('Missing source catalog');
  }

  return (_originalSources ??= read()).firstWhere(
    (r) =>
        r['bookSourceUrl'].toString().contains(host) &&
        r.toString().contains(marker),
  );
}

void _legadoCache() {
  testWidgets(
    'book state is scoped by book and catalog walks have a strict budget',
    (_) async {
      const host = 'zhihuwenxue.com';
      final state = LegadoSourceMemory();
      final token = CancellationToken();
      var approved = true;
      final source = parseBookSourceRecord({
        'bookSourceUrl': 'https://$host',
        'bookSourceName': '目录链',
        'ruleToc': {
          'chapterList': r'''@js:
        let rows=[];
        for(let i=0;i<Number(result);i++){
          java.ajax("/p/"+i);
          rows.push("<a href='/chapter/"+i+"'>第"+i+"章</a>");
        }
        book.intro=String(rows.length)+"章";
        book.upCustomIntro();
        book.putCustomVariable("一卷");
        rows;''',
          'chapterName': 'a@text',
          'chapterUrl': 'a@href',
        },
        'ruleContent': {
          'content': r'''@js:
        let text = book.getDisplayIntro()+"·"+book.getVariable("custom")+"·"+book.getKindList().get(1);
        book.putCustomVariable(book.getCustomVariable()+"续");
        if(baseUrl.endsWith("/broken")) throw Error('bad');
        text;''',
        },
      });
      expect(source.needsScriptReview, isTrue);
      Book book(String path, [BookSource? original]) => Book(
        (original ?? source).id,
        BookKind.text,
        '样书',
        '作者',
        Uri.https(host, path),
        description: original == null ? '原文' : '',
        category: '历史,文学',
        wordCount: '2万字',
      );
      await HttpOverrides.runWithHttpOverrides(
        () => withPublicationCatalogue(
          (site) async {
            final http = MediaHttpClient();
            try {
              final client = LegadoBookClient(
                DocumentClient(http),
                scriptMemory: (s, b) => approved ? state : null,
                allowPage: (s, u) => approved && u.host == host,
              );
              final first = book('/short');
              Future<String> read(Book b, [String path = '/body']) =>
                  client.text(
                    source,
                    BookChapter('正文', Uri.https(host, path)),
                    token,
                    book: b,
                  );
              expect(await client.chapters(source, first, token), hasLength(6));
              expect(await read(first), '6章·一卷·历史');
              await expectLater(read(first, '/broken'), throwsFormatException);
              expect(await read(first), '6章·一卷续·历史');
              expect(await read(book('/other')), '原文··历史');
              final start = site.requests.length;
              await expectLater(
                client.chapters(source, book('/long'), token),
                throwsFormatException,
              );
              expect(site.requests.length - start, 13);
              approved = false;
              final denied = site.requests.length;
              await expectLater(
                client.chapters(source, first, token),
                throwsFormatException,
              );
              expect(site.requests.length - denied, 1);
              approved = true;
              if (Platform.isWindows) {
                final original = parseBookSourceRecord(
                  _originalRule(host, 'book.upCustomIntro'),
                  stageSearchSites: true,
                );
                final b = book('/original', original);
                final toc = await client.chapters(original, b, token);
                expect(toc, hasLength(10));
                expect(toc.last.uri.path, '/page/10');
                expect(
                  (await state.cache.begin()).bookValue(b.id, 'intro'),
                  contains('/page/10'),
                );
              }
            } finally {
              http.close();
            }
          },
          host: host,
          respond: (req) async {
            req.response.headers.contentType = ContentType.html;
            final path = req.uri.path;
            final n = int.tryParse(req.uri.pathSegments.last) ?? 0;
            req.response.write(switch (path) {
              '/short' => '6',
              '/long' => '13',
              '/original' => '<a href="/page/1">开始阅读</a>',
              _ =>
                '<div id="acontent"><h1>章$n</h1></div><a href="/page/${n + 1}">下一页</a>',
            });
            await req.response.close();
          },
        ),
        _LocalNetwork(),
      );
    },
  );
  testWidgets(
    'cache isolates replay, failed scripts, revision changes and disk values',
    (_) async {
      const host = 'cache.fixture.example';
      final token = CancellationToken();
      final memory = LegadoSourceMemory();
      var enabled = true;
      await HttpOverrides.runWithHttpOverrides(
        () => withPublicationCatalogue(
          (site) async {
            final http = MediaHttpClient();
            try {
              final client = LegadoBookClient(
                DocumentClient(http),
                scriptMemory: (s, b) => enabled ? memory : null,
                allowPage: (s, u) => enabled && u.host == host,
              );
              Future<String> read(String code) => client.text(
                parseBookSourceRecord({
                  'bookSourceUrl': 'https://$host',
                  'bookSourceName': '章节数据',
                  'ruleContent': {'content': '@js:$code'},
                }),
                BookChapter('第一章', Uri.https(host, '/chapter')),
                token,
              );
              const script = r'''const n=(cache.getInt("count")||0)+1;
            cache.put("count",n,60);
            cache.putMemory("latest", {name:"尾章", ids:[1,2]});
            cache.putFile("section","卷一",30);
            java.ajax("/index")+"·"+n;''';
              expect(await read(script), '目录·1');
              expect(site.requests.map((u) => u.path), ['/chapter', '/index']);
              await expectLater(
                read("cache.put('count',99);throw Error('bad')"),
                throwsFormatException,
              );
              expect(
                await read(
                  "let c=cache.getFromMemory('latest');[cache.getInt('count'),c.name,c.ids[1],cache.getFile('section')].join('·')",
                ),
                '1·尾章·2·卷一',
              );
              expect(
                await read(
                  "cache.deleteMemory('latest');cache.delete('section');cache.getFile('section')===null && cache.getFromMemory('latest')===null ? '已移除':'失败'",
                ),
                '已移除',
              );
              enabled = false;
              await expectLater(read(script), throwsFormatException);
              enabled = true;
              await expectLater(
                read("cache['get']('count')"),
                throwsFormatException,
              );
            } finally {
              http.close();
            }
          },
          host: host,
          respond: (req) async {
            req.response.headers.contentType = ContentType.html;
            req.response.write(req.uri.path == '/index' ? '目录' : '章节');
            await req.response.close();
          },
        ),
        _LocalNetwork(),
      );
    },
  );
  if (Platform.isWindows) {
    testWidgets(
      'bundled IDEJIAN latest chapter survives separate catalog request',
      (_) async {
        const host = 'wechat.idejian.com';
        final source = parseBookSourceRecord(
          _originalRule(host, 'cache.putMemory'),
          stageSearchSites: true,
        );
        final token = CancellationToken();
        final state = LegadoSourceMemory();
        await HttpOverrides.runWithHttpOverrides(
          () => withPublicationCatalogue(
            (site) async {
              final http = MediaHttpClient();
              try {
                final client = LegadoBookClient(
                  DocumentClient(http),
                  scriptMemory: (s, b) => state,
                  allowPage: (s, u) => u.host == host,
                );
                final book = Book(
                  source.id,
                  BookKind.text,
                  '样书',
                  '甲',
                  Uri.https(host, '/detail'),
                );
                final chapters = await client.chapters(source, book, token);
                expect(site.requests.map((u) => u.path), [
                  '/detail',
                  '/api/wechat/allcatalog/73',
                ]);
                expect(chapters.map((c) => c.title), ['第一章', '第二章']);
                expect(chapters.last.uri.path, '/api/wechat/book/73/2');
                expect(
                  (await state.cache.begin()).invoke('getFromMemory', [
                    'lastChapter',
                  ]),
                  isNull,
                );
              } finally {
                http.close();
              }
            },
            host: host,
            respond: (req) async {
              req.response.headers.contentType = ContentType.json;
              req.response.write(
                jsonEncode({
                  'body': req.uri.path == '/detail'
                      ? {
                          'bookInfo': {'bookId': 73},
                          'newestChapter': {
                            'lastChapter': '第二章',
                            'lastChapterUrl': '/book/73/2.html',
                          },
                        }
                      : {
                          'chapterList': [
                            {'name': '第一章', 'url': '/book/73/1.html'},
                          ],
                        },
                }),
              );
              await req.response.close();
            },
          ),
          _LocalNetwork(),
        );
      },
    );
  }
}
