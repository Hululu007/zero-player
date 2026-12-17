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
}
