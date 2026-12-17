part of 'novel_legado_native_test.dart';

void _metadataDownloads() {
  testWidgets(
    'Legado titles survive cache, download and offline catalogue reload',
    (_) async {
      final temp = await VerifiedTempDirectory.create('legado-titles-');
      try {
        await HttpOverrides.runWithHttpOverrides(
          () => withPublicationCatalogue(
            (site) async {
              final services = AppServices.scoped(
                temp.directory,
                AppDatabase.memory(),
              );
              try {
                await services.settings.load();
                await services.supervision.load();
                final repo = services.books;
                final token = CancellationToken();
                final source = parseBookSourceRecord({
                  'bookSourceName': '书名与目录示例',
                  'bookSourceUrl': 'https://catalogue.fixture.example',
                  'searchUrl': '/search?q={{key}}',
                  'ruleSearch': {
                    'bookList': 'li',
                    'name': 'a@text',
                    'bookUrl': 'a@href',
                    'author': 'b@text',
                  },
                  'ruleBookInfo': {
                    'name': 'h1@text',
                    'author': 'b@text',
                    'canReName': '1',
                  },
                  'ruleToc': {
                    'chapterList': 'li',
                    'chapterName': 'a@text',
                    'chapterUrl': 'a@href',
                  },
                  'ruleContent': {
                    'content': 'p@text',
                    'title': 'h1@text@js:result.trim()',
                    'nextContentUrl': 'a@href',
                    'replaceRegex': '##广告',
                  },
                });
                await repo.importSources([
                  source,
                ], subscription: _batchSubscription);
                final entry = await repo.sourceEntry(BookKind.text, source.id);
                expect(entry!.rulesReviewed, isFalse);
                await repo.setSourcesEnabled(
                  BookKind.text,
                  {source.id},
                  true,
                  reviewed: [entry],
                );
                final hit = (await repo.find(
                  BookKind.text,
                  '书名',
                  token,
                  sourceId: source.id,
                )).books.single;
                final book = await repo.details(hit, token);
                expect(book.title, '书名全称');
                expect(book.author, '新笔名');
                expect(book.id, hit.id);
                final chapters = await repo.chapters(book, token);
                final part = chapters.first;
                expect(part.title, '目录简称');
                final first = await repo.readWithFallback(book, part, token);
                expect(first.sourceChapter.title, '第一章 春天');
                expect(first.sourceChapter.ruleTitle, '目录简称');
                expect(first.sourceChapter.id, part.id);
                expect(first.sourceChapter.nextChapterId, chapters.last.id);
                expect(first.text, contains('后半章'));
                expect(first.text, isNot(contains('广告')));
                final count = site.requests.length;
                expect(
                  (await repo.readWithFallback(
                    book,
                    part,
                    token,
                  )).sourceChapter.title,
                  '第一章 春天',
                );
                expect(site.requests, hasLength(count));
                await repo.download(book, part, token);
                final saved = await repo.offlineText(book, part, token);
                expect(saved.evidence!.targetChapter.title, '第一章 春天');
                expect(saved.evidence!.originChapter.ruleTitle, part.title);
                await repo.store.clearReadingCache(book);
                final downloaded = site.requests.length;
                final offline = await repo.readWithFallback(
                  book,
                  BookChapter.fromJson(part.toJson()),
                  token,
                  offlineOnly: true,
                );
                expect(offline.text, first.text);
                expect(offline.sourceChapter.title, first.sourceChapter.title);
                expect(site.requests, hasLength(downloaded));
                expect(
                  (await repo.chapters(book, token, refresh: true)).first.title,
                  first.sourceChapter.title,
                );
                await expectLater(
                  repo.download(book, chapters.last, token),
                  throwsFormatException,
                );
                expect(
                  await repo.store.provenText(book, chapters.last),
                  isNull,
                );
              } finally {
                await services.close();
              }
            },
            respond: (req) async {
              req.response.headers.contentType = ContentType.html;
              req.response.write(switch (req.uri.path) {
                '/search' => '<li><a href="/book">书名</a><b>旧笔名</b></li>',
                '/book' =>
                  '<h1>书名全称</h1><b>作者：新笔名</b><li><a href="/one">目录简称</a></li><li><a href="/two">下一章</a></li>',
                '/one' => '<h1>第一章 春天</h1><p>前半章广告</p><a href="/more">下一页</a>',
                '/more' => '<h1>第二页</h1><p>后半章</p><a href="/two">下一章</a>',
                '/two' => '<h1>色情</h1><p>普通文字</p>',
                _ => '',
              });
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
