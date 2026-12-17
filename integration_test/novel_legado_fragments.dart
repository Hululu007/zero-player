part of 'novel_legado_native_test.dart';

void _legadoFragments() {
  testWidgets('script rows keep the attribute of a single serialized chapter', (
    _,
  ) async {
    const host = 'row.fixture.example';
    final origin = Uri.https(host, '/book/21');
    for (final nodes in [false, true]) {
      final source = parseBookSourceRecord({
        'bookSourceName': '单篇正文',
        'bookSourceUrl': 'https://$host',
        'searchUrl': '/search',
        'ruleToc': {
          'chapterList': '''@js:
            const link = '<A data-n="起" href="'+baseUrl+'">正文</A>';
            ${nodes ? "org.jsoup.Jsoup.parse(link).select('a')" : "[link]"}''',
          'chapterName': 'text',
          'chapterUrl': r'''href@js:
            chapter.putVariable('n',java.getString('data-n'));
            chapter.putVariable('row',typeof src);
            chapter.putVariable('next',result.match(/\d+$/)[0]+'_2');
            result''',
          'updateTime':
              r'''@js:[java.get('n'),java.get('row'),java.get('next')].join('/')''',
        },
        'ruleContent': {'content': 'p@text'},
      });
      final page = await runLegadoJob(
        LegadoJob(
          source,
          origin,
          LegadoOperation.toc,
          book: Book(source.id, BookKind.text, '春秋', '甲', origin),
          input: '<a href="/trap">下一章</a><p>正文</p>',
        ),
        CancellationToken(),
      );
      final chapter = page.chapters.single;
      expect(chapter.uri, origin);
      expect(chapter.title, '正文');
      expect(chapter.updatedLabel, nodes ? '起/object/21_2' : '起/string/21_2');
    }
  });

  testWidgets(
    'list scripts do not borrow attributes from neighboring or hidden anchors',
    (_) async {
      final source = parseBookSourceRecord({
        'bookSourceName': '目录片段',
        'bookSourceUrl': 'https://row.fixture.example',
        'searchUrl': '/search',
        'ruleToc': {
          'chapterList': r'''@js:[
          '<a href="/one">甲</a>',
          '<a href="/skip">乙</a><a href="/also">丙</a>',
          '<span><a href="/inner">丁</a></span>',
          '<a hidden href="/hidden">隐藏</a>',
          '<a href="/skip">戊</a>尾',
          '<html><body><a href="/skip">己</a></body></html>',
          '<a href="/two">庚</a>']''',
          'chapterName': 'text',
          'chapterUrl':
              r'''href@js:result||'/missing/'+encodeURIComponent(title)''',
        },
        'ruleContent': {'content': 'p@text'},
      });
      final page = await runLegadoJob(
        LegadoJob(
          source,
          source.endpoint,
          LegadoOperation.toc,
          input: '<p>目录</p>',
        ),
        CancellationToken(),
      );
      expect(page.chapters.map((e) => e.uri.pathSegments.first), [
        'one',
        'missing',
        'missing',
        'missing',
        'missing',
        'two',
      ]);
    },
  );

  testWidgets(
    'shared directory snapshots survive shelf rewrites, updates and detached downloads',
    (_) async {
      const count = 380;
      final source = parseBookSourceRecord({
        'bookSourceName': '长目录',
        'bookSourceUrl': 'https://row.fixture.example',
        'searchUrl': '/search',
        'ruleToc': {
          'chapterList': r'''@js:
          const d=org.jsoup.Jsoup.parse(src), rows=d.select("li a");
          const links=rows.eachAttr("href"), words=rows.eachText();
          if(links.size()!==rows.size() || words.last()!=="第380章" ||
             links.first()!=="/1" || !rows.outerHtml().includes('/380') ||
             !rows.text().endsWith("第380章") || !rows.html().startsWith("第1章\n")) throw Error("group");
          book.putVariable('shared','春'.repeat(3500));
          java.put('raw',rows);
          rows''',
          'chapterName': r'''@put:{"next":"data-n"}text''',
          'chapterUrl': 'href',
          'nextTocUrl':
              r"""@js:java.get('raw').split('\n').length===380?'/more':''""",
        },
        'ruleContent': {
          'content':
              r'''@js:[book.getVariable("shared").length,chapter.getVariable("next")].join('/')''',
        },
      });
      final book = Book(source.id, BookKind.text, '春秋', '甲', source.endpoint);
      final page = await runLegadoJob(
        LegadoJob(
          source,
          book.uri,
          LegadoOperation.toc,
          book: book,
          input: List.generate(
            count,
            (i) =>
                '<li><a href="/${i + 1}" data-n="/${i + 1}_2">第${i + 1}章</a></li>',
          ).join(),
        ),
        CancellationToken(),
      );
      expect(page.links, ['/more']);
      expect(page.chapters, hasLength(count));
      expect(
        page.chapters.last.catalogVariables,
        same(page.chapters.first.catalogVariables),
      );
      final db = AppDatabase.memory();
      try {
        final store = BookStore(db);
        await store.saveBook(
          book,
          chapters: page.chapters,
          completeCatalog: true,
        );
        final raw = await store.read('books_shelf:${book.id}') as Map;
        final rows = raw['chapters'] as List;
        expect(
          rows.where((row) => row['catalogVariables'] is Map),
          hasLength(1),
        );
        expect(jsonEncode(rows).length, lessThan(100000));
        final saved = (await store.entry(book))!.chapters;
        expect(saved.last.catalogVariables, same(saved.first.catalogVariables));
        expect(saved[51].chapterVariables, {'next': '/52_2'});
        final extra = BookChapter(
          '新增',
          book.uri.resolve('/381'),
          variables: const {'next': '/381_2'},
          catalogVariables: const {'shared': '夏'},
        );
        await store.updateShelfChapters(book, [...saved, extra]);
        await store.removeFromShelf(book, clearOffline: false);
        final restored = (await store.detachedEntry(book))!.chapters;
        expect(restored, hasLength(count + 1));
        expect(
          restored.first.catalogVariables,
          same(restored[count - 1].catalogVariables),
        );
        expect(restored.last.catalogVariables, {'shared': '夏'});
        for (final chapter in [restored[count - 1], restored.last]) {
          final parsed = await runLegadoJob(
            LegadoJob(
              source,
              chapter.uri,
              LegadoOperation.content,
              book: book,
              chapter: chapter,
              input: '内容',
            ),
            CancellationToken(),
          );
          expect(
            parsed.content,
            chapter == restored.last ? '1//381_2' : '3500//380_2',
          );
        }
      } finally {
        await db.close();
      }
    },
  );
  testWidgets(
    'Jsoup copies have stable identity but never mutate the navigation page',
    (_) async {
      final source = parseBookSourceRecord({
        'bookSourceName': '重复选择',
        'bookSourceUrl': 'https://row.fixture.example',
        'searchUrl': '/search',
        'ruleToc': {
          'chapterList': r'''@js:
          const a=org.jsoup.Jsoup.parse(src);
          const b=org.jsoup.Jsoup.parse(result);
          const rows=a.select('a');
          if(rows.first()!==a.selectFirst('a') || rows.first()===b.selectFirst('a'))throw Error('identity');
          rows.first().text('修改');
          if(rows.text()!=='修改 乙' || b.select('a').text()!=='甲 乙')throw Error('alias');
          a.select('#more').remove();
          rows''',
          'nextTocUrl': 'a#more@href',
          'chapterName': 'text',
          'chapterUrl': 'href',
        },
        'ruleContent': {'content': 'p@text'},
      });
      final page = await runLegadoJob(
        LegadoJob(
          source,
          source.endpoint,
          LegadoOperation.toc,
          input: '<a href="/a">甲</a><a id="more" href="/b">乙</a>',
        ),
        CancellationToken(),
      );
      expect(page.chapters.map((c) => c.title), ['修改', '乙']);
      expect(page.links, ['/b']);
    },
  );

  testWidgets(
    'self-closing chapter anchors and scripted next links survive a full offline download',
    (_) async {
      const host = 'empty-anchor.fixture.example';
      final source = parseBookSourceRecord({
        'bookSourceName': '正文空锚点',
        'bookSourceUrl': 'https://$host',
        'searchUrl': '/search',
        'ruleSearch': {
          'bookList': 'li',
          'name': 'ownText',
          'bookUrl': 'a@href',
        },
        'ruleBookInfo': {'intro': 'p@text', 'tocUrl': 'a@href'},
        'ruleToc': {
          'chapterList': r'''@js:
          const literal=org.jsoup.Jsoup.parse(src).selectFirst('li a');
          if(!literal.text() || java.getString('li a@text')!=='') throw Error('anchor');
          java.getElements('li')''',
          'chapterName': 'ownText',
          'chapterUrl': r'''a@href@js:
          chapter.putVariable('next','a[href="'+result+'_2"]@href||');
          result''',
          'nextTocUrl': '.more@href',
        },
        'ruleContent': {
          'content': '//article/p/text()',
          'nextContentUrl': r'''@js:
          const links=java.getStringList(java.get('next')+'a:matches(下一页)@href');
          chapter.putVariable('next',null);
          links.size()?links.last():'' ''',
        },
      });
      final sent = <String>[];
      await _verifySelectorDownload(host, source, (request) async {
        final path = request.uri.path;
        sent.add(path);
        final response = request.response;
        response.headers.contentType = ContentType.html;
        response.write(switch (path) {
          '/search' => '<li><a href="/book"/>春秋</li>',
          '/book' => '<p>故事简介</p><a href="/toc">目录</a>',
          '/toc' =>
            '<li><a href="/first"/>第一章</li><a class="more" href="/toc2">下一页</a>',
          '/toc2' => '<li><a href="/second"/>第二章</li>',
          '/first' || '/second' =>
            '<article><p><a id="chapter"/>${path == '/first' ? '第一章' : '第二章'}正文</p></article>'
                '<nav><a href="${path}_2">继续</a><a href="/wrong">下一页</a></nav>',
          '/first_2' || '/second_2' =>
            '<article><p><span/>末段</p></article><a href="/wrong">下一章</a>',
          _ => '错误地址',
        });
        await response.close();
      });
      for (final path in ['/first', '/first_2', '/second', '/second_2']) {
        expect(sent.where((p) => p == path), hasLength(1), reason: '$sent');
      }
      expect(sent, isNot(contains('/wrong')));
    },
  );
}
