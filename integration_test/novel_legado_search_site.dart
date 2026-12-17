part of 'novel_legado_native_test.dart';

void _searchSite() {
  testWidgets(
    'separate search site approval covers only the reviewed subscription revision',
    (_) async {
      final temp = await VerifiedTempDirectory.create('legado-search-site-');
      final token = CancellationToken();
      const origin = 'https://catalogue.fixture.example';
      const index = 'index.fiction.example';
      var revision = 1;
      var redirect = false;
      final sent = <String>[];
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
                Future<BookSource> refresh() async => (await repo.subscribe(
                  '$origin/list.json',
                  token,
                )).parsed.sources.single;
                final source = await refresh();
                expect(source.declaredLegadoSearch?.host, index);
                Future<BookSourceEntry> entry() async =>
                    (await repo.sourceEntry(BookKind.text, source.id))!;
                expect((await entry()).enabled, isFalse);
                final errors = <String>[];
                Future<List<Book>> find() async => (await repo.find(
                  BookKind.text,
                  '春&秋',
                  token,
                  sourceId: source.id,
                  searchPages: {source.id: 2},
                  onSourceFailure: (_, err) => errors.add(err.toString()),
                )).books;
                await repo.setSourcesEnabled(BookKind.text, {source.id}, true);
                expect(await find(), isEmpty);
                expect(site.requests.map((u) => u.path), ['/list.json']);
                await repo.setSourcesEnabled(BookKind.text, {source.id}, false);
                await repo.setSourcesEnabled(
                  BookKind.text,
                  {source.id},
                  true,
                  reviewed: [await entry()],
                );
                errors.clear();
                final results = await find();
                expect(results, hasLength(1), reason: errors.join(', '));
                final book = results.single;
                expect(book.uri, Uri.parse('$origin/detail'));
                expect(book.author, '春&秋');
                expect(sent, hasLength(1));
                expect(Uri.splitQueryString(sent.single), {
                  'name': '春&秋',
                  'p': '2',
                });
                final chapter = (await repo.chapters(book, token)).single;
                await repo.download(book, chapter, token);
                expect(
                  (await repo.offlineText(book, chapter, token)).body,
                  '离线章节',
                );
                expect(site.requests.skip(1).map((u) => u.authority), [
                  index,
                  'catalogue.fixture.example',
                  'catalogue.fixture.example',
                ]);
                redirect = true;
                expect(await find(), isEmpty);
                expect(
                  site.requests.where((u) => u.path == '/redirect'),
                  isEmpty,
                );
                redirect = false;
                revision = 2;
                final changed = await refresh();
                expect(changed.id, source.id);
                expect((await entry()).enabled, isFalse);
                expect((await entry()).rulesReviewed, isFalse);
                await repo.setSourcesEnabled(BookKind.text, {source.id}, true);
                expect(await find(), isEmpty);
                expect(
                  site.requests.where((u) => u.path == '/query2'),
                  isEmpty,
                );
                revision = 3;
                expect((await refresh()).id, source.id);
                expect((await entry()).rulesReviewed, isFalse);
                await repo.setSourcesEnabled(
                  BookKind.text,
                  {source.id},
                  true,
                  reviewed: [await entry()],
                );
                final hits = await repo.find(
                  BookKind.text,
                  '剑来',
                  token,
                  sourceId: source.id,
                );
                expect(hits.books.single.uri, Uri.parse('$origin/detail'));
                expect(site.requests.last.path, '/search_%BD%A3%C0%B4.html');
              } finally {
                await services.close();
              }
            },
            extraHosts: {index},
            respond: (req) async {
              final response = req.response;
              response.headers.contentType = ContentType.html;
              switch (req.uri.path) {
                case '/list.json':
                  response.headers.contentType = ContentType.json;
                  response.write(
                    jsonEncode([
                      {
                        'bookSourceName': '异站书目',
                        'bookSourceUrl': origin,
                        'lastUpdateTime': revision,
                        'searchUrl': revision == 3
                            ? 'https://$index/search_{{key}}.html,{"charset":"GBK"}'
                            : 'https://$index/query$revision,{"method":"POST","charset":"","body":"name={{key}}&p={{page}}"}\n@js:java.put("q",key); result',
                        'ruleSearch': {
                          'bookList': 'li',
                          'name': 'a@text',
                          'author': '@get:{q}',
                          'bookUrl': 'a@href',
                        },
                        'ruleToc': {
                          'chapterList': 'a',
                          'chapterName': 'text',
                          'chapterUrl': 'href',
                        },
                        'ruleContent': {'content': 'p@text'},
                      },
                    ]),
                  );
                case '/search_%BD%A3%C0%B4.html':
                  response.write('<li><a href="/detail">剑来</a></li>');
                case '/query1':
                  sent.add(await utf8.decoder.bind(req).join());
                  if (redirect) {
                    response.statusCode = 302;
                    response.headers.set(
                      HttpHeaders.locationHeader,
                      'https://$index/redirect',
                    );
                  } else {
                    response.write(
                      '<li><a href="/detail">春&amp;秋</a></li><li><a href="https://$index/redirect">春&amp;秋</a></li>',
                    );
                  }
                case '/detail':
                  response.write('<a href="/part">第一章</a>');
                case '/part':
                  response.write('<p>离线章节</p>');
                default:
                  response.statusCode = 404;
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
