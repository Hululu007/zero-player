part of 'novel_legado_native_test.dart';

BookSource _readingQuerySource({String description = '版本甲'}) =>
    parseBookSourceRecord({
      'bookSourceName': '书目与正文查询',
      'bookSourceUrl': 'https://$_directHost/',
      'searchUrl': '/lookup?q={{key}}',
      'approvedReadingQueries': true,
      'ruleSearch': {
        'bookList': 'li',
        'name': 'a@text',
        'bookUrl': 'a@href',
        'author': r'''a@data-id<js>
      java.ajax('/api/book/info,'+JSON.stringify({method:"POST",body:{book_id:Number(result)}}))
    </js>$.writer''',
      },
      'ruleBookInfo': {
        'name': 'h1@text',
        'intro': 'p@text##旧版##$description',
        'lastChapter': r'''h1@data-id<js>
      java.ajax('/apiv1/book/chapter,'+JSON.stringify({method:'POST',body:'bid='+result}))
    </js>$.data[-1].title''',
      },
      'ruleToc': {
        'chapterList': r'''<js>
      let options={method:"POST",body:{bookId:Number(java.getString('h1@data-id')),page:1}};
      let r=java.connect('/api/chapters,'+JSON.stringify(options));
      if(r.statusCode()!=200 || r.header('set-cookie')!==null) throw Error();
      JSON.parse(r.body()).chapters
    </js>''',
        'chapterName': r'$.title',
        'chapterUrl': r'$.url',
      },
      'ruleContent': {
        'content': r'''@js:(()=>{
      let cid = baseUrl.split('/').pop();
      let params='articleid=7&chapterid='+cid+'&pid=1';
      let url='/api/reader_js.php';
      let resp=java.post(url,params,{'X-Requested-With':'XMLHttpRequest'});
      if(resp.header('Set-Cookie')!==null || resp.statusCode()!==200) throw Error('metadata');
      return JSON.parse(resp.body()).text;
    })()''',
      },
    });

