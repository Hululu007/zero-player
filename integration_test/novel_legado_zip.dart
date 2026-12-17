part of 'novel_legado_native_test.dart';

void _legadoZip() {
  testWidgets('reviewed ZIP books search, read metadata, download and reopen offline', (
    _,
  ) async {
    const host = 'index.fixture.example';
    const siteHost = 'read.fixture.example';
    const zipPath = '/static/book/zip/1/23.zip';
    Map fixture() {
      final raw = _originalRule('api.meiguixsapp.com', 'getZipStringContent');
      // The old domain is quarantined. Replay its rules only under the
      // fixture's declared reading host and explicit search URL.
      expect(
        quarantinedBookSource(
          parseBookSourceRecord(raw, stageSearchSites: true),
        ),
        isTrue,
      );
      return {
        ...raw,
        'bookSourceUrl': 'https://$siteHost/',
        'searchUrl': (raw['searchUrl'] as String).replaceFirst(
          'api.meiguixsapp.com',
          host,
        ),
        'ruleSearch': {
          ...raw['ruleSearch'] as Map,
          'bookList': (raw['ruleSearch']['bookList'] as String).replaceFirst(
            'statics.rungean.com',
            siteHost,
          ),
        },
      };
    }

    final record = Platform.isWindows
        ? fixture()
        : {
            'bookSourceName': '压缩目录',
            'bookSourceUrl': 'https://$siteHost/',
            'searchUrl':
                'https://$host/api/v1/novelsearch?content={{key}}&pageIndex={{page}}&pageSize=20&type=2',
            'ruleSearch': {
              'bookList':
                  r''' +<js>JSON.parse(result).data.list.map(bk=>({a:bk.name,
        h:"http://read.fixture.example/static/book/zip/1/"+bk.bookId+".zip,{'type':'zip'}"}))</js>'''
                      .trim(),
              'name': 'a',
              'bookUrl': 'h',
            },
            'ruleBookInfo': {
              'init':
                  '''<js>JSON.parse(java.getZipStringContent(result,'detail.json')).data</js>''',
              'name': 'name',
              'intro': 'intro',
              'wordCount': 'wordNum',
            },
            'ruleToc': {
              'chapterList':
                  ''' +<js>JSON.parse(java.getZipStringContent(result,'chapter.json')).data</js>'''
                      .trim(),
              'chapterName': 'name',
              'chapterUrl': 'content_url',
            },
            'ruleContent': {'content': '<js>result</js>##一秒记住.*免费阅读！'},
          };
    final source = parseBookSourceRecord(record, stageSearchSites: true);
    expect(source.endpoint.host, siteHost);
    expect(source.declaredLegadoSearch?.host, host);
    expect(() => parseBookSourceRecord(record), throwsFormatException);
    expect(BookSource.fromJson(source.toJson()).id, source.id);
    expect(source.legado!.cautions.join(), contains('ZIP'));
    final temp = await VerifiedTempDirectory.create('legado-zip-');
    final bytes = ZipEncoder().encode(
      Archive()
        ..addFile(
          ArchiveFile.string(
            'detail.json',
            '{"data":{"name":"春秋","author":"作者","chapterUpdateTime":1672502400000,"wordNum":123,"chapterName":"第二章","intro":"压缩详情","picture":""}}',
          ),
        )
        ..addFile(
          ArchiveFile.string(
            'chapter.json',
            '{"data":[{"name":"第一章","content_url":"/text/1"},{"name":"第二章","content_url":"http://$siteHost/text/2"}]}',
          ),
        ),
    );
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
              final errors = <String>[];
              Future<List<Book>> search() async => (await repo.find(
                kind,
                '春秋',
                token,
                sourceId: source.id,
                onSourceFailure: (_, e) => errors.add('$e'),
              )).books;
              await repo.setSourcesEnabled(kind, {source.id}, true);
              expect(await search(), isEmpty);
              expect(site.requests, isEmpty);
              await repo.setSourcesEnabled(kind, {source.id}, false);
              await repo.setSourcesEnabled(
                kind,
                {source.id},
                true,
                reviewed: [(await repo.sourceEntry(kind, source.id))!],
              );
              errors.clear();
              final books = await search();
              expect(books, hasLength(1), reason: '$errors');
              final book = Book.fromJson(books.single.toJson());
              expect(book.uri, Uri.https(siteHost, zipPath));
              expect(book.request, contains('"type":"zip"'));
              final details = await repo.details(book, token);
              expect(details.description, '压缩详情');
              expect(details.wordCount, '123');
              final chapters = await repo.chapters(details, token);
              expect(chapters.map((c) => c.title), ['第一章', '第二章']);
              expect(site.requests.map((uri) => uri.path), [
                '/api/v1/novelsearch',
                zipPath,
                zipPath,
              ]);
              expect(site.requests.first.host, host);
              expect(
                site.requests.skip(1).every((u) => u.host == siteHost),
                isTrue,
              );
              final task = app.bookDownloads.start(
                details,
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
              final count = site.requests.length;
              expect(
                (await repo.offlineText(details, chapters.last, token)).body,
                '正文2',
              );
              expect(site.requests.length, count);
            } finally {
              await app.close();
            }
          },
          host: host,
          extraHosts: {siteHost},
          respond: (req) async {
            final res = req.response;
            if (req.uri.path == zipPath) {
              res.headers.contentType = ContentType('application', 'zip');
              res.add(bytes);
            } else if (req.uri.path == '/api/v1/novelsearch') {
              res.headers.contentType = ContentType.json;
              res.write(
                '{"data":{"list":[{"bookId":23,"name":"春秋","author":"作者","wordNum":12,"chapterUpdateTime":1672502400000,"categoryName":"历史"}]}}',
              );
            } else {
              res.headers.contentType = ContentType.text;
              res.write('正文${req.uri.pathSegments.last}一秒记住本站免费阅读！');
            }
            await res.close();
          },
        ),
        _LocalNetwork(),
      );
    } finally {
      await temp.delete();
    }
  });

  testWidgets('ZIP helpers reuse one reviewed URL for text and signed bytes', (
    _,
  ) async {
    const host = 'catalogue.fixture.example';
    var approved = true;
    var redirect = false;
    final source = parseBookSourceRecord({
      'bookSourceName': 'ZIP 辅助读取',
      'bookSourceUrl': 'https://$host',
      'searchUrl': '/s?q={{key}}',
      'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
      'ruleBookInfo': {
        'name': 'h1@text',
        'intro': r'''@js:
var url=baseUrl.replace('/book','/data.zip');
java.getZipStringContent(url,'intro.txt','UTF-8')+java.getZipByteArrayContent(url,'code.bin')[0]''',
      },
      'ruleContent': {'content': 'p@text'},
    });
    final bytes = ZipEncoder().encode(
      Archive()
        ..addFile(ArchiveFile.string('intro.txt', '内容'))
        ..addFile(ArchiveFile.bytes('code.bin', [255, 0])),
    );
    await HttpOverrides.runWithHttpOverrides(
      () => withPublicationCatalogue(
        (site) async {
          final http = MediaHttpClient();
          try {
            final client = LegadoBookClient(
              DocumentClient(http),
              allowPage: (s, u) =>
                  approved && s.id == source.id && u.host == host,
            );
            final book = Book(
              source.id,
              source.kind,
              '书',
              '作者',
              Uri.https(host, '/book'),
            );
            final detail = await client.details(
              source,
              book,
              CancellationToken(),
            );
            expect(detail.description, '内容-1');
            expect(site.requests.map((e) => e.path), ['/book', '/data.zip']);
            redirect = true;
            await expectLater(
              client.details(source, book, CancellationToken()),
              throwsA(isA<RemoteFailure>()),
            );
            expect(site.requests.map((e) => e.path), [
              '/book',
              '/data.zip',
              '/book',
              '/data.zip',
            ]);
            approved = false;
            final zipBook = Book(
              source.id,
              source.kind,
              '书',
              '作者',
              Uri.https(host, '/data.zip'),
              request: 'https://$host/data.zip,{"type":"zip"}',
            );
            await expectLater(
              client.details(source, zipBook, CancellationToken()),
              throwsA(isA<FormatException>()),
            );
            expect(site.requests, hasLength(4));
          } finally {
            http.close();
          }
        },
        respond: (req) async {
          if (req.uri.path == '/book') {
            req.response.headers.contentType = ContentType.html;
            req.response.write('<h1>书</h1>');
          } else if (redirect) {
            req.response.statusCode = 302;
            req.response.headers.set('Location', '/other');
          } else {
            req.response.add(bytes);
          }
          await req.response.close();
        },
      ),
      _LocalNetwork(),
    );
  });
}
