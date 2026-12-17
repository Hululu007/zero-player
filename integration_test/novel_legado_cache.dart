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
