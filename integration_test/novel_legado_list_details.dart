part of 'novel_legado_native_test.dart';

BookSource _listDetailSource({bool link = false}) => parseBookSourceRecord({
  'bookSourceName': '逐本补充书目信息',
  'bookSourceUrl': 'https://$_directHost/',
  'searchUrl': '/search?name={{key}}',
  'ruleSearch': {
    'bookList': 'li',
    'name': 'a@text',
    'bookUrl': link
        ? 'a@data-meta<js>java.ajax(result)</js>strong@data-book'
        : 'a@href',
    'author': 'a@data-meta<js>java.ajax(result)</js>strong@text',
    'lastChapter': 'a@data-meta<js>java.ajax(result)</js>p@text',
    'intro': 'a@data-meta<js>java.ajax(result)</js>em@text',
  },
  'ruleToc': {
    'chapterList': 'main a',
    'chapterName': 'text',
    'chapterUrl': 'href',
  },
  'ruleContent': {'content': 'article@text'},
});

void _legadoListDetails() {
  testWidgets(
    'one lookup per unique book across fields, missing extras keep the original searchable book',
    (_) async {
      final source = _listDetailSource();
      const total = 24;
      var active = 0, peak = 0;
      final bad = <int, String>{
        4: '/meta/404',
        5: 'https://other.fixture.example/offsite',
        6: '/logout',
        7: '/meta/redirect',
        8: '/meta/secret?access_token=value',
        9: '/form,{"method":"POST","body":"x=1"}',
        10: '/meta/1',
      };
      await _withDirectSource(
        source,
        (app, sent) async {
          expect(source.needsScriptReview, isTrue);
          final errors = <String>[];
          final repo = app.books;
          final found = await repo.find(
            BookKind.text,
            '春秋',
            CancellationToken(),
            sourceId: source.id,
            onSourceFailure: (_, e) => errors.add('$e'),
          );
          expect(found.books, hasLength(total), reason: '$errors $sent');
          expect(errors, isEmpty);
          final byPath = {for (final book in found.books) book.uri.path: book};
          for (var i = 1; i <= total; i++) {
            final book = byPath['/book/$i']!;
            final skip = (bad.containsKey(i) && i != 10) || i > 21;
            final page = i == 10 ? 1 : i;
            expect(book.author, skip ? '' : '作者$page', reason: '$i $sent');
            expect(book.latestChapter, skip ? '' : '卷$page', reason: '$i');
            expect(book.description, skip ? '' : '简介$page', reason: '$i');
          }
          expect(peak, inInclusiveRange(1, 3));
          expect(sent.first, 'GET /search');
          expect(
            sent.skip(1),
            unorderedEquals([
              for (var i = 1; i <= 21; i++)
                if (!bad.containsKey(i)) 'GET /meta/$i',
              'GET /meta/404',
              'GET /meta/redirect',
            ]),
          );
          final book = byPath['/book/4']!;
          final opening = CancellationToken();
          final chapters = await repo.chapters(book, opening);
          expect(chapters.single.uri.path, '/chapter/4');
          final task = app.bookDownloads.start(
            book,
            chapters,
            const BookDownloadPlan(1, 1, false, retryCount: 0),
          );
          await task.done;
          expect(task.status, BookDownloadStatus.completed, reason: task.error);
          expect(
            (await repo.offlineText(book, chapters.single, opening)).body,
            contains('书目补充失败仍能阅读'),
          );
          await repo.setSourcesEnabled(BookKind.text, {source.id}, false);
          await repo.setSourcesEnabled(BookKind.text, {source.id}, true);
          sent.clear();
          await repo.find(
            BookKind.text,
            '春秋',
            CancellationToken(),
            sourceId: source.id,
          );
          expect(sent.where((path) => path.startsWith('GET /meta/')), isEmpty);
        },
        custom: (req, index) async {
          final path = req.uri.path;
          final res = req.response;
          if (path == '/search') {
            for (var i = 1; i <= total; i++) {
              final extra = bad[i] ?? '/meta/$i';
              res.write(
                '<li><a href="/book/$i" data-meta=\'$extra\'>春秋$i</a></li>',
              );
            }
          } else if (path.startsWith('/meta/')) {
            if (++active > peak) peak = active;
            try {
              final id = req.uri.pathSegments.last;
              if (id == '404') {
                res.statusCode = 404;
              } else if (id == 'redirect') {
                res.statusCode = 302;
                res.headers.set('Location', '/should-not-visit');
              } else {
                await Future<void>.delayed(
                  Duration(milliseconds: index.isOdd ? 5 : 27),
                );
                res.write('<strong>作者$id</strong><p>卷$id</p><em>简介$id</em>');
              }
            } finally {
              active--;
            }
          } else if (path == '/book/4') {
            res.write('<main><a href="/chapter/4">第四章</a></main>');
          } else if (path == '/chapter/4') {
            res.write('<article>${'书目补充失败仍能阅读。' * 10}</article>');
          } else {
            res.statusCode = 404;
          }
        },
      );
    },
  );

  testWidgets(
    'lookup-dependent links skip failed rows and keep unrelated results in order',
    (_) async {
      final source = _listDetailSource(link: true);
      await _withDirectSource(
        source,
        (app, sent) async {
          final failures = <String>[];
          final found = await app.books.find(
            BookKind.text,
            '春秋',
            CancellationToken(),
            sourceId: source.id,
            onSourceFailure: (_, e) => failures.add('$e'),
          );
          expect(found.books.map((b) => b.uri.path), [
            '/work/1',
            '/work/3',
            '/work/4',
            '/work/5',
          ], reason: '$sent $failures');
          expect(sent, hasLength(6));
        },
        custom: (req, index) async {
          if (req.uri.path == '/search') {
            for (var i = 1; i <= 5; i++) {
              req.response.write('<li><a data-meta="/info/$i">春秋$i</a></li>');
            }
          } else if (req.uri.path == '/info/2') {
            req.response.statusCode = 404;
          } else {
            final id = req.uri.pathSegments.last;
            req.response.write('<strong data-book="/work/$id">作者$id</strong>');
          }
        },
      );
    },
  );

  testWidgets(
    'discovery respects the expansion policy and the selected row rules',
    (_) async {
      final source = parseBookSourceRecord({
        'bookSourceName': '发现书目',
        'bookSourceUrl': 'https://$_directHost/',
        'exploreUrl': '文学::/list',
        'ruleExplore': {
          'bookList': 'li',
          'name': 'a@text',
          'bookUrl': 'a@href',
          'author': 'a@href<js>java.ajax(result)</js>b@text',
        },
        'ruleContent': {'content': 'article@text'},
      });
      await _withDirectSource(
        source,
        (app, sent) async {
          expect(source.legado!.listRequests, {'explore'});
          final category = source.legado!.categories.single;
          Future<List<Book>> page(bool expand) async =>
              (await app.books.client.discover(
                source,
                CancellationToken(),
                category: category,
                allowDiscoveryNetworkExpansion: expand,
              )).books;
          final filtered = await page(false);
          expect(filtered, hasLength(5));
          expect(filtered.map((b) => b.author), everyElement(''));
          expect(sent, ['GET /list']);
          sent.clear();
          final enabled = await page(true);
          expect(enabled.map((b) => b.author), [
            for (var i = 1; i <= 5; i++) '作者$i',
          ]);
          expect(sent, hasLength(6));
        },
        custom: (req, _) async {
          if (req.uri.path == '/list') {
            for (var i = 1; i <= 5; i++) {
              req.response.write('<li><a href="/work/$i">春秋$i</a></li>');
            }
          } else {
            req.response.write('<b>作者${req.uri.pathSegments.last}</b>');
          }
        },
      );
    },
  );
}
