part of 'novel_legado_native_test.dart';

BookSource _catalogPageSource({bool paginated = false, bool script = false}) =>
    parseBookSourceRecord({
      'bookSourceName': '书页即正文',
      'bookSourceUrl': 'https://$_directHost/',
      'searchUrl': r'''/exact,{"method":"POST","body":"q={{key}}"}''',
      'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
      'ruleBookInfo': {
        'name': 'h1@text',
        'intro': 'p@text',
        if (paginated)
          'tocUrl': r'''/index,{"method":"POST","body":"page=1"}''',
      },
      'ruleToc': {
        if (!paginated) 'preUpdateJs': 'java.refreshTocUrl();',
        'chapterList': script ? '<js>["ONE·阅读"]</js>' : 'h3',
        'chapterName': script ? '<js>"ONE·阅读"</js>' : 'text',
        if (paginated) 'nextTocUrl': 'a.next@href',
      },
      'ruleContent': {'content': 'article@text'},
    });

Future<void> _catalogPageResponse(HttpRequest req, int sequence) async {
  final body = await utf8.decoder.bind(req).join();
  final res = req.response;
  if (req.method != 'POST') {
    res.statusCode = 400;
    return;
  }
  if (req.uri.path == '/exact' && Uri.splitQueryString(body)['q'] == '春秋') {
    res.write(
      '<h1>春秋</h1><p>目录$sequence</p><h3>原文</h3><article>页面第$sequence次。${'青山绿水。' * 35}</article>',
    );
  } else if (req.uri.path == '/index' &&
      const ['page=1', 'page=2'].contains(body)) {
    final page = body.substring(5);
    res.write(
      '<h3>卷$page</h3><article>第$page卷正文，第$sequence次。${'雨后初晴。' * 28}</article>',
    );
    if (page == '1') {
      res.write(
        '''<a class="next" href='/index,{"method":"POST","body":"page=2"}'>下一页</a>''',
      );
    }
  } else {
    res.statusCode = 400;
  }
}

