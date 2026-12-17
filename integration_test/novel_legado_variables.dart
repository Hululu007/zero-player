part of 'novel_legado_native_test.dart';

void _legadoDetailVariables() {
  testWidgets(
    'reviewed detail bodyJs passes the response edition into the book, TOC and offline chapter',
    (_) async {
      final source = parseBookSourceRecord({
        'bookSourceName': '书籍版本',
        'bookSourceUrl': 'https://$_directHost/',
        'searchUrl': '/search',
        'ruleSearch': {
          'bookList': 'li',
          'name': 'a@text',
          'bookUrl':
              r'''a@href##$##,{"bodyJs":"var data=JSON.parse(result);java.put('edition',data.edition);data.html"}''',
        },
        'ruleBookInfo': {
          'name': 'h1@text',
          'intro': "p@text@js:result+java.get('edition')",
          'tocUrl': "@js:'/toc/'+java.get('edition')",
        },
        'ruleToc': {
          'chapterList': 'li',
          'chapterName': 'a@text',
          'chapterUrl': 'a@href',
        },
        'ruleContent': {
          'content': "article@text@js:result+java.get('edition')",
        },
      });
      var edition = 0;
      await _withDirectSource(
        source,
        (app, sent) async {
          final repo = app.books;
          final token = CancellationToken();
          final hit = await _directHit(repo, source, token);
          expect(hit.request, isNot(contains('JSON.parse')));
          final book = await repo.details(hit, token);
          expect(book.description, '版本1', reason: '$sent');
          expect(book.variables['edition'], '1');
          expect(hit.variables, isNot(contains('edition')));
          final chapters = await repo.chapters(book, token);
          expect(chapters.single.title, '第一章');
          expect(sent, ['GET /search', 'GET /detail', 'GET /toc/1']);
          final restored = Book.fromJson(book.toJson());
          final next = await repo.chapters(restored, token, refresh: true);
          expect(next.single.catalogVariables['edition'], '2');
          expect(restored.variables['edition'], '1');
          final chapter = BookChapter.fromJson(next.single.toJson());
          await repo.download(restored, chapter, token);
          expect(
            (await repo.offlineText(restored, chapter, token)).body,
            '正文版本2',
          );
          expect(sent.skip(3), ['GET /detail', 'GET /toc/2', 'GET /read']);
        },
        custom: (req, _) async {
          req.response.write(switch (req.uri.path) {
            '/search' => '<li><a href="/detail">春秋</a></li>',
            '/detail' => jsonEncode({
              'edition': (++edition).toString(),
              'html': '<h1>春秋</h1><p>版本</p>',
            }),
            '/toc/1' || '/toc/2' => '<li><a href="/read">第一章</a></li>',
            '/read' => '<article>正文版本</article>',
            _ => '地址错误',
          });
        },
      );
    },
  );
}

