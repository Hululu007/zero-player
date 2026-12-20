part of 'novel_legado_native_test.dart';

void _legadoInitScope() {
  _legadoInitJson();
  for (final direct in [true, false]) {
    testWidgets(
      'script init keeps the entire returned array for ${direct ? "an exact hit" : "a list hit"}',
      (_) async {
        final source = parseBookSourceRecord({
          'bookSourceName': '详情初始化',
          'bookSourceUrl': 'https://$_directHost/',
          'searchUrl': direct ? '/book' : '/search',
          'ruleSearch': {
            'bookList': 'li',
            'name': 'a@text',
            'bookUrl': 'a@href',
          },
          'ruleBookInfo': {
            'init': r'''@js:
            const data = JSON.parse(java.ajax('/edition'));
            java.put('longValue','叶'.repeat(5000) + data.number);
            [{title:'春秋'},data]''',
            'name': r'$[0].title',
            'author': r'$[1].author',
            'intro': r'''@js:java.getString('$[1].edition')''',
            'tocUrl': r'''@js:
            if (java.get('longValue').length !== 5001) throw Error('lost local value');
            java.put('catalogEdition', result[1].number);
            result[1].path
          ''',
          },
          'ruleToc': {
            'chapterList': 'li',
            'chapterName': 'a@text',
            'chapterUrl': 'a@href',
          },
          'ruleContent': {
            'content': "p@text@js:result+java.get('catalogEdition')",
          },
        });
        var calls = 0;
        await _withDirectSource(
          source,
          (app, sent) async {
            final repo = app.books;
            final token = CancellationToken();
            final hit = await _directHit(repo, source, token);
            final book = await repo.details(hit, token);
            expect(book.author, '作者甲', reason: '$sent');
            expect(book.description, '初版');
            expect(jsonEncode(book.toJson()), isNot(contains('longValue')));
            expect(sent, [
              if (!direct) 'GET /search',
              'GET /book',
              'GET /edition',
            ]);
            final first = (await repo.chapters(book, token)).single;
            expect(first.title, '初版', reason: '$sent');
            expect(jsonEncode(first.toJson()), isNot(contains('longValue')));
            expect(sent, [
              if (!direct) 'GET /search',
              'GET /book',
              'GET /edition',
              'GET /toc/1',
            ]);
            await repo.download(book, first, token);
            expect((await repo.offlineText(book, first, token)).body, '正文1');
            final fresh = (await repo.chapters(
              book,
              token,
              refresh: true,
            )).single;
            expect(fresh.title, '修订版');
            expect(sent.skip(sent.length - 3), [
              'GET /book',
              'GET /edition',
              'GET /toc/2',
            ]);
          },
          custom: (req, _) async {
            req.response.write(switch (req.uri.path) {
              '/search' => '<li><a href="/book">春秋</a></li>',
              '/book' => '<h1>原始页</h1>',
              '/edition' => jsonEncode({
                'number': ++calls,
                'path': '/toc/$calls',
                'author': '作者甲',
                'edition': calls == 1 ? '初版' : '修订版',
              }),
              '/toc/1' => '<li><a href="/read">初版</a></li>',
              '/toc/2' => '<li><a href="/new">修订版</a></li>',
              '/read' => '<p>正文</p>',
              _ => '错误地址',
            });
          },
        );
      },
    );
  }

  testWidgets(
    'detail init fetching the directory reads each edition once and refreshes it before full download',
    (_) async {
      final source = parseBookSourceRecord({
        'bookSourceName': '全部章节',
        'bookSourceUrl': 'https://$_directHost/',
        'searchUrl': '/search',
        'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
        'ruleBookInfo': {
          'init': r'''@js:
          url=java.getString('text.全部章节@href||#listtj@a.0@href');
          html=url!=""?(baseUrl="https://direct.fixture.example"+url,java.ajax(baseUrl)):result;
          java.put('tocUrl',baseUrl);
          html''',
          'name': '.booktitle@text||#info@h1@text',
          'intro': '.intro@text',
          'tocUrl': '@get:{tocUrl}',
        },
        'ruleToc': {
          'chapterList': 'li',
          'chapterName': 'a@text',
          'chapterUrl': 'a@href',
          'updateTime': 'small@text',
        },
        'ruleContent': {'content': 'p@text'},
      });
      var count = 0;
      await _withDirectSource(
        source,
        (app, sent) async {
          final token = CancellationToken();
          final repo = app.books;
          final hit = await _directHit(repo, source, token);
          final book = await repo.details(hit, token);
          expect(book.description, '简介1');
          final chapters = await repo.chapters(book, token);
          expect(chapters.single.updatedLabel, '版本1', reason: '$sent');
          expect(sent, ['GET /search', 'GET /book', 'GET /chapters']);
          final task = app.bookDownloads.start(
            book,
            chapters,
            const BookDownloadPlan(1, 1, false, fullBook: true, retryCount: 0),
          );
          await task.done;
          expect(
            task.status,
            BookDownloadStatus.completed,
            reason: '${task.error}',
          );
          expect(
            (await repo.offlineText(book, chapters.single, token)).body,
            '第二版正文',
          );
          expect(sent.skip(3), ['GET /book', 'GET /chapters', 'GET /read']);
          expect(count, 2);
        },
        custom: (req, _) async {
          final path = req.uri.path;
          if (path == '/chapters') count++;
          req.response.write(switch (path) {
            '/search' => '<li><a href="/book">春秋</a></li>',
            '/book' => '<a href="/chapters">全部章节</a>',
            '/chapters' =>
              '<div class="booktitle">春秋</div><div class="intro">简介$count</div><li><a href="/read">第一章</a><small>版本$count</small></li>',
            '/read' => count == 2 ? '<p>第二版正文</p>' : '<p>错误版本</p>',
            _ => '错误地址',
          });
        },
      );
    },
  );

  testWidgets(
    'a catalog with its own request headers cannot consume an ordinary detail GET',
    (_) async {
      final source = parseBookSourceRecord({
        'bookSourceName': '带请求头的目录',
        'bookSourceUrl': 'https://$_directHost/',
        'searchUrl': '/search',
        'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
        'ruleBookInfo': {
          'init': "@js:java.put('path','/catalog');java.ajax('/catalog')",
          'name': 'h1@text',
          'intro': 'p@text',
          'tocUrl':
              r'''@get:{path},{"headers":{"X-Requested-With":"XMLHttpRequest"}}''',
        },
        'ruleToc': {
          'chapterList': 'li',
          'chapterName': 'a@text',
          'chapterUrl': 'a@href',
        },
        'ruleContent': {'content': 'p@text'},
      });
      await _withDirectSource(
        source,
        (app, sent) async {
          final repo = app.books;
          final token = CancellationToken();
          final hit = await _directHit(repo, source, token);
          final book = await repo.details(hit, token);
          expect(book.description, '普通页面');
          final chapters = await repo.chapters(book, token);
          expect(chapters.single.title, '实际目录');
          expect(sent, [
            'GET /search',
            'GET /book',
            'GET /catalog',
            'GET /catalog',
          ]);
        },
        custom: (req, _) async {
          req.response.write(switch (req.uri.path) {
            '/search' => '<li><a href="/book">春秋</a></li>',
            '/book' => '详情',
            '/catalog'
                when req.headers.value('X-Requested-With') ==
                    'XMLHttpRequest' =>
              '<li><a href="/read">实际目录</a></li>',
            '/catalog' =>
              '<h1>春秋</h1><p>普通页面</p><li><a href="/other">试读</a></li>',
            _ => '未知页面',
          });
        },
      );
    },
  );

  testWidgets(
    'cancellation discards dynamic init and temporary cookies require a fresh catalog response',
    (_) async {
      final source = parseBookSourceRecord({
        'bookSourceName': '临时目录',
        'bookSourceUrl': 'https://$_directHost/',
        'searchUrl': '/search',
        'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
        'ruleBookInfo': {
          'init': "@js:java.put('path','/catalog');java.ajax('/catalog')",
          'name': 'h1@text',
          'intro': 'p@text',
          'tocUrl': '@get:{path}',
        },
        'ruleToc': {
          'chapterList': 'li',
          'chapterName': 'a@text',
          'chapterUrl': 'a@href',
        },
        'ruleContent': {'content': 'p@text'},
      });
      var edition = 0;
      await _withDirectSource(
        source,
        (app, sent) async {
          final repo = app.books;
          final token = CancellationToken();
          final hit = await _directHit(repo, source, token);
          final book = await repo.details(hit, token);
          expect(book.description, '第1版');
          token.cancel();
          final next = CancellationToken();
          final reopened = await repo.chapters(book, next);
          expect(reopened.single.title, '第2版');
          expect(sent.skip(3), ['GET /book', 'GET /catalog']);
          await repo.setLegadoCookies(
            (await repo.sourceEntry(BookKind.text, source.id))!,
            true,
          );
          final fresh = await repo.chapters(book, next, refresh: true);
          expect(fresh.single.title, '第4版', reason: '$sent');
          expect(sent.skip(5), ['GET /book', 'GET /catalog', 'GET /catalog']);
        },
        custom: (req, _) async {
          if (req.uri.path == '/catalog') edition++;
          req.response.write(switch (req.uri.path) {
            '/search' => '<li><a href="/book">春秋</a></li>',
            '/book' => '详情',
            '/catalog' =>
              '<h1>春秋</h1><p>第$edition版</p><li><a href="/read">第$edition版</a></li>',
            _ => '未知页面',
          });
        },
      );
    },
  );
}