void _legadoCatalogPages() {
  for (final direct in [false, true]) {
    testWidgets(
      'the ${direct ? "direct" : "listed"} hit evaluates detail fields once, then refresh runs them again',
      (_) async {
        final source = parseBookSourceRecord({
          'bookSourceName': '详情变量',
          'bookSourceUrl': 'https://$_directHost/',
          'searchUrl': direct ? '/book/7' : '/search',
          'ruleSearch': {
            'bookList': '.hit',
            'name': 'a@text',
            'bookUrl': 'a@href',
          },
          'ruleBookInfo': {
            'init': '.detail',
            'name': 'h1@text',
            'author': 'b@text',
            'intro': r'''@js:
              java.put("edition",java.ajax("/edition").trim());
              book.bookUrl + " " + book.author
            ''',
            'tocUrl': r'''a@href<js>result + java.get("edition")</js>''',
          },
          'ruleToc': {
            'chapterList': 'li',
            'chapterName': 'a@text',
            'chapterUrl': 'a@href',
          },
          'ruleContent': {'content': 'article@text'},
        });
        var edition = 0;
        await _withDirectSource(
          source,
          (app, sent) async {
            final repo = app.books;
            final token = CancellationToken();
            final hit = await _directHit(repo, source, token);
            if (direct) {
              expect(hit.description, 'https://$_directHost/book/7 甲');
            }
            final book = await repo.details(hit, token);
            expect(book.variables['edition'], '1', reason: '$sent');
            final chapters = await repo.chapters(book, token);
            expect(chapters.single.title, '第一卷1', reason: '$sent');
            expect(sent, [
              if (!direct) 'GET /search',
              'GET /book/7',
              'GET /edition',
              'GET /contents/1',
            ]);
            final updated = await repo.chapters(book, token, refresh: true);
            expect(updated.single.title, '第一卷2');
            expect(sent.skip(sent.length - 3), [
              'GET /book/7',
              'GET /edition',
              'GET /contents/2',
            ]);
          },
          custom: (req, _) async {
            req.response.write(switch (req.uri.path) {
              '/search' => '<div class="hit"><a href="/book/7">春秋</a></div>',
              '/book/7' =>
                '<a href="/wrong">其他</a><section class="detail"><h1>春秋</h1><b>甲</b><a href="/contents/">目录</a></section>',
              '/edition' => '${++edition}',
              '/contents/1' ||
              '/contents/2' => '<li><a href="/chapter">第一卷$edition</a></li>',
              _ => '未知地址',
            });
          },
        );
      },
    );
  }

  testWidgets(
    'a reversed catalog gives the last chapter a public first chapter boundary before prefetch',
    (_) async {
      final source = parseBookSourceRecord({
        'bookSourceName': '倒序分页',
        'bookSourceUrl': 'https://$_directHost/',
        'searchUrl': '/search?q={{key}}',
        'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
        'ruleToc': {
          'chapterList': '-a',
          'chapterName': 'text',
          'chapterUrl': 'href',
        },
        'ruleContent': {
          'content': 'article@text',
          'nextContentUrl': r'''@js:
          if (nextChapterUrl !== 'https://direct.fixture.example/first') throw Error('wrong first chapter');
          page === 1 ? ['/last/2', '/last/3', '/first','/after'] : []
        ''',
        },
      });
      await _withDirectSource(
        source,
        (app, sent) async {
          final book = Book(
            source.id,
            BookKind.text,
            '归来',
            '',
            source.endpoint.resolve('/list'),
          );
          final token = CancellationToken();
          final chapters = await app.books.chapters(book, token);
          expect(chapters.map((c) => c.title), ['首章', '尾章']);
          await app.books.download(book, chapters.last, token);
          final offline = await app.books.offlineText(
            book,
            chapters.last,
            token,
          );
          expect(offline.body, '最终章第一段\n\n最终章第2段\n\n最终章第3段');
          expect(
            sent,
            unorderedEquals([
              'GET /list',
              'GET /last',
              'GET /last/2',
              'GET /last/3',
            ]),
          );
        },
        custom: (req, index) async {
          final path = req.uri.path;
          if (path == '/list') {
            req.response.write('<a href="/last">尾章</a><a href="/first">首章</a>');
          } else if (path.startsWith('/last')) {
            final page = path == '/last' ? '一' : path.split('/').last;
            req.response.write('<article>最终章第$page段</article>');
          } else {
            req.response.statusCode = 404;
          }
        },
      );
    },
  );

  testWidgets(
    'script title uses the search form once through detail, TOC, content and the isolated probe',
    (_) async {
      final site = _catalogPageSource(script: true);
      await _withDirectSource(site, (app, sent) async {
        final repo = app.books;
        final hit = await _directHit(repo, site, CancellationToken());
        final open = CancellationToken();
        final book = await repo.details(hit, open);
        final chapters = await repo.chapters(book, open);
        final item = chapters.single;
        expect(item.title, 'ONE·阅读');
        expect(item.uri, book.uri);
        expect(item.request, book.request);
        expect(
          (await repo.readText(book, item, CancellationToken())),
          contains('页面第1次'),
          reason: '$sent',
        );
        expect(sent, ['POST /exact']);
        await repo.download(book, item, open);
        expect(sent, ['POST /exact', 'POST /exact']);
        expect(
          (await repo.offlineText(book, item, open)).body,
          contains('页面第2次'),
        );
        await repo.probe(site, '春秋', CancellationToken());
        expect(
          (await repo.sourceEntry(BookKind.text, site.id))!.health,
          startsWith('可用'),
        );
        expect(sent, List.filled(3, 'POST /exact'));
      }, custom: _catalogPageResponse);
    },
  );
  testWidgets(
    'a full download refreshes the two form pages once then uses their verified responses offline',
    (_) async {
      final source = _catalogPageSource(paginated: true);
      await _withDirectSource(source, (app, sent) async {
        final repo = app.books;
        final hit = await _directHit(repo, source, CancellationToken());
        final open = CancellationToken();
        final book = await repo.details(hit, open);
        final chapters = await repo.chapters(book, open);
        expect(chapters.map((c) => c.title), ['卷1', '卷2'], reason: '$sent');
        expect(chapters.map((c) => c.id).toSet(), hasLength(2));
        expect(sent, ['POST /exact', 'POST /index', 'POST /index']);
        final task = app.bookDownloads.start(
          book,
          chapters,
          const BookDownloadPlan(1, 2, false, fullBook: true, retryCount: 0),
        );
        await task.done;
        expect(
          task.status,
          BookDownloadStatus.completed,
          reason: '${task.error} $sent',
        );
        expect(sent.skip(3), ['POST /exact', 'POST /index', 'POST /index']);
        for (final (i, item) in chapters.indexed) {
          expect(item.request, contains('page=${i + 1}'));
          expect(
            (await repo.offlineText(book, item, open)).body,
            contains('第${i + 1}卷正文，第${i + 5}次'),
          );
        }
        expect(sent, hasLength(6));
      }, custom: _catalogPageResponse);
    },
  );
  testWidgets(
    'a cancelled catalogue, a restored book and a source using cookies must not reuse a page',
    (_) async {
      final site = _catalogPageSource();
      await _withDirectSource(site, (app, sent) async {
        final repo = app.books;
        final hit = await _directHit(repo, site, CancellationToken());
        final parent = CancellationToken();
        final detail = await repo.details(hit, parent);
        final part = (await repo.chapters(detail, parent)).single;
        parent.cancel();
        final token = CancellationToken();
        final before = sent.length;
        await repo.download(detail, part, token);
        expect(sent, hasLength(before + 1));
        final again = (await repo.chapters(
          detail,
          token,
          refresh: true,
        )).single;
        final copy = Book.fromJson(detail.toJson());
        await repo.download(copy, again, token);
        expect(sent, hasLength(before + 3));
        await repo.setLegadoCookies(
          (await repo.sourceEntry(BookKind.text, site.id))!,
          true,
        );
        final after = (await repo.chapters(
          detail,
          token,
          refresh: true,
        )).single;
        await repo.download(detail, after, token);
        expect(sent, hasLength(before + 5));
      }, custom: _catalogPageResponse);
    },
  );
}
