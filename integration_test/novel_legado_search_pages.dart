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
  Uri? subscription,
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
            await repo.importSources([source], subscription: subscription);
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

  testWidgets(
    'approved search forms follow one public result and the downloader never resubmits the search',
    (_) async {
      final source = _directSource(
        r'''/search,{"method":"POST","body":"q={{key}}","headers":{"X-Requested-With":"XMLHttpRequest"}}''',
        pattern: r'https://direct\.fixture\.example/(?:book/7|search)',
      );
      var status = 302;
      var location = '/book/7';
      final headers = <String?>[];
      await _withDirectSource(
        source,
        (app, sent) async {
          const kind = BookKind.text;
          final repo = app.books;
          Future<BookSourceEntry> entry() async =>
              (await repo.sourceEntry(kind, source.id))!;
          Future<void> blocked([
            List<String> expected = const ['POST /search'],
          ]) async {
            sent.clear();
            final result = await repo.find(
              kind,
              '春秋',
              CancellationToken(),
              sourceId: source.id,
            );
            expect(result.books, isEmpty, reason: '$status $location');
            expect(sent, expected, reason: '$status $location');
          }

          expect((await entry()).searchRedirect, isFalse);
          await blocked();
          await repo.setLegadoSearchRedirect(await entry(), true);
          expect((await entry()).siteCookies, isFalse);
          for (final landing in [
            (301, '/book/7'),
            (302, '/book/7'),
            (303, '/search'),
          ]) {
            (status, location) = landing;
            sent.clear();
            headers.clear();
            final hit = await _directHit(repo, source, CancellationToken());
            expect(hit.uri.path, location);
            expect(hit.request, isEmpty);
            final token = CancellationToken();
            final detail = await repo.details(hit, token);
            expect(detail.description, '故事简介');
            final chapters = await repo.chapters(detail, token);
            expect(chapters, hasLength(2));
            expect(sent, ['POST /search', 'GET $location']);
            expect(headers, ['XMLHttpRequest', null]);
            if (location == '/search') {
              final task = app.bookDownloads.start(
                detail,
                chapters,
                const BookDownloadPlan(
                  1,
                  2,
                  false,
                  fullBook: true,
                  retryCount: 0,
                ),
              );
              await task.done;
              expect(
                task.status,
                BookDownloadStatus.completed,
                reason: task.error,
              );
              expect(task.finished, 2);
              expect(sent.where((s) => s.startsWith('POST')), hasLength(1));
              expect(headers.skip(1), everyElement(isNull));
              for (final chapter in chapters) {
                final offline = await repo.offlineText(detail, chapter, token);
                expect(
                  offline.body,
                  contains('江南春色${chapter.uri.pathSegments.last}'),
                );
              }
            }
          }
          for (final bad in [
            (302, 'https://other.fixture.example/book/7'),
            (302, 'http://$_directHost/book/7'),
            (302, '/book/7?%74oken=xyz'),
            (303, '/log%6fut'),
            (303, '/book/7#fragment'),
            (307, '/book/7'),
            (308, '/book/7'),
          ]) {
            (status, location) = bad;
            await blocked();
          }
          (status, location) = (302, '/again');
          await blocked(['POST /search', 'GET /again']);
          await repo.setSourcesEnabled(kind, {source.id}, false);
          await repo.setSourcesEnabled(
            kind,
            {source.id},
            true,
            reviewed: [await entry()],
          );
          expect((await entry()).searchRedirect, isFalse);
          location = '/book/7';
          await blocked();
        },
        custom: (req, _) async {
          headers.add(req.headers.value('x-requested-with'));
          if (req.method == 'POST') {
            await req.drain<void>();
            req.response.statusCode = status;
            req.response.headers.set('location', location);
          } else if (req.uri.path == '/again') {
            req.response.statusCode = 302;
            req.response.headers.set('location', '/book/7');
          } else if (req.uri.path.startsWith('/read/')) {
            req.response.write(
              '<article>${'江南春色${req.uri.pathSegments.last}。' * 16}</article>',
            );
          } else {
            req.response.write(
              '<h1>春秋</h1><p>故事简介</p>'
              '<li><a href="/read/1">第一章</a></li>'
              '<li><a href="/read/2">第二章</a></li>',
            );
          }
        },
      );
    },
  );
}
