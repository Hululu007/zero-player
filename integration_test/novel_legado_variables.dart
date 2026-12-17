part of 'novel_legado_native_test.dart';

void _legadoPageVariables() {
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
}
