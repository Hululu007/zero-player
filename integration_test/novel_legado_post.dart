part of 'novel_legado_native_test.dart';

void _legadoPostResponses() {
  testWidgets(
    'Jsoup search returns original POST headers, rewrites relative paging and reuses the result ID',
    (_) async {
      // The source prefixes an e/search/ path and substitutes page-1 inside
      // the returned Location. Following the POST first loses that header.
      final source = _directSource(r'''@js:(()=>{
      let root = source.getKey().replace(/\/$/,'')+'/e/search/';
      if (page==1) {
        let form = 'show=title%2Cnewstext&keyboard='+key;
        let res = java.post(root+'index.php',form,JSON.parse(source.header));
        let h = res.headers();
        let relative = h.Location || h.location;
        if (res.statusCode()!=302 || res.isSuccessful() || res.body()!=='' ||
            res.header('location')!==relative || h.get('LOCATION')!==relative ||
            res.url()!==root+'index.php' || h.location!==relative ||
            res.header('set-cookie')!==null || h['X-Private'] || h['x-private'] ||
            relative!=='result/index.php?searchid=42') throw Error('POST metadata');
        java.put('link',relative);
      }
      let uri=java.get('link');
      return root+String(uri).replace('?','<?,?page={{page-1}}&>');
    })()''');
      final raw = <String>[];
      final forms = <String>[];
      await _withDirectSource(
        source,
        (app, sent) async {
          final repo = app.books;
          expect(source.needsSearchReview, isTrue);
          final errors = <String>[];
          Future<List<Book>> search(int page) async => (await repo.find(
            BookKind.text,
            '春秋',
            CancellationToken(),
            sourceId: source.id,
            searchPages: {source.id: page},
            onSourceFailure: (_, e) => errors.add('$e'),
          )).books;
          final first = await search(1);
          expect(first, hasLength(1), reason: '$errors $raw');
          expect(first.single.uri.path, '/book/1');
          final second = await search(2);
          expect(second, hasLength(1), reason: '$errors $raw');
          expect(second.single.uri.path, '/book/2');
          expect(forms, ['show=title%2Cnewstext&keyboard=%E6%98%A5%E7%A7%8B']);
          expect(raw, [
            'POST /e/search/index.php',
            'GET /e/search/result/index.php?searchid=42',
            'GET /e/search/result/index.php?page=1&searchid=42',
          ]);
          final token = CancellationToken();
          final detail = await repo.details(second.single, token);
          final chapters = await repo.chapters(detail, token);
          final task = app.bookDownloads.start(
            detail,
            chapters,
            const BookDownloadPlan(1, 1, false, fullBook: true, retryCount: 0),
          );
          await task.done;
          expect(task.status, BookDownloadStatus.completed, reason: task.error);
          expect(
            (await repo.offlineText(detail, chapters.single, token)).body,
            contains('第二页的正文'),
          );
          expect(sent.where((item) => item.startsWith('POST')), hasLength(1));
        },
        custom: (req, _) async {
          raw.add('${req.method} ${req.uri}');
          final res = req.response;
          if (req.method == 'POST') {
            forms.add(await utf8.decoder.bind(req).join());
            res.statusCode = 302;
            res.headers.set('Location', 'result/index.php?searchid=42');
            res.headers.set('X-Private', 'hidden');
            res.headers.add('Set-Cookie', 'theme=opaque; Secure');
          } else if (req.uri.path == '/e/search/result/index.php') {
            final i = req.uri.queryParameters.containsKey('page') ? 2 : 1;
            res.write(
              '<div class="hit"><h1>春秋$i</h1><a href="/book/$i">作品</a></div>',
            );
          } else if (req.uri.path == '/book/2') {
            res.write(
              '<h1>春秋2</h1><p>春秋下卷</p><li><a href="/read/2">第二章</a></li>',
            );
          } else if (req.uri.path == '/read/2') {
            res.write('<article>${'第二页的正文。' * 13}</article>');
          } else {
            res.statusCode = 404;
          }
        },
      );
    },
  );

  testWidgets(
    'java.post inspects the first response only, rejects unsafe locations and refuses replay',
    (_) async {
      final source = _directSource(r'''@js:(()=>{
      let res = java.post('/lookup','q='+key,'{"X-Requested-With":"XMLHttpRequest"}');
      if(res.statusCode()===200) {
        if(!res.isSuccessful() || !res.headers()['Content-Type'].includes('text/html'))
          throw Error('bad content type');
        return JSON.parse(res.body()).url;
      }
      let path=res.header('Location');
      if(path==='/retry') return java.post('/lookup','q='+key,{}).body();
      if(path==='/changed') return '/logout';
      return source.bookSourceUrl.replace(/\/$/,'')+java.put('surl',path);
    })()''');
      var code = 200;
      var location = '/ok';
      final requested = <String?>[];
      await _withDirectSource(
        source,
        (app, sent) async {
          final repo = app.books;
          Future<void> success() async {
            sent.clear();
            requested.clear();
            final hit = await _directHit(repo, source, CancellationToken());
            expect(hit.uri.path, '/book/3');
            expect(sent, ['POST /lookup', 'GET /ok']);
            expect(requested, ['XMLHttpRequest', null]);
          }

          await success();
          for (final c in [301, 302, 303]) {
            code = c;
            await success();
          }
          for (final test in [
            (302, '/retry'),
            (303, '/changed'),
            (302, '/again'),
            (302, 'https://another.fixture.example/test'),
            (303, '/ok?%74oken=private'),
            (301, '/logout'),
            (302, '/ok#private'),
            (307, '/ok'),
            (308, '/ok'),
          ]) {
            (code, location) = test;
            sent.clear();
            final result = await repo.find(
              BookKind.text,
              '春秋',
              CancellationToken(),
              sourceId: source.id,
            );
            expect(result.books, isEmpty, reason: location);
            expect(sent, [
              'POST /lookup',
              if (location == '/again') 'GET /again',
            ], reason: location);
          }
          await repo.setSourcesEnabled(BookKind.text, {source.id}, false);
          await repo.setSourcesEnabled(BookKind.text, {source.id}, true);
          sent.clear();
          await repo.find(
            BookKind.text,
            '春秋',
            CancellationToken(),
            sourceId: source.id,
          );
          expect(sent, isEmpty);
        },
        custom: (req, _) async {
          requested.add(req.headers.value('x-requested-with'));
          final res = req.response;
          if (req.method == 'POST') {
            await req.drain<void>();
            res.statusCode = code;
            if (code == 200) {
              res.write('{"url":"/ok"}');
            } else {
              res.headers.set('Location', location);
            }
          } else if (req.uri.path == '/again') {
            res.statusCode = 302;
            res.headers.set('Location', '/ok');
          } else {
            res.write(
              '<div class="hit"><h1>春秋</h1><a href="/book/3">作品</a></div>',
            );
          }
        },
      );
    },
  );
}
