part of 'novel_legado_native_test.dart';

BookSource _lookupSource({String? pre}) => parseBookSourceRecord({
  'bookSourceName': '地址更新',
  'bookSourceUrl': 'https://$_directHost/',
  'searchUrl': '/find?q={{key}}',
  'approvedBookLookup': true,
  'ruleSearch': {
    'bookList': 'li',
    'name': 'a@text',
    'author': 'i@text',
    'bookUrl': 'a@href@put:{edition:a@data-id}',
  },
  'ruleBookInfo': {
    'name': 'h1@text',
    'author': 'i@text',
    'intro': 'p@text',
    'tocUrl': r'''@js:book.getBookUrl()+"/toc"''',
  },
  'ruleToc': {
    'preUpdateJs': ?pre,
    'chapterList': 'li',
    'chapterName': 'a@text',
    'chapterUrl': r'''a@href@js:result+"/" + java.get("edition")''',
  },
  'ruleContent': {
    'content':
        r'''article@text@js:result+" "+book.getBookUrl()+" "+java.get("edition")''',
  },
});

Book _outdated(BookSource source) => Book(
  source.id,
  BookKind.text,
  '春秋',
  '司马乙',
  source.endpoint.resolve('/old'),
  variables: const {'note': '旧注', 'edition': '1'},
);

final class _LookupSite {
  int failure = 404;
  bool conflict = false,
      duplicate = false,
      wrongAuthor = false,
      missingToc = false;
  Future<void> respond(HttpRequest req, int index) async {
    final res = req.response;
    final path = req.uri.path;
    if (path == '/old' && failure != 200) {
      res.statusCode = failure;
    } else if (path == '/find' && req.uri.queryParameters['q'] == '春秋') {
      res.write(
        '<li><a href="/other">春秋</a><i>司马甲</i></li>'
        '<li><a href="/almost">春秋外传</a><i>司马乙</i></li>',
      );
      if (!wrongAuthor) {
        res.write('<li><a href="/new" data-id="7">春秋</a><i>司马乙</i></li>');
      }
      if (duplicate) {
        res.write('<li><a href="/again" data-id="8">春秋</a><i>司马乙</i></li>');
      }
    } else if (path == '/new' || path == '/old') {
      res.write('<h1>春秋</h1><i>${conflict ? "作者冲突" : "司马乙"}</i><p>修订版</p>');
    } else if (path == '/new/toc' || path == '/old/toc') {
      if (missingToc) {
        res.statusCode = 404;
        return;
      }
      res.write(
        '<li><a href="/chapter/1">第一章</a></li><li><a href="/chapter/2">第二章</a></li>',
      );
    } else if (path.startsWith('/chapter/') && path.endsWith('/7')) {
      res.write(
        '<article>春秋修订版第${req.uri.pathSegments[1]}章。${'探梅踏雪。' * 16}</article>',
      );
    } else {
      res.statusCode = 404;
    }
  }
}