void _legadoInitJson() {
  testWidgets(
    'JSON selectors before and after an init script retain the selected object and its directory',
    (_) async {
      const input =
          '{"title":"无关外层","data":{"book_info":{"title":"春秋","toc":"/parts"},"other":0}}';
      final outputs = <String>[];
      for (final init in [
        r'<js>result</js>$.data.book_info',
        r'<js>JSON.parse(result)</js>$.data.book_info',
        r'$.data<js>result.book_info</js>',
        r'<js>JSON.parse(result)</js>$.data<js>result.book_info</js>',
        r'$.data.book_info<js>[result]</js>$[0]',
      ]) {
        final source = parseBookSourceRecord({
          'bookSourceName': '详情对象',
          'bookSourceUrl': 'https://$_directHost/',
          'searchUrl': '/search',
          'ruleSearch': {
            'bookList': 'li',
            'name': 'a@text',
            'bookUrl': 'a@href',
          },
          'ruleBookInfo': {
            'init': init,
            'name': r'$.title',
            'tocUrl': r'$.toc',
          },
          'ruleToc': {
            'chapterList': 'li',
            'chapterName': 'text',
            'chapterUrl': 'a@href',
          },
          'ruleContent': {'content': 'article@text'},
        });
        final uri = source.endpoint.resolve('/book');
        final token = CancellationToken();
        final detail = await runLegadoJob(
          LegadoJob(source, uri, LegadoOperation.details, input: input),
          token,
        );
        final book = detail.books.single;
        final toc = await runLegadoJob(
          LegadoJob(
            source,
            uri,
            LegadoOperation.toc,
            book: book,
            input: input,
            preparedDetails: detail.preparedDetails,
          ),
          token,
        );
        outputs.add('${book.title} ${toc.links.join()}');
      }
      expect(outputs, List.filled(5, '春秋 https://$_directHost/parts'));
    },
  );
}