void _legadoPostDownload() {
  testWidgets(
    'dynamic search, repeated fields and nested POST chapter IDs survive a full offline download',
    (_) async {
      const bookId = '卷+上 &sort=2';
      const tag = '书"签+&={{page}}<甲,乙>';
      final source = parseBookSourceRecord({
        'bookSourceName': '同站章节接口',
        'bookSourceUrl': 'https://$_directHost/',
        'searchUrl':
            r'''/find,{'method':'POST','body':'{{JSON.stringify({"page_limit":12,"text":String(key),"category":[1,2,3,5],"page":page})}}'}''',
        'ruleSearch': {
          'bookList': r'$.results[*]',
          'name': r'$.title',
          'bookUrl':
              r'''/detail,{"method":"POST","body":"s= &s={{$.bookId}}&empty=&flag"}''',
        },
        'ruleBookInfo': {
          'name': r'$.name',
          'tocUrl':
              r'''/menu,{"method":"POST","body":{"bookId":"{{$.id}}","page":1}}''',
        },
        'ruleToc': {
          'chapterList': r'$.chapters[*]',
          'chapterName': r'$.title',
          'chapterUrl':
              r'''/reader,{"method":"POST","body":[{"name":"{{$.tag}}","ids":[{{$.serialID}}],"code":"{{$.serialID}}"}]}''',
        },
        'ruleContent': {'content': r'$.text'},
      });
      final bodies = <String>[];
      await _withDirectSource(
        source,
        (app, sent) async {
          final token = CancellationToken();
          final repo = app.books;
          final book = await _directHit(repo, source, token);
          final detail = await repo.details(book, token);
          final chapters = await repo.chapters(detail, token);
          expect(chapters.map((chapter) => chapter.title), ['第一章', '第二章']);
          expect(chapters.map((chapter) => chapter.id).toSet(), hasLength(2));
          final task = app.bookDownloads.start(
            detail,
            chapters,
            const BookDownloadPlan(1, 2, false, fullBook: true, retryCount: 0),
          );
          await task.done;
          expect(
            task.status,
            BookDownloadStatus.completed,
            reason: '${task.error} $sent $bodies',
          );
          expect(sent, [
            'POST /find',
            'POST /detail',
            'POST /menu',
            // A full download independently checks the complete catalog.
            'POST /detail',
            'POST /menu',
            'POST /reader',
            'POST /reader',
          ]);
          expect(jsonDecode(bodies[0]), {
            'page_limit': 12,
            'text': '春秋',
            'category': [1, 2, 3, 5],
            'page': 1,
          });
          expect(
            bodies[1],
            's=+&s=${Uri.encodeQueryComponent(bookId)}&empty=&flag',
          );
          expect(jsonDecode(bodies[2]), {'bookId': bookId, 'page': 1});
          expect(bodies.sublist(3, 5), bodies.sublist(1, 3));
          expect(
            bodies.skip(5).map(jsonDecode),
            unorderedEquals([
              for (final i in [1, 2])
                [
                  {
                    'name': tag,
                    'ids': [i],
                    'code': '$i',
                  },
                ],
            ]),
          );
          for (final (i, chapter) in chapters.indexed) {
            final saved = BookChapter.fromJson(chapter.toJson());
            final offline = await repo.offlineText(detail, saved, token);
            expect(offline.body, contains('章节${i + 1}正文'));
          }
          expect(sent, hasLength(7));
        },
        custom: (req, _) async {
          final text = await utf8.decoder.bind(req).join();
          bodies.add(text);
          req.response.headers.contentType = ContentType.json;
          final data = switch (req.uri.path) {
            '/find' => {
              'results': [
                {'title': '春秋', 'bookId': bookId},
              ],
            },
            '/detail' => {'name': '春秋', 'id': bookId},
            '/menu' => {
              'chapters': [
                for (final i in [1, 2])
                  {'title': i == 1 ? '第一章' : '第二章', 'serialID': i, 'tag': tag},
              ],
            },
            '/reader' => {'text': '章节${jsonDecode(text)[0]['ids'][0]}正文。' * 24},
            _ => {},
          };
          req.response.write(jsonEncode(data));
        },
      );
    },
  );
}

