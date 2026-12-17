part of 'novel_legado_native_test.dart';

void _legadoBig5() {
  testWidgets(
    'simplified keyword to Big5 search form and traditional HTML chapter',
    (_) async {
      const host = 'big5.fixture.example';
      final source = parseBookSourceRecord({
        'bookSourceName': '繁体书库',
        'bookSourceUrl': 'https://$host',
        'searchUrl':
            '/s,{"method":"POST","charset":"big5","body":"searchkey={{java.s2t(key)}}&page={{page}}","webView":true}',
        'ruleSearch': {
          'bookList': 'li',
          'name': 'a@text@js:java.t2s(result)',
          'bookUrl': 'a@href',
        },
        'ruleContent': {
          'content':
              "p@text@js:java.t2s(java.bytesToStr(java.strToBytes(result,'Big5'),'big5'))",
        },
      });
      final token = CancellationToken();
      final forms = <String>[];
      final headers = <String>[];
      await HttpOverrides.runWithHttpOverrides(
        () => withPublicationCatalogue(
          (site) async {
            final http = MediaHttpClient();
            try {
              final client = LegadoBookClient(
                DocumentClient(http),
                allowPage: (source, uri) => uri.host == host,
              );
              expect(source.needsSearchReview, isTrue);
              await expectLater(
                client.books(source, '三国演义', token),
                throwsFormatException,
              );
              expect(site.requests, isEmpty);
              final book = (await client.books(
                source,
                '三国演义',
                token,
                page: 2,
                authorizeScriptSearch: (site) =>
                    expect(site.endpoint, source.endpoint),
              )).single;
              expect(forms, ['searchkey=%A4T%B0%EA%BAt%B8q&page=2']);
              expect(headers.single.toLowerCase(), contains('charset=big5'));
              expect(book.title, '三国演义');
              final chapter = BookChapter('第一章', book.uri);
              expect(
                await client.text(source, chapter, token, book: book),
                '东汉末年，天下大乱。',
              );
              expect(site.requests.map((r) => r.path), ['/s', '/read']);
            } finally {
              http.close();
            }
          },
          host: host,
          respond: (req) async {
            final res = req.response;
            if (req.uri.path == '/s') {
              forms.add(await ascii.decoder.bind(req).join());
              headers.add(
                req.headers.value(HttpHeaders.contentTypeHeader) ?? '',
              );
              res.headers.set(
                HttpHeaders.contentTypeHeader,
                'text/html; charset=BIG5',
              );
              res.add(
                big5.encode('<ul><li><a href="/read">三國演義</a></li></ul>'),
              );
            } else {
              res.headers.set(HttpHeaders.contentTypeHeader, 'text/html');
              res.add(big5.encode('<meta charset="big5"><p>東漢末年，天下大亂。</p>'));
            }
            await res.close();
          },
        ),
        _LocalNetwork(),
      );
    },
  );
}
