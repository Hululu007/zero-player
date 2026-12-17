part of 'novel_legado_native_test.dart';

void _legadoFonts() {
  testWidgets(
    'original source survives chapter cleanup and font matching through offline reload',
    (_) async {
      const host = 'catalogue.fixture.example';
      late final String replacement;
      late final List<int> font;
      if (Platform.isWindows) {
        // Use the bundled rule and reference font. Give 一 the outline of 三
        // in the local page's format 4 cmap (both platform records share it).
        final record = _originalRule('jjwxc.net', 'queryBase64TTF');
        replacement = record['ruleContent']['replaceRegex'] as String;
        final encoded = RegExp(
          r'queryBase64TTF\("([^"]+)"',
        ).firstMatch(replacement)![1]!;
        final bytes = base64.decode(encoded);
        final view = ByteData.sublistView(bytes);
        var cmap = 0;
        for (var i = 0; i < view.getUint16(4); i++) {
          final p = 12 + i * 16;
          if (view.getUint32(p) == 0x636d6170) cmap = view.getUint32(p + 8);
        }
        final table = cmap + view.getUint32(cmap + 8);
        expect(view.getUint16(table), 4);
        final count = view.getUint16(table + 6) ~/ 2;
        expect(view.getUint16(table + 16 + 2 * count + 2), 0x4e00);
        final delta = table + 16 + 4 * count + 2;
        view.setUint16(delta, view.getUint16(delta) + 1);
        font = bytes;
      } else {
        font = testLegadoFont(0x4e00);
        final sample = base64.encode(testLegadoFont(0x4e09));
        replacement =
            r'''@js:
var f=String(src).match(/url\('([^']+)'\) format\('truetype'\)/);
if (f) {
    var f1 = java.queryTTF("http:"+f[1])
    var f2 = java.queryBase64TTF("FONT")
    java.replaceFont(result, f1, f2)
}else{
    result
}'''
                .replaceFirst('FONT', sample);
      }
      final source = parseBookSourceRecord({
        'bookSourceUrl': 'https://$host',
        'bookSourceName': '字形匹配',
        'searchUrl': '/search?key={{key}}',
        'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
        'ruleToc': {
          'chapterList': 'li',
          'chapterName': 'a@text',
          'chapterUrl': 'a@href',
        },
        'ruleContent': {
          'content': 'p@text',
          'replaceRegex': replacement,
          'nextContentUrl': '#next@href',
        },
      });
      final temp = await VerifiedTempDirectory.create('legado-font-');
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
                final token = CancellationToken();
                const kind = BookKind.text;
                await repo.importSources([source]);
                await repo.setSourcesEnabled(
                  kind,
                  {source.id},
                  true,
                  reviewed: [(await repo.sourceEntry(kind, source.id))!],
                );
                final book = (await repo.find(
                  kind,
                  '春秋',
                  token,
                  sourceId: source.id,
                )).books.single;
                final chapters = await repo.chapters(book, token);
                for (final chapter in chapters) {
                  await repo.download(book, chapter, token);
                }
                expect(chapters, hasLength(2));
                expect(
                  site.requests.where((u) => u.path == '/font.ttf'),
                  hasLength(2),
                );
                final count = site.requests.length;
                expect(
                  (await repo.offlineText(book, chapters.first, token)).body,
                  '三月',
                );
                final merged = (await repo.offlineText(
                  book,
                  chapters.last,
                  token,
                )).body;
                expect(merged?.replaceAll(RegExp(r'\s+'), ''), '三日三夜');
                expect(site.requests, hasLength(count));
              } finally {
                await app.close();
              }
            },
            respond: (req) async {
              const head =
                  "<style>@font-face {src:url('//catalogue.fixture.example/font.ttf') format('truetype');}</style>";
              if (req.uri.path == '/font.ttf') {
                req.response.add(font);
              } else {
                req.response.headers.contentType = ContentType.html;
                req.response.write(switch (req.uri.path) {
                  '/search' => '<li><a href="/book">春秋</a></li>',
                  '/book' =>
                    '<li><a href="/first">首章</a></li><li><a href="/second">次章</a></li>',
                  '/first' => '$head<p>一月</p>',
                  '/second' =>
                    '$head<p>一日</p><a id="next" href="/more">下一页</a>',
                  '/more' => '<p>一夜</p>',
                  _ => '',
                });
              }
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
}
