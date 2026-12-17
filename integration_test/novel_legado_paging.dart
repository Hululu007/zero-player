part of 'novel_legado_native_test.dart';

void _legadoPaging() {
  testWidgets(
    'scripted directory and chapter indexes run once and preserve offline order',
    (_) async {
      const host = 'paging.fixture.example';
      final toc = Platform.isWindows
          ? _originalRule('www.sosadfun.org', '#end@href')['ruleToc']
          : {
              'chapterList': 'ol a',
              'chapterName': 'text',
              'chapterUrl': 'href',
              'nextTocUrl': r'''#end@href
@js:
n=parseInt(result[0].match(/\/(\d+)\.html/)[1]);
list=[];
for (i=2;i<=n;i++)
list.push(i+".html");
list''',
            };
      final source = parseBookSourceRecord({
        'bookSourceName': '分页目录',
        'bookSourceUrl': 'https://$host',
        'ruleBookInfo': {'tocUrl': '#toc@href'},
        'ruleToc': toc,
        'ruleContent': {
          'content': 'p@text@js:java.put("end", String(page)); result',
          'subContent': '#note@text@js:result+"（共"+java.get("end")+"页）"',
          'nextContentUrl': r'''a@href@js:
            if (result.length < 3) throw Error("only on first page");
            result''',
          'replaceRegex': '##广告##',
        },
      });
      final temp = await VerifiedTempDirectory.create('legado-paging-');
      final token = CancellationToken();
      final pageThree = Completer<void>();
      var overlapped = false;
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
                await repo.importSources([source]);
                final entry = (await repo.sourceEntry(
                  BookKind.text,
                  source.id,
                ))!;
                expect(entry.rulesReviewed, isFalse);
                expect(entry.source.legado!.cautions.join(), contains('补充内容'));
                await repo.setSourcesEnabled(
                  BookKind.text,
                  {source.id},
                  true,
                  reviewed: [entry],
                );
                final book = Book(
                  source.id,
                  BookKind.text,
                  '春秋',
                  '甲',
                  Uri.https(host, '/book'),
                );
                final chapters = await repo.chapters(book, token);
                expect(chapters.map((c) => c.title), [
                  '第一章',
                  '第二章',
                  '第三章',
                  '第四章',
                ]);
                final catalog = [for (var i = 1; i <= 4; i++) '/toc/$i.html'];
                expect(
                  site.requests
                      .map((u) => u.path)
                      .where((p) => p.startsWith('/toc/')),
                  unorderedEquals(catalog),
                );
                // Whole-book downloads independently refresh the directory.
                final opened = site.requests.length;
                final task = app.bookDownloads.start(
                  book,
                  chapters,
                  const BookDownloadPlan(
                    1,
                    4,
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
                expect(
                  task.savedChapterIds,
                  containsAll(chapters.map((c) => c.id)),
                );
                expect(overlapped, isTrue);
                final count = site.requests.length;
                final paths = site.requests.skip(opened).map((u) => u.path);
                expect(
                  paths.where((p) => p.startsWith('/toc/')),
                  unorderedEquals(catalog),
                );
                expect(
                  paths.where((p) => p.startsWith('/read/')),
                  unorderedEquals([
                    for (var i = 1; i <= 4; i++)
                      for (var k = 1; k <= 3; k++) '/read/$i/$k',
                  ]),
                );
                for (final (index, item) in chapters.indexed) {
                  final offline = await repo.offlineText(
                    Book.fromJson(book.toJson()),
                    BookChapter.fromJson(item.toJson()),
                    token,
                  );
                  final i = index + 1;
                  expect(
                    offline.body,
                    '第$i章第1页\n\n第$i章第2页\n\n第$i章第3页\n\n附言$i（共3页）',
                  );
                }
                expect(site.requests, hasLength(count));
              } finally {
                await app.close();
              }
            },
            host: host,
            respond: (req) async {
              final parts = req.uri.pathSegments;
              req.response.headers.contentType = ContentType.html;
              if (req.uri.path == '/book') {
                req.response.write('<a id="toc" href="/toc/1.html">目录</a>');
              } else if (parts.first == 'toc') {
                final i = int.parse(parts[1].split('.').first);
                if (i == 2) {
                  await Future<void>.delayed(const Duration(milliseconds: 60));
                }
                final name = '一二三四'[i - 1];
                req.response.write(
                  '<ol><li><a href="/read/$i/1">第$name章</a></li></ol>',
                );
                if (i == 1) {
                  req.response.write('<a id="end" href="/toc/4.html">末页</a>');
                }
              } else if (parts.first == 'read') {
                final i = int.parse(parts[1]);
                if (i == 1 && parts.last == '2') {
                  await pageThree.future.timeout(
                    const Duration(seconds: 2),
                    onTimeout: () {},
                  );
                  overlapped = pageThree.isCompleted;
                }
                if (i == 1 && parts.last == '3' && !pageThree.isCompleted) {
                  pageThree.complete();
                }
                req.response.write('<p>第$i章第${parts.last}页广告</p>');
                if (parts.last == '1') {
                  req.response.write('<div id="note">附言$i广告</div>');
                  req.response.write(
                    '<a href="2">2</a><a href="/read/$i/2">2</a><a href="3">3</a>',
                  );
                  if (i < 4) {
                    req.response.write(
                      '<a href="/read/${i + 1}/1">继续</a><a href="4">越界</a>',
                    );
                  }
                } else {
                  req.response.write('<div id="note">其他页面</div>');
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
    },
  );
}
