part of 'novel_legado_native_test.dart';

BookSource _headerSource(String rule) => parseBookSourceRecord({
  'bookSourceUrl': 'https://catalogue.fixture.example/',
  'bookSourceName': '公开目录',
  'header': rule,
  'searchUrl': '/search?q={{key}},{"headers":{"user-agent":"Search/1"}}',
  'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
  'ruleBookInfo': {'tocUrl': '#toc@href'},
  'ruleToc': {
    'chapterList': 'ol a',
    'chapterName': 'text',
    'chapterUrl': 'href',
  },
  'ruleContent': {'content': 'p@text', 'nextContentUrl': 'a@href'},
});

void _legadoHeaders() {
  if (Platform.isWindows) {
    testWidgets(
      'the local catalog runs public header programs without page access',
      (_) async {
        _originalRule('sma.yueyouxs.com', 'HUAWEIPCT');
        final token = CancellationToken();
        var total = 0, skipped = 0, produced = 0, unavailable = 0, invalid = 0;
        for (final row in _originalSources!) {
          if (!const {
            '0',
            '',
            'text',
          }.contains('${row['bookSourceType'] ?? 0}')) {
            continue;
          }
          final raw = row['header'];
          if (raw is! String ||
              !RegExp(r'^\s*(@js:|<js>)', caseSensitive: false).hasMatch(raw)) {
            continue;
          }
          total++;
          BookSource source;
          try {
            source = parseBookSourceRecord(row, stageSearchSites: true);
          } on FormatException {
            unavailable++;
            continue;
          }
          if (source.legado!.skippedHeader) {
            skipped++;
            expect(source.legado!.headerScript, isEmpty);
            continue;
          }
          expect(source.needsScriptReview, isTrue);
          try {
            final page = await runLegadoJob(
              LegadoJob(source, source.endpoint, LegadoOperation.sourceHeaders),
              token,
            );
            if (page.headers.isEmpty) {
              invalid++;
              continue;
            }
            for (final name in page.headers.keys) {
              expect(
                name,
                isIn([
                  'User-Agent',
                  'Referer',
                  'Origin',
                  'Accept',
                  'Accept-Language',
                ]),
              );
              if (name == 'Referer' || name == 'Origin') {
                expect(
                  Uri.parse(page.headers[name]!).origin,
                  source.endpoint.origin,
                );
              }
            }
            produced++;
          } on FormatException {
            invalid++;
          }
        }
        debugPrint(
          'Header catalog total $total, public $produced, skipped $skipped, invalid $invalid, unavailable $unavailable',
        );
        expect(produced, greaterThanOrEqualTo(30));
        expect(total, produced + invalid + skipped + unavailable);
      },
    );
  }

  testWidgets(
    'source header programs accept maps and strings and filter results before transport',
    (_) async {
      final token = CancellationToken();
      Future<Map<String, String>> resolve(String code) async {
        final source = _headerSource(code);
        final result = await runLegadoJob(
          LegadoJob(source, source.endpoint, LegadoOperation.sourceHeaders),
          token,
        );
        return result.headers;
      }

      final original = Platform.isWindows
          ? _originalRule('sma.yueyouxs.com', 'HUAWEIPCT')['header'] as String
          : '<js>(()=>{var ua="Mozilla/5.0 HUAWEIPCT";return JSON.stringify({"User-Agent":ua});})()</js>';
      expect((await resolve(original))['User-Agent'], contains('HUAWEIPCT'));
      final web = Platform.isWindows
          ? _originalRule('69shux.co', 'java.getWebViewUA()')['header']
                as String
          : '@js:JSON.stringify({"User-Agent":java.getWebViewUA(),"Referer":baseUrl})';
      final actual = await resolve(web);
      expect(actual['User-Agent'], 'Mozilla/5.0');
      expect(actual['Referer'], 'https://catalogue.fixture.example/');
      expect(
        await resolve(r'''@js:({
       'Host':'invalid.example','Origin':'https://other.example',
       'Referer': source.getKey()+'books/?q=private#anchor',
       'Accept-Language':'zh-CN','User-Agent':'bad\r\nother: value',
       'X-Requested-With':'discard', ['Coo'+'kie']:'discard',
       'Accept':'text/plain'
    })'''),
        {
          'Referer': 'https://catalogue.fixture.example/books/',
          'Accept-Language': 'zh-CN',
          'Accept': 'text/plain',
        },
      );
    },
  );
  testWidgets(
    'approved headers reach search, directory and offline pages with URL overrides',
    (_) async {
      final temp = await VerifiedTempDirectory.create('legado-headers-');
      final token = CancellationToken();
      final received = <(String, String?, String?)>[];
      const rule = r'''<js>
      var defaults = { "User-Agent": "Book/1", "Referer":source.bookSourceUrl+"public/" };
      JSON.stringify(defaults)
    </js>''';
      final source = _headerSource(rule);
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
                await repo.importSources([
                  source,
                ], subscription: _batchSubscription);
                final entry = (await repo.sourceEntry(
                  BookKind.text,
                  source.id,
                ))!;
                expect(entry.rulesReviewed, isFalse);
                expect(entry.enabled, isFalse);
                expect(entry.source.legado!.cautions.join(), contains('请求头脚本'));
                expect(site.requests, isEmpty);
                await repo.setSourcesEnabled(
                  BookKind.text,
                  {source.id},
                  true,
                  reviewed: [entry],
                );
                final errors = <String>[];
                final hits = await repo.find(
                  BookKind.text,
                  '春秋',
                  token,
                  sourceId: source.id,
                  onSourceFailure: (_, e) => errors.add(e.toString()),
                );
                expect(hits.books, hasLength(1), reason: errors.join(','));
                final book = hits.books.single;
                final chapters = await repo.chapters(book, token);
                expect(chapters.single.request, isEmpty);
                await repo.download(book, chapters.single, token);
                final body = await repo.offlineText(
                  book,
                  chapters.single,
                  token,
                );
                expect(body.body, '上篇\n\n下篇');
                const referer = 'https://catalogue.fixture.example/public/';
                expect(received, [
                  ('/search', 'Search/1', referer),
                  for (final path in ['/book', '/toc', '/first', '/part'])
                    (path, 'Book/1', referer),
                ]);
                await repo.importSources([
                  _headerSource(rule.replaceAll('Book/1', 'Book/2')),
                ], subscription: _batchSubscription);
                final changed = (await repo.sourceEntry(
                  BookKind.text,
                  source.id,
                ))!;
                expect(changed.rulesReviewed, isFalse);
                expect(changed.enabled, isFalse);
                expect(site.requests, hasLength(5));
              } finally {
                await app.close();
              }
            },
            respond: (req) async {
              received.add((
                req.uri.path,
                req.headers.value('user-agent'),
                req.headers.value('referer'),
              ));
              req.response.headers.contentType = ContentType.html;
              req.response.write(switch (req.uri.path) {
                '/search' => '<li><a href="/book">春秋</a></li>',
                '/book' => '<a href="/toc" id="toc">目录</a>',
                '/toc' => '<ol><li><a href="/first">第一章</a></li></ol>',
                '/first' => '<p>上篇</p><a href="/part">下一页</a>',
                '/part' => '<p>下篇</p>',
                _ => '',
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
    'faulty and network-dependent headers fall back without side requests',
    (_) async {
      await HttpOverrides.runWithHttpOverrides(
        () => withPublicationCatalogue((site) async {
          final http = MediaHttpClient();
          try {
            final token = CancellationToken();
            var allowed = true;
            final client = LegadoBookClient(
              DocumentClient(http),
              allowPage: (s, u) => allowed && s.endpoint.origin == u.origin,
            );
            final s = _headerSource(
              '@js:java.ajax("/more");JSON.stringify({"Accept":"test"})',
            );
            expect(await client.publicHeaders(s, s.endpoint, token), isEmpty);
            final invalid = _headerSource('<js>noSuchFunction()</js>');
            expect(
              await client.publicHeaders(invalid, invalid.endpoint, token),
              isEmpty,
            );
            final valid = _headerSource('@js:({"Accept":"text/plain"})');
            expect(
              await client.publicHeaders(
                valid,
                Uri.https('images.example', '/'),
                token,
              ),
              isEmpty,
            );
            allowed = false;
            await expectLater(
              client.books(valid, '春秋', token),
              throwsFormatException,
            );
            expect(site.requests, isEmpty);
          } finally {
            http.close();
          }
        }),
        _LocalNetwork(),
      );
    },
  );
}
