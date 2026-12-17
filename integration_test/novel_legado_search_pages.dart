part of 'novel_legado_native_test.dart';

const _directHost = 'direct.fixture.example';

BookSource _directSource(
  String search, {
  String pattern = '',
  bool noInfo = false,
}) => parseBookSourceRecord({
  'bookSourceName': '直达作品',
  'bookSourceUrl': 'https://$_directHost/',
  'searchUrl': search,
  if (pattern.isNotEmpty) 'bookUrlPattern': pattern,
  'ruleSearch': {'bookList': '.hit', 'name': 'h1@text', 'bookUrl': 'a@href'},
  if (!noInfo) 'ruleBookInfo': {'name': 'h1@text', 'intro': 'p@text'},
  'ruleToc': {
    'chapterList': 'li',
    'chapterName': 'a@text',
    'chapterUrl': 'a@href',
  },
  'ruleContent': {'content': 'article@text'},
});

Future<void> _withDirectSource(
  BookSource source,
  Future<void> Function(AppServices app, List<String> sent) run, {
  Future<void> Function(HttpRequest request, int index)? custom,
}) async {
  final temp = await VerifiedTempDirectory.create('legado-search-detail-');
  final sent = <String>[];
  try {
    await HttpOverrides.runWithHttpOverrides(
      () => withPublicationCatalogue(
        (_) async {
          final app = AppServices.scoped(temp.directory, AppDatabase.memory());
          try {
            await app.settings.load();
            await app.supervision.load();
            final repo = app.books;
            await repo.importSources([source]);
            const kind = BookKind.text;
            final entry = (await repo.sourceEntry(kind, source.id))!;
            await repo.setSourcesEnabled(
              kind,
              {source.id},
              true,
              reviewed: [entry],
            );
            await run(app, sent);
          } finally {
            await app.close();
          }
        },
        host: _directHost,
        respond: (req) async {
          final path = req.uri.path;
          sent.add('${req.method} $path');
          req.response.headers.contentType = ContentType.html;
          if (custom != null) {
            await custom(req, sent.length);
          } else {
            if (req.method == 'POST') await req.drain<void>();
            if (path == '/lookup') {
              req.response.statusCode = 302;
              req.response.headers.set('location', '/book/7');
            } else if (path.startsWith('/read/')) {
              req.response.write('<article>${'江南春色。' * 16}</article>');
            } else {
              final title = '<h1>春秋</h1>';
              req.response.write(
                '${path == '/single' ? '<div class="hit">$title</div>' : title}'
                '<p>第${sent.length}次</p>'
                '<li><a href="/read/${sent.length}">第一章</a></li>',
              );
            }
          }
          await req.response.close();
        },
      ),
      _LocalNetwork(),
    );
  } finally {
    await temp.delete();
  }
}

Future<Book> _directHit(
  BooksRepository repo,
  BookSource source,
  CancellationToken token, {
  String query = '春秋',
}) async {
  final errors = <String>[];
  final found = await repo.find(
    BookKind.text,
    query,
    token,
    sourceId: source.id,
    onSourceFailure: (_, e) => errors.add('$e'),
  );
  expect(found.books, hasLength(1), reason: errors.join('\n'));
  return found.books.single;
}

void _legadoSearchPages() {
  testWidgets(
    'one POST supplies the exact search hit, detail, TOC and isolated probe',
    (_) async {
      final source = _directSource(
        r'''/exact,{"method":"POST","body":"q={{key}}"}''',
      );
      await _withDirectSource(source, (app, sent) async {
        final repo = app.books;
        final fromSearch = await _directHit(repo, source, CancellationToken());
        expect(fromSearch.request, contains('POST'));
        final open = CancellationToken();
        final detail = await repo.details(fromSearch, open);
        expect(detail.description, '第1次');
        expect((await repo.chapters(detail, open)).single.uri.path, '/read/1');
        expect(sent, ['POST /exact']);
        expect((await repo.details(fromSearch, open)).description, '第2次');
        expect(
          (await repo.chapters(detail, open, refresh: true)).single.uri.path,
          '/read/3',
        );
        expect(sent, List.filled(3, 'POST /exact'));
        await repo.probe(source, '春秋', CancellationToken());
        expect(sent.skip(3), ['POST /exact', 'GET /read/4']);
        expect(
          (await repo.sourceEntry(BookKind.text, source.id))!.health,
          startsWith('可用'),
        );
      });
    },
  );

  testWidgets(
    'redirect replaces a GET with URL options by the final public book link',
    (_) async {
      final source = _directSource(
        r'''/lookup?q={{key}},{"headers":{"X-Requested-With":"XMLHttpRequest"}}''',
        pattern: r'https://direct\.fixture\.example/book/\d+',
      );
      await _withDirectSource(source, (app, sent) async {
        final repo = app.books;
        final book = await _directHit(repo, source, CancellationToken());
        expect(book.uri.path, '/book/7');
        expect(book.request, isEmpty);
        final token = CancellationToken();
        final detail = await repo.details(book, token);
        expect((await repo.chapters(detail, token)).single.uri.path, '/read/2');
        expect(sent, ['GET /lookup', 'GET /book/7']);
        final stored = Book.fromJson(detail.toJson());
        expect(
          (await repo.chapters(stored, token, refresh: true)).single.uri.path,
          '/read/3',
        );
        expect(sent.last, 'GET /book/7');
        final direct = await _directHit(
          repo,
          source,
          CancellationToken(),
          query: 'https://$_directHost/book/8',
        );
        final selected = await repo.details(direct, token);
        expect(
          (await repo.chapters(selected, token)).single.uri.path,
          '/read/4',
        );
        expect(sent.skip(3), ['GET /book/8']);
      });
    },
  );

  testWidgets(
    'a single row without a link uses its own page, including a source without detail rules',
    (_) async {
      final source = _directSource('/single?q={{key}}', noInfo: true);
      await _withDirectSource(source, (app, sent) async {
        final hit = await _directHit(app.books, source, CancellationToken());
        final open = CancellationToken();
        final detail = await app.books.details(hit, open);
        final chapters = await app.books.chapters(detail, open);
        expect(chapters.single.uri.path, '/read/1');
        expect(sent, ['GET /single']);
      });
    },
  );

  testWidgets(
    'search handoff is isolated across operations and invalidated on cancellation, refresh and source changes',
    (_) async {
      final source = _directSource('/exact?q={{key}}');
      await _withDirectSource(source, (app, sent) async {
        final repo = app.books;
        final token = CancellationToken();
        Future<Book> find([CancellationToken? parent]) =>
            _directHit(repo, source, parent ?? CancellationToken());
        final first = await find();
        final second = await find();
        expect((await repo.details(first, token)).description, '第1次');
        expect((await repo.details(second, token)).description, '第2次');
        final stored = Book.fromJson((await find()).toJson());
        expect((await repo.details(stored, token)).description, '第4次');
        final parent = CancellationToken();
        final abandoned = await find(parent);
        parent.cancel();
        expect((await repo.details(abandoned, token)).description, '第6次');
        expect(
          (await repo.details(await find(), token, refresh: true)).description,
          '第8次',
        );
        final stale = await find();
        await repo.setSourcesEnabled(BookKind.text, {source.id}, false);
        await repo.setSourcesEnabled(BookKind.text, {source.id}, true);
        expect((await repo.details(stale, token)).description, '第10次');
        expect(sent, hasLength(10));
      });
    },
  );
}
