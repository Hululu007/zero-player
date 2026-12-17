part of 'novel_legado_native_test.dart';

void _readingSite() {
  for (final relative in [false, true]) {
    final mode = relative
        ? 'relative search and stored IDs'
        : 'absolute search and computed IDs';
    testWidgets(
      'reviewed reading sites support subscription refresh and offline download with $mode',
      (_) async {
        const index = 'index.fixture.example';
        final identity = relative ? index : 'origin.fixture.example';
        const reading = 'read.fixture.example';
        const content = 'content.fixture.example';
        const replacement = 'new.fixture.example';
        final temp = await VerifiedTempDirectory.create('legado-reading-site-');
        final token = CancellationToken();
        var siteHost = reading;
        var redirect = false;
        // The two script/template chains and the nested list match the packaged
        // JSON rules. All network traffic is routed to a local HTTP fixture.
        Map record() => {
          'bookSourceName': '分站目录',
          'bookSourceUrl': 'https://$identity/',
          'searchUrl': relative
              ? '/search.aspx?key={{key}}&siteid=app2'
              : 'https://$index/search.aspx?key={{key}}&page={{page}}&siteid=app2',
          'ruleSearch': {
            'bookList': relative ? 'data' : r'$..data[*]',
            'name': relative ? r'Name@put:{id:$.Id}' : r'$.Name',
            'author': relative ? 'Author' : r'$.Author',
            'bookUrl':
                r'''<js>java.put('cid',Math.floor({{$.Id}}/1000)+1)</js>https://''' +
                siteHost +
                r'/BookFiles/Html/{{result}}/{{$.Id}}/info.html',
          },
          'ruleBookInfo': relative
              ? {
                  'init': 'data',
                  'name': 'Name',
                  'intro': 'Desc',
                  'tocUrl':
                      'https://$siteHost/BookFiles/Html/@get:{cid}/@get:{id}/index.html',
                }
              : {
                  'name': r'$.data.Name@put:{bid:$.data.Id}',
                  'intro': r'$.data.Desc',
                  'tocUrl':
                      r'''<js>java.put('cid',Math.floor({{$.data.Id}}/1000)+1)</js>https://''' +
                      siteHost +
                      r'/BookFiles/Html/{{result}}/{{$.data.Id}}/index.html',
                },
          'ruleToc': {
            'chapterList': relative
                ? 'data.list[*].list[*]'
                : r'$..list[*].list[*]',
            'chapterName': relative ? 'name' : r'$.name',
            'chapterUrl': relative
                ? 'https://$content'
                      r'/BookFiles/Html/@get:{cid}/@get:{id}/{{$.id}}.html'
                : 'https://$content'
                      r'/BookFiles/Html/@get:{cid}/@get:{bid}/{{$.id}}.html',
          },
          'ruleContent': {
            'content': relative ? 'data.content' : r'$.data.content',
          },
        };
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
                    'https://catalogue.fixture.example/list',
                    token,
                  )).parsed.sources.single;
                  final source = await refresh();
                  Future<BookSourceEntry> entry() async =>
                      (await repo.sourceEntry(BookKind.text, source.id))!;
                  final original = await entry();
                  expect(original.enabled, isFalse);
                  expect(original.rulesReviewed, isFalse);
                  expect(
                    legadoReviewReasons(original).join(),
                    allOf(
                      contains(identity),
                      contains(index),
                      contains(reading),
                      contains(content),
                    ),
                  );
                  final failures = <String>[];
                  Future<List<Book>> find() async => (await repo.find(
                    BookKind.text,
                    '春秋',
                    token,
                    sourceId: source.id,
                    onSourceFailure: (_, e) => failures.add(e.toString()),
                  )).books;
                  await repo.setSourcesEnabled(BookKind.text, {
                    source.id,
                  }, true);
                  expect(await find(), isEmpty);
                  expect(site.requests.map((u) => u.path), ['/list']);
                  await repo.setSourcesEnabled(BookKind.text, {
                    source.id,
                  }, false);
                  // A one-off test authorizes these sites only within its probe.
                  await repo.probe(
                    source,
                    '春秋',
                    token,
                    reviewedSearch: await entry(),
                  );
                  expect((await entry()).health, startsWith('可用'));
                  expect((await entry()).rulesReviewed, isFalse);
                  expect((await entry()).enabled, isFalse);
                  Future<void> approve() async {
                    await repo.setSourcesEnabled(
                      BookKind.text,
                      {source.id},
                      true,
                      reviewed: [await entry()],
                    );
                    expect((await entry()).rulesReviewed, isTrue);
                  }

                  await approve();
                  failures.clear();
                  final hits = await find();
                  expect(hits, hasLength(1), reason: failures.join(', '));
                  final book = await repo.details(hits.single, token);
                  expect(
                    book.uri,
                    Uri.parse(
                      'https://$reading/BookFiles/Html/2/1123/info.html',
                    ),
                  );
                  expect(book.description, '介绍');
                  final chapters = await repo.chapters(book, token);
                  expect(chapters.map((c) => c.title), ['第一章', '第二章']);
                  final part = BookChapter.fromJson(chapters.last.toJson());
                  expect(
                    part.uri,
                    Uri.parse('https://$content/BookFiles/Html/2/1123/8.html'),
                  );
                  const plan = BookDownloadPlan(
                    1,
                    2,
                    false,
                    fullBook: true,
                    retryCount: 0,
                  );
                  final task = services.bookDownloads.start(
                    book,
                    chapters,
                    plan,
                  );
                  await task.done;
                  expect(
                    task.status,
                    BookDownloadStatus.completed,
                    reason: task.error,
                  );
                  expect(
                    task.savedChapterIds,
                    containsAll(chapters.map((c) => c.id)),
                  );
                  expect(site.requests.last.host, content);
                  final count = site.requests.length;
                  expect(
                    (await repo.offlineText(book, part, token)).body,
                    '第二章正文',
                  );
                  expect(
                    (await repo.offlineText(book, chapters.first, token)).body,
                    contains('山村上空'),
                  );
                  expect(site.requests, hasLength(count));
                  final resumed = services.bookDownloads.start(
                    book,
                    chapters,
                    plan,
                  );
                  await resumed.done;
                  expect(
                    resumed.status,
                    BookDownloadStatus.completed,
                    reason: resumed.error,
                  );
                  // Full-book mode verifies the current catalogue before
                  // reusing saved chapters; it must not fetch the bodies again.
                  expect(site.requests.skip(count).map((u) => u.path), [
                    '/BookFiles/Html/2/1123/info.html',
                    '/BookFiles/Html/2/1123/index.html',
                  ]);
                  if (!relative) {
                    expect(
                      site.requests.where((u) => u.host == identity),
                      isEmpty,
                    );
                  }
                  expect(
                    site.requests.where((u) => u.host == index),
                    isNotEmpty,
                  );
                  expect(
                    site.requests
                        .where((u) => u.host == index)
                        .every((u) => u.path == '/search.aspx'),
                    isTrue,
                  );
                  redirect = true;
                  await expectLater(
                    repo.chapters(book, token, refresh: true),
                    throwsA(isA<Exception>()),
                  );
                  expect(
                    site.requests.where((u) => u.path == '/forbidden'),
                    isEmpty,
                  );
                  redirect = false;
                  siteHost = replacement;
                  final changed = await refresh();
                  expect(changed.id, source.id);
                  expect(changed.endpoint.host, replacement);
                  expect((await entry()).enabled, isFalse);
                  expect((await entry()).rulesReviewed, isFalse);
                  await expectLater(
                    repo.setSourcesEnabled(
                      BookKind.text,
                      {source.id},
                      true,
                      reviewed: [original],
                    ),
                    throwsA(isA<Exception>()),
                  );
                  expect(
                    site.requests.where((u) => u.host == replacement),
                    isEmpty,
                  );
                  await approve();
                  final fresh = (await find()).single;
                  expect(fresh.uri.host, replacement);
                  expect(
                    (await repo.chapters(fresh, token)).last.uri.host,
                    content,
                  );
                  expect(site.requests.last.host, replacement);
                } finally {
                  await services.close();
                }
              },
              extraHosts: {index, reading, replacement, identity, content},
              respond: (req) async {
                final target = req.response;
                target.headers.contentType = ContentType.json;
                if (redirect && req.uri.path.endsWith('/info.html')) {
                  target.statusCode = 302;
                  target.headers.set(
                    HttpHeaders.locationHeader,
                    'https://$identity/forbidden',
                  );
                } else {
                  target.write(switch (req.uri.path) {
                    '/list' => jsonEncode([record()]),
                    '/search.aspx' =>
                      '{"data":[{"Id":1123,"Name":"春秋","Author":"作者甲"}]}',
                    '/BookFiles/Html/2/1123/info.html' =>
                      '{"data":{"Id":1123,"Name":"春秋","Desc":"介绍"}}',
                    '/BookFiles/Html/2/1123/index.html' =>
                      '{"data":{"list":[{"list":[{"name":"第一章","id":7},{"name":"第二章","id":8}]}]}}',
                    '/BookFiles/Html/2/1123/7.html' =>
                      '{"data":{"content":"春日的清晨，山村上空还飘着薄薄的雾。少年推开木门，远处的钟声正顺着河流传来，他背好书袋，踏上了通往学堂的小路。"}}',
                    '/BookFiles/Html/2/1123/8.html' =>
                      '{"data":{"content":"第二章正文"}}',
                    _ => '{}',
                  });
                }
                await target.close();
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
}