void _legadoPageVariables() {
  _legadoDetailVariables();
  testWidgets(
    'catalog body scripts receive the previous page and publish only to the current catalog',
    (_) async {
      const host = 'page-state.fixture.example';
      const script =
          r"""java.put('before',java.get('seen'));java.put('loaded',page);result""";
      for (final indexed in [false, true]) {
        final option = ',${jsonEncode({'bodyJs': script})}';
        final selector = indexed
            ? r'''a.more@href@js:result##$##'''
            : r'''a.more@href##$##''';
        final source = parseBookSourceRecord({
          'bookSourceName': '目录分页',
          'bookSourceUrl': 'https://$host',
          'searchUrl': '/search',
          'ruleToc': {
            'chapterList': r'''@js:
              java.put('seen', java.getString('h1@text'));
              java.getElements('li')''',
            'chapterName': 'a@text',
            'chapterUrl': 'a@href',
            'updateTime':
                r"""@js:[java.get('before'),java.get('loaded'),java.get('seen')].join('/')""",
            'nextTocUrl': '$selector$option',
          },
          'ruleContent': {'content': 'p@text'},
        });
        final book = Book(
          source.id,
          BookKind.text,
          '春秋',
          '甲',
          Uri.https(host, '/one'),
          variables: const {'seen': 'start'},
        );
        await HttpOverrides.runWithHttpOverrides(
          () => withPublicationCatalogue(
            (site) async {
              final http = MediaHttpClient();
              try {
                final client = LegadoBookClient(
                  DocumentClient(http),
                  allowPage: (s, u) => s.id == source.id && u.host == host,
                );
                final chapters = await client.chapters(
                  source,
                  book,
                  CancellationToken(),
                  pageConcurrency: 3,
                );
                expect(chapters.map((c) => c.title), [
                  '一',
                  '二',
                  '三',
                ], reason: 'indexed=$indexed');
                expect(chapters.map((c) => c.updatedLabel), [
                  '//一',
                  '一/2/二',
                  '二/3/三',
                ], reason: 'indexed=$indexed');
                expect(book.variables, {'seen': 'start'});
                expect(site.requests.map((u) => u.path), [
                  '/one',
                  '/two',
                  '/three',
                ]);
              } finally {
                http.close();
              }
            },
            host: host,
            respond: (request) async {
              final path = request.uri.path;
              final heading = switch (path) {
                '/one' => '一',
                '/two' => '二',
                '/three' => '三',
                _ => '错误',
              };
              request.response.headers.contentType = ContentType.html;
              request.response.write(
                '<h1>$heading</h1><ul><li><a href="/chapter$path">$heading</a></li></ul>'
                '${path == '/one' ? '<a class="more" href="/two">下一页</a>' : ''}'
                '${(indexed ? path == '/one' : path == '/two') ? '<a class="more" href="/three">末页</a>' : ''}',
              );
              await request.response.close();
            },
          ),
          _LocalNetwork(),
        );
      }
    },
  );

  testWidgets(
    'chapter overrides fall back to book values without losing their own scope',
    (_) async {
      final source = parseBookSourceRecord({
        'bookSourceName': '章节变量',
        'bookSourceUrl': 'https://page-state.fixture.example',
        'searchUrl': '/search',
        'ruleToc': {
          'chapterList': 'li',
          'chapterName': r"""a@text@js:
          if(result==='甲')book.putVariable('choice','目录');
          chapter.putVariable('choice',result==='丙'?'':result);
          result""",
          'chapterUrl': 'a@href',
          'updateTime':
              r"""@js:[book.getVariable('choice'),chapter.getVariable('choice'),java.get('choice')].join('|')""",
        },
        'ruleContent': {
          'content': r"""@js:
          const prior = [book.getVariable('choice'),chapter.getVariable('choice'),java.get('choice')];
          chapter.putVariable('choice',null);
          prior.concat(java.get('choice'),chapter.getVariable('choice'),book.getVariable('choice')).join('|')""",
        },
      });
      final book = Book(
        source.id,
        BookKind.text,
        '春秋',
        '甲',
        source.endpoint,
        variables: const {'choice': '默认'},
      );
      final page = await runLegadoJob(
        LegadoJob(
          source,
          book.uri,
          LegadoOperation.toc,
          book: book,
          input:
              '<li><a href="/a">甲</a></li><li><a href="/b">乙</a></li><li><a href="/c">丙</a></li>',
        ),
        CancellationToken(),
      );
      expect(page.chapters.map((item) => item.updatedLabel), [
        '目录|甲|甲',
        '目录|乙|乙',
        '目录||目录',
      ]);
      final chapters = page.chapters.map(
        (chapter) => BookChapter.fromJson(chapter.forDownload().toJson()),
      );
      final values = await Future.wait(
        chapters.map((part) async {
          final parsed = await runLegadoJob(
            LegadoJob(
              source,
              part.uri,
              LegadoOperation.content,
              book: book,
              chapter: part,
              input: '<p>正文</p>',
            ),
            CancellationToken(),
          );
          return parsed.content;
        }),
      );
      expect(values, ['目录|甲|甲|目录||目录', '目录|乙|乙|目录||目录', '目录||目录|目录||目录']);
      expect(book.variables, {'choice': '默认'});
    },
  );

  testWidgets(
    'parallel chapters retain their own page variables through a failed continuation GET and offline reload',
    (_) async {
      const host = 'chapter-state.fixture.example';
      final source = parseBookSourceRecord({
        'bookSourceName': '分页变量',
        'bookSourceUrl': 'https://$host',
        'searchUrl': '/search',
        'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
        'ruleBookInfo': {'intro': 'p@text', 'tocUrl': 'a@href'},
        'ruleToc': {
          'chapterList':
              r"""@js:book.putVariable('prefix','目录');java.getElements('li')""",
          'chapterName':
              r"""a@text@js:chapter.putVariable('prefix',result);result""",
          'chapterUrl': 'a@href',
        },
        'ruleContent': {
          'content': r"""p@text@js:
          if(page===1){
            if(book.getVariable('prefix')!=='目录'||java.get('prefix')!==title)
              throw Error('catalog vs chapter');
            book.putVariable('prefix',title+'续');
            chapter.putVariable('next',title+'2');
          }else{
            if(java.get('loaded')!==title+page || java.get('next')!==title+page)
              throw Error('retry lost chapter variables');
            if(page===2)chapter.putVariable('prefix',null);
            chapter.putVariable('next',title+(page+1));
          }
          java.get('prefix')+result""",
          'nextContentUrl':
              r'''a.more@href##$##,{"bodyJs":"java.put('loaded',java.get('next'));result"}''',
        },
      });
      final counts = <String, int>{};
      final secondStarted = Completer<void>();
      var overlap = false;
      await _verifySelectorDownload(
        host,
        source,
        (request) async {
          final path = request.uri.path;
          final n = counts.update(path, (old) => old + 1, ifAbsent: () => 1);
          if (path == '/first') {
            await secondStarted.future.timeout(
              const Duration(seconds: 3),
              onTimeout: () {},
            );
            overlap = secondStarted.isCompleted;
          }
          if (path == '/second' && !secondStarted.isCompleted) {
            secondStarted.complete();
          }
          final response = request.response;
          response.headers.contentType = ContentType.html;
          if (path == '/first/2' && n == 1) {
            response.statusCode = 503;
            response.write('暂时不可用');
          } else {
            response.write(switch (path) {
              '/search' => '<li><a href="/book">春秋</a></li>',
              '/book' => '<p>故事简介</p><a href="/toc">目录</a>',
              '/toc' =>
                '<li><a href="/first">第一章</a></li><li><a href="/second">第二章</a></li>',
              '/first' ||
              '/second' => '<p>开头</p><a class="more" href="$path/2">续</a>',
              '/first/2' ||
              '/second/2' => '<p>中段</p><a class="more" href="3">续</a>',
              '/first/3' || '/second/3' => '<p>结尾</p>',
              _ => '错误地址',
            });
          }
          await response.close();
        },
        retryCount: 1,
        expectedBody: (t) => '$t开头\n\n$t续中段\n\n$t续结尾',
      );
      expect(overlap, isTrue);
      for (final chapter in ['first', 'second']) {
        expect(counts['/$chapter'], 1);
        expect(counts['/$chapter/2'], chapter == 'first' ? 2 : 1);
        expect(counts['/$chapter/3'], 1);
      }
    },
  );

  testWidgets(
    'large page lists are available to following rules only in this job',
    (_) async {
      final source = parseBookSourceRecord({
        'bookSourceName': '长目录',
        'bookSourceUrl': 'https://page-state.fixture.example',
        'searchUrl': '/search',
        'ruleToc': {
          'chapterList': r'''@js:
          const pages=Array.from({length:180},(_,i)=>"/catalog/"+String(i+2)+"/long-directory-address");
          java.put("页",pages.join("\n"));
          java.put("标签",java.get("页"));
          java.getElements('li')''',
          'nextTocUrl': r'''@js:
            java.put('标签',java.get('标签')===java.get('页')?'春秋':'错误');
            java.get('页')''',
          'chapterName': 'a@text',
          'chapterUrl': 'a@href',
          'updateTime': r'''@js:
          const all=book.getVariable('页');
          [java.get('标签'),java.get('页')===all,all.split("\n").length].join('/')''',
        },
        'ruleContent': {'content': 'p@text'},
      });
      final page = await runLegadoJob(
        LegadoJob(
          source,
          source.endpoint,
          LegadoOperation.toc,
          book: Book(source.id, BookKind.text, '春秋', '甲', source.endpoint),
          input: '<li><a href="/a">甲</a></li><li><a href="/b">乙</a></li>',
        ),
        CancellationToken(),
      );
      expect(page.links, hasLength(180));
      expect(page.links.first, '/catalog/2/long-directory-address');
      expect(page.links.last, '/catalog/181/long-directory-address');
      expect(page.variables, {'标签': '春秋'});
      expect(page.chapters.map((c) => c.updatedLabel), [
        '春秋/true/180',
        '春秋/true/180',
      ]);
      for (final chapter in page.chapters) {
        expect(
          jsonEncode(chapter.toJson()),
          isNot(contains('long-directory-address')),
        );
      }
    },
  );
}