void _legadoBookLookup() {
  testWidgets(
    'an exact POST result opens the recovered detail and catalog without submitting the form twice',
    (_) async {
      final source = _directSource(
        r'''/exact,{"method":"POST","body":"q={{key}}"}''',
      );
      final book = Book(
        source.id,
        BookKind.text,
        '春秋',
        '',
        source.endpoint.resolve('/old'),
      );
      await _withDirectSource(
        source,
        (app, sent) async {
          final repo = app.books;
          final token = CancellationToken();
          await repo.setLegadoBookLookup(
            (await repo.sourceEntry(BookKind.text, source.id))!,
            true,
          );
          final detail = await repo.details(book, token);
          expect(detail.id, book.id);
          expect(detail.description, '新版');
          final chapter = (await repo.chapters(detail, token)).single;
          expect(chapter.uri.path, '/chapter/1');
          expect(sent, ['GET /old', 'POST /exact']);
        },
        custom: (req, index) async {
          if (req.method == 'POST' && req.uri.path == '/exact') {
            await req.drain<void>();
            req.response.write(
              '<h1>春秋</h1><p>新版</p><li><a href="/chapter/1">第一章</a></li>',
            );
          } else {
            req.response.statusCode = 404;
          }
        },
      );
    },
  );

  testWidgets(
    'preUpdateJs reGetBook resolves before the first request, once and only in an approved active branch',
    (_) async {
      final source = _lookupSource(
        pre: r'''
      if (java.get("note")==="旧注") {
        java.reGetBook();
        java.put("after", book.getBookUrl()+"|"+book.getTocUrl()+"|"+book.getIntro()+"|"+java.get("edition"));
        java.reGetBook();
      }
    ''',
      );
      final book = _outdated(source);
      final site = _LookupSite()..failure = 200;
      await _withDirectSource(source, (app, sent) async {
        final repo = app.books;
        final token = CancellationToken();
        Future<List<BookChapter>> catalog(Book value) =>
            repo.chapters(value, token, refresh: true);
        final old = await catalog(book);
        expect(old.first.uri.path, '/chapter/1/1');
        expect(sent, ['GET /old', 'GET /old/toc']);
        sent.clear();
        await repo.setLegadoBookLookup(
          (await repo.sourceEntry(BookKind.text, source.id))!,
          true,
        );
        final bypass = Book.fromJson({
          ...book.toJson(),
          'variables': {'edition': '2'},
        });
        final other = await catalog(bypass);
        expect(other.first.uri.path, '/chapter/1/2');
        expect(sent, ['GET /old', 'GET /old/toc']);
        sent.clear();
        final parts = await catalog(book);
        expect(parts.first.uri.path, '/chapter/1/7');
        expect(sent, ['GET /find', 'GET /new', 'GET /new/toc']);
        final url = source.endpoint.resolve('/new');
        expect(parts.first.variables['after'], '$url|$url/toc|修订版|7');
        expect(
          await repo.readText(book, parts.first, token),
          contains('/new 7'),
        );
        sent.clear();
        site.failure = 404;
        final updated = await repo.details(book, token);
        final recovered = await repo.chapters(updated, token);
        expect(recovered.first.uri.path, '/chapter/1/7');
        expect(sent, ['GET /old', 'GET /find', 'GET /new', 'GET /new/toc']);
        sent.clear();
        site.duplicate = true;
        await expectLater(catalog(book), throwsFormatException);
        expect(sent, ['GET /find']);
      }, custom: site.respond);
    },
  );

  testWidgets(
    'missing book recovery is opt-in, matches the exact author and keeps the shelf and downloaded chapters',
    (_) async {
      final source = _lookupSource();
      final book = _outdated(source);
      final site = _LookupSite();
      await _withDirectSource(source, (app, sent) async {
        final repo = app.books;
        final token = CancellationToken();
        Future<BookSourceEntry> entry() async =>
            (await repo.sourceEntry(BookKind.text, source.id))!;
        expect((await entry()).bookLookup, isFalse);
        await expectLater(
          repo.details(book, token),
          throwsA(isA<RemoteFailure>()),
        );
        expect(sent, ['GET /old']);
        await repo.setLegadoBookLookup(await entry(), true);
        sent.clear();
        final updated = await repo.details(book, token);
        expect(updated.id, book.id);
        expect(updated.uri, book.uri);
        expect(updated.description, '修订版');
        expect(updated.variables['note'], '旧注');
        expect(updated.variables['edition'], '7');
        final parts = await repo.chapters(updated, token);
        expect(parts.map((c) => c.uri.path), [
          '/chapter/1/7',
          '/chapter/2/7',
        ], reason: '$sent');
        expect(sent, ['GET /old', 'GET /find', 'GET /new', 'GET /new/toc']);
        await repo.store.saveBook(
          book,
          chapters: parts,
          favorite: true,
          last: parts.first,
          position: 0.4,
          completeCatalog: true,
        );
        sent.clear();
        site.failure = 410;
        final task = app.bookDownloads.start(
          book,
          parts,
          const BookDownloadPlan(1, 2, false, fullBook: true, retryCount: 0),
        );
        await task.done;
        expect(
          task.status,
          BookDownloadStatus.completed,
          reason: '${task.error} $sent',
        );
        expect(sent.take(4), [
          'GET /old',
          'GET /find',
          'GET /new',
          'GET /new/toc',
        ]);
        expect(
          sent.skip(4),
          unorderedEquals(['GET /chapter/1/7', 'GET /chapter/2/7']),
        );
        site.duplicate = true;
        await expectLater(
          repo.chapters(book, token, refresh: true),
          throwsFormatException,
        );
        expect(
          (await repo.store.entry(book))!.chapters.map((c) => c.id),
          parts.map((c) => c.id),
        );
        await repo.setLegadoBookLookup(await entry(), false);
        sent.clear();
        await expectLater(
          repo.chapters(book, token, refresh: true),
          throwsA(isA<RemoteFailure>()),
        );
        for (final (i, chapter) in parts.indexed) {
          expect(
            (await repo.offlineText(book, chapter, token)).body,
            allOf(contains('春秋修订版第${i + 1}章'), contains('/new 7')),
          );
        }
        expect(sent, ['GET /old']);
      }, custom: site.respond);
    },
  );
  testWidgets(
    'lookup stops on a mismatched detail, ambiguous match and unrelated failures',
    (_) async {
      final source = _lookupSource();
      final book = _outdated(source);
      final site = _LookupSite();
      await _withDirectSource(source, (app, sent) async {
        final repo = app.books;
        final token = CancellationToken();
        await repo.setLegadoBookLookup(
          (await repo.sourceEntry(BookKind.text, source.id))!,
          true,
        );
        Future<void> reject(List<String> expected) async {
          sent.clear();
          await expectLater(
            repo.chapters(book, token, refresh: true),
            throwsA(isA<Exception>()),
          );
          expect(sent, expected);
        }

        site.wrongAuthor = true;
        await reject(['GET /old', 'GET /find']);
        site.wrongAuthor = false;
        site.duplicate = true;
        await reject(['GET /old', 'GET /find']);
        site.duplicate = false;
        site.conflict = true;
        await reject(['GET /old', 'GET /find', 'GET /new']);
        site.conflict = false;
        site.failure = 403;
        await reject(['GET /old']);
        site.failure = 200;
        site.missingToc = true;
        await reject(['GET /old', 'GET /old/toc']);
      }, custom: site.respond);
    },
  );
}
