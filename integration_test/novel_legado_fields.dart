part of 'novel_legado_native_test.dart';

void _fieldDownloads() {
  testWidgets('script chains keep their original JSON row and DOM element', (
    _,
  ) async {
    final source = parseBookSourceRecord({
      'bookSourceName': '脚本链示例',
      'bookSourceUrl': 'https://catalogue.fixture.example',
      'searchUrl': '/search?q={{key}}',
      'ruleSearch': {
        'bookList': 'li',
        'name': 'a@text',
        'author': 'b@text',
        'bookUrl':
            r'''a@data-code<js>result.toLowerCase()</js><js>result + "-" + java.getString("b@text") + "-" + src.attr("data-id")</js>/{{result}}/{{@@a@data-code}}/{{book.author}}''',
      },
      'ruleContent': {'content': 'p@text'},
    });
    final result = await runLegadoJob(
      LegadoJob(
        source,
        source.endpoint,
        LegadoOperation.books,
        input: '<li data-id="9"><a data-code="X">书</a><b>by</b></li>',
      ),
      CancellationToken(),
    );
    expect(result.books.single.uri.path, '/x-by-9/X/by');
  });

  testWidgets(
    'JSON IDs and computed chapter URLs survive directory paging and offline download',
    (_) async {
      final temp = await VerifiedTempDirectory.create('legado-fields-');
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
                  'bookSourceName': '跨页字段示例',
                  'bookSourceUrl': 'https://catalogue.fixture.example',
                  'searchUrl': '/search?q={{key}}',
                  'ruleSearch': {
                    'bookList': r'$.books',
                    'name': r'$.title',
                    'author': r'$.by',
                    'kind':
                        r'@js:book.getName()===java.get("bookName") ? src.tag+book.author : ""',
                    'bookUrl':
                        r'''<js>java.put('cid',Math.floor({{$.Id}}/1000)+1)</js>/book/{{result}}/{{$.Id}}/{{book.getKind()}}''',
                  },
                  'ruleBookInfo': {
                    'name': r'$.Name@put:{bid:$.Id}',
                    'kind': r'$.section',
                    'tocUrl':
                        r'''<js>Math.floor({{$.Id}}/1000)+1</js>/toc/{{result}}/{{$.Id}}/{{book.kind}}''',
                  },
                  'ruleToc': {
                    'chapterList': r'$.chapters',
                    'chapterName': r'$.title',
                    'chapterUrl':
                        r'''@js:"/read/" + java.get("bid") + "/" + chapter.getTitle() + "/" + java.get("cid")''',
                    'updateTime':
                        r'''@js:chapter.getUrl().endsWith("/2") ? java.get("title") : ""''',
                    'isVip': r'''@js:chapter.getTag()==="second"''',
                    'isPay':
                        r'''@js:chapter.isVip && chapter.title==="second"''',
                    'nextTocUrl':
                        r'''@js:page===1 ? book.getTocUrl()+"/2" : ""''',
                  },
                  'ruleContent': {
                    'content': 'p@text',
                    'nextContentUrl': r'''a@href@js:
                        if (nextChapterUrl !== 'https://catalogue.fixture.example/read/1123/second/2' ||
                            !book.tocUrl.endsWith('/toc/2/1123/fiction')) throw Error('missing boundaries');
                        result.filter(s=>s!==nextChapterUrl)''',
                  },
                });
                expect(source.needsScriptReview, isTrue);
                expect(source.legado!.cautions.join(), contains('下一章'));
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
                final rows = (await repo.find(
                  BookKind.text,
                  '书名',
                  token,
                  sourceId: source.id,
                )).books;
                expect(
                  rows.map((item) => item.uri.path),
                  unorderedEquals(['/book/2/1123/xA', '/book/4/3210/yB']),
                );
                final book = rows.firstWhere((b) => b.author == 'A');
                expect(book.variables['cid'], '2');
                final chapters = await repo.chapters(book, token);
                expect(chapters.map((c) => c.uri.path), [
                  '/read/1123/first/2',
                  '/read/1123/second/2',
                ]);
                expect(chapters.last.updatedLabel, 'second');
                expect(chapters.last.isVip, isTrue);
                expect(chapters.last.isPaid, isTrue);
                await repo.download(book, chapters.first, token);
                final count = site.requests.length;
                final saved = await repo.offlineText(
                  book,
                  BookChapter.fromJson(chapters.first.toJson()),
                  token,
                );
                expect(saved.body, contains('第一页'));
                expect(saved.body, contains('第二页'));
                expect(site.requests, hasLength(count));
                expect(
                  site.requests.map((u) => u.path),
                  isNot(contains('/read/1123/second/2')),
                );
              } finally {
                await services.close();
              }
            },
            respond: (req) async {
              req.response.headers.contentType = ContentType.html;
              req.response.write(switch (req.uri.path) {
                '/search' =>
                  '{"books":[{"title":"书名一","Id":1123,"by":"A","tag":"x"},{"title":"书名二","Id":3210,"by":"B","tag":"y"}]}',
                '/book/2/1123/xA' =>
                  '{"Name":"书名一","Id":1123,"section":"fiction"}',
                '/toc/2/1123/fiction' => '{"chapters":[{"title":"first"}]}',
                '/toc/2/1123/fiction/2' => '{"chapters":[{"title":"second"}]}',
                '/read/1123/first/2' => '<p>第一页</p><a href="/more">下页</a>',
                '/more' =>
                  '<p>第二页</p><a href="https://catalogue.fixture.example/read/1123/second/2">下一章</a>',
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