void _legadoReadingQueries() {
  _legadoPostDownload();
  testWidgets(
    'reviewed reading queries cover listing, details, directory, full download and offline use',
    (_) async {
      final source = _readingQuerySource();
      final subscription = Uri.parse(
        'https://sources.fixture.example/query.json',
      );
      expect(source.readingQueries.paths, [
        '/api/book/info',
        '/api/chapters',
        '/api/reader_js.php',
        '/apiv1/book/chapter',
      ]);
      final forms = <String>[];
      final postedCookies = <String?>[];
      final regularCookies = <String?>[];
      final xhr = <String?>[];
      var redirect = false;
      await _withDirectSource(
        source,
        (app, sent) async {
          final repo = app.books;
          const kind = BookKind.text;
          Future<BookSourceEntry> entry() async =>
              (await repo.sourceEntry(kind, source.id))!;
          Future<Book> search() =>
              _directHit(repo, source, CancellationToken());
          expect((await entry()).readingQueries, isFalse);
          final plain = await search();
          expect(plain.author, isEmpty);
          final token = CancellationToken();
          final basic = await repo.details(plain, token);
          expect(basic.title, '春秋');
          expect(basic.latestChapter, isEmpty);
          expect(forms, isEmpty);
          await repo.setLegadoReadingQueries(await entry(), true);
          expect((await entry()).siteCookies, isFalse);
          await repo.setLegadoCookies(await entry(), true);
          expect((await entry()).readingQueries, isTrue);
          sent.clear();
          final hit = await search();
          expect(hit.author, '司马乙', reason: '$forms $sent');
          final detail = await repo.details(hit, token);
          expect(detail.latestChapter, '第二章');
          final chapters = await repo.chapters(detail, token);
          expect(chapters.map((c) => c.title), ['第一章', '第二章']);
          expect(forms, [
            '/api/book/info {"book_id":7}',
            '/apiv1/book/chapter bid=7',
            '/api/chapters {"bookId":7,"page":1}',
          ]);
          final task = app.bookDownloads.start(
            detail,
            chapters,
            const BookDownloadPlan(1, 2, false, fullBook: true, retryCount: 0),
          );
          await task.done;
          expect(
            task.status,
            BookDownloadStatus.completed,
            reason: '${task.error} $forms',
          );
          expect(task.finished, 2);
          expect(
            forms.where((s) => s.startsWith('/api/reader_js.php')),
            unorderedEquals([
              for (var i = 1; i <= 2; i++)
                '/api/reader_js.php articleid=7&chapterid=$i&pid=1',
            ]),
          );
          expect(xhr, ['XMLHttpRequest', 'XMLHttpRequest']);
          expect(regularCookies, contains('lang=cn'));
          expect(postedCookies, everyElement(isNull));
          redirect = true;
          final before = sent.length;
          await expectLater(
            repo.download(detail, chapters.first, token),
            throwsA(isA<Exception>()),
          );
          expect(sent.skip(before), [
            'GET /chapter/1',
            'POST /api/reader_js.php',
          ]);
          redirect = false;
          await repo.setLegadoReadingQueries(await entry(), false);
          expect((await entry()).siteCookies, isTrue);
          final start = forms.length;
          await expectLater(
            repo.download(detail, chapters.first, token),
            throwsA(isA<Exception>()),
          );
          expect(forms, hasLength(start));
          final after = sent.length;
          for (final chapter in chapters) {
            final offline = await repo.offlineText(detail, chapter, token);
            expect(
              offline.body,
              contains('公开正文${chapter.uri.pathSegments.last}'),
            );
          }
          expect(sent, hasLength(after));
          await repo.setLegadoReadingQueries(await entry(), true);
          await repo.setSourcesEnabled(kind, {source.id}, false);
          await repo.setSourcesEnabled(
            kind,
            {source.id},
            true,
            reviewed: [await entry()],
          );
          expect((await entry()).readingQueries, isFalse);
          await repo.setLegadoReadingQueries(await entry(), true);
          final prior = await entry();
          final changed = await repo.importSources([
            _readingQuerySource(description: '版本乙'),
          ], subscription: subscription);
          expect(changed.updated, 1);
          expect((await entry()).readingQueries, isFalse);
          await expectLater(
            repo.setLegadoReadingQueries(prior, true),
            throwsFormatException,
          );
        },
        subscription: subscription,
        custom: (req, index) async {
          final path = req.uri.path;
          final res = req.response;
          if (req.method == 'POST') {
            final body = await utf8.decoder.bind(req).join();
            forms.add('$path $body');
            postedCookies.add(req.headers.value('Cookie'));
            res.headers.contentType = ContentType.json;
            res.headers.add('Set-Cookie', 'not_visible=true; Secure; Path=/');
            if (path == '/api/book/info') {
              res.write('{"writer":"司马乙"}');
            } else if (path == '/apiv1/book/chapter') {
              res.write('{"data":[{"title":"第一章"},{"title":"第二章"}]}');
            } else if (path == '/api/chapters' &&
                jsonDecode(body)['bookId'] == 7) {
              res.write(
                '{"chapters":[{"title":"第一章","url":"/chapter/1"},{"title":"第二章","url":"/chapter/2"}]}',
              );
            } else if (path == '/api/reader_js.php') {
              xhr.add(req.headers.value('X-Requested-With'));
              if (redirect) {
                res.statusCode = 302;
                res.headers.set('Location', '/unexpected');
              } else {
                final id = Uri.splitQueryString(body)['chapterid'];
                res.write(jsonEncode({'text': '公开正文$id。' * 24}));
              }
            } else {
              res.statusCode = 404;
            }
          } else {
            regularCookies.add(req.headers.value('Cookie'));
            if (path == '/lookup') {
              res.headers.add('Set-Cookie', 'lang=cn; Secure; Path=/');
              res.write('<li><a href="/works/7" data-id="7">春秋</a></li>');
            } else if (path == '/works/7') {
              res.write('<h1 data-id="7">春秋</h1><p>旧版</p>');
            } else if (path.startsWith('/chapter/')) {
              res.write('<article>请求本站正文</article>');
            } else {
              res.statusCode = 404;
            }
          }
        },
      );
    },
  );

  testWidgets(
    'same numeric form in the latest field and TOC is handed off once but never reused for refresh or cookies',
    (_) async {
      // Same URL option and selector layout as the catalogue's JSON API rule.
      const endpoint = 'https://$_directHost/apiv1/book/chapter';
      const query = r'''{'method':'POST','body':'bid={{$.id}}'}''';
      final source = parseBookSourceRecord({
        'bookSourceName': '同页目录查询',
        'bookSourceUrl': 'https://$_directHost/',
        'searchUrl': '/search?keyword={{key}}',
        'ruleSearch': {
          'bookList': r'$.data.list',
          'name': r'$.title',
          'bookUrl': r'''/detail,{"method":"POST","body":"bid={{$.id}}"}''',
        },
        'ruleBookInfo': {
          'init': r'$.data',
          'name': r'$.title',
          'lastChapter':
              '$endpoint,$query<js>java.ajax(result)</js>'
              r'$.data[-1].title',
          'tocUrl': '$endpoint,$query',
        },
        'ruleToc': {
          'chapterList': r'$.data[*]',
          'chapterName': r'$.title',
          'chapterUrl': r'$.url',
        },
        'ruleContent': {'content': r'$.content'},
      });
      final actions = <String>[];
      var calls = 0;
      await _withDirectSource(
        source,
        (app, sent) async {
          final repo = app.books;
          Future<BookSourceEntry> entry() async =>
              (await repo.sourceEntry(BookKind.text, source.id))!;
          await repo.setLegadoReadingQueries(await entry(), true);
          final hit = await _directHit(repo, source, CancellationToken());
          final token = CancellationToken();
          final detail = await repo.details(hit, token);
          expect(detail.latestChapter, '第1章', reason: '$sent $actions');
          expect(
            (await repo.chapters(detail, token)).single.title,
            '第1章',
            reason: '$sent $actions',
          );
          expect(actions, ['/detail bid=7', '/apiv1/book/chapter bid=7']);
          expect(
            (await repo.chapters(detail, token, refresh: true)).single.title,
            '第2章',
          );
          expect(calls, 2);
          final reopened = await repo.details(hit, token);
          expect(reopened.latestChapter, '第3章');
          expect(
            (await repo.chapters(
              reopened,
              CancellationToken(),
              refresh: true,
            )).single.title,
            '第4章',
          );
          await repo.setLegadoCookies(await entry(), true);
          final fresh = await repo.details(hit, token);
          expect(fresh.latestChapter, '第5章');
          expect((await repo.chapters(fresh, token)).single.title, '第6章');
          expect(calls, 6);
        },
        custom: (req, index) async {
          final res = req.response;
          res.headers.contentType = ContentType.json;
          if (req.method == 'POST') {
            final body = await utf8.decoder.bind(req).join();
            actions.add('${req.uri.path} $body');
            if (body != 'bid=7') {
              res.statusCode = 400;
              return;
            }
          }
          if (req.uri.path == '/search') {
            res.write('{"data":{"list":[{"title":"春秋","id":7}]}}');
          } else if (req.uri.path == '/detail') {
            res.write('{"data":{"title":"春秋","id":7}}');
          } else if (req.uri.path == '/apiv1/book/chapter') {
            calls++;
            res.write('{"data":[{"title":"第$calls章","url":"/read/$calls"}]}');
          } else {
            res.statusCode = 404;
          }
        },
      );
    },
  );
}
