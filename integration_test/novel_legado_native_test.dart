import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:enough_convert/big5.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/application/legado_online_speech.dart';
import 'package:zero_player/features/books/data/book_download_coordinator.dart';
import 'package:zero_player/features/books/data/legado/legado_browser.dart';
import 'package:zero_player/features/books/data/legado/legado_client.dart';
import 'package:zero_player/features/books/data/legado/legado_rate.dart';
import 'package:zero_player/features/books/data/legado/legado_memory.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/book_store.dart';
import 'package:zero_player/features/books/data/books_repository.dart';
import 'package:zero_player/features/books/domain/book_download_plan.dart';
import 'package:zero_player/features/books/data/legado/legado_script.dart';
import 'package:zero_player/features/books/data/legado/legado_worker.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_source_risk.dart'
    show quarantinedBookSource;
import 'package:zero_player/features/books/domain/legado_web_options.dart';
import 'package:zero_player/features/books/domain/legado_packages.dart';
import 'package:zero_player/features/books/presentation/book_sources_page.dart';
import 'package:zero_player/features/books/presentation/book_discovery_view.dart';

import 'package:zero_player/features/supervision/domain/supervision_rules.dart';

import '../test_support/publication_catalogue_fixture.dart';
import '../test_support/legado_illustration_fixture.dart';
import '../test_support/legado_font_fixture.dart';
import '../test_support/verified_temp_directory.dart';

part 'novel_legado_batch.dart';
part 'novel_legado_connections.dart';
part 'novel_legado_codecs.dart';
part 'novel_legado_metadata.dart';
part 'novel_legado_fields.dart';
part 'novel_legado_web.dart';
part 'novel_legado_search_site.dart';
part 'novel_legado_reading_site.dart';
part 'novel_legado_files.dart';
part 'novel_legado_page_calls.dart';
part 'novel_legado_big5.dart';
part 'novel_legado_cache.dart';
part 'novel_legado_choices.dart';
part 'novel_legado_zip.dart';
part 'novel_legado_fonts.dart';
part 'novel_legado_selectors.dart';
part 'novel_legado_jsoup.dart';
part 'novel_legado_cookies.dart';
part 'novel_legado_search_pages.dart';
part 'novel_legado_post.dart';
part 'novel_legado_reading_queries.dart';
part 'novel_legado_catalog_pages.dart';
part 'novel_legado_book_lookup.dart';
part 'novel_legado_list_details.dart';
part 'novel_legado_paging.dart';
part 'novel_legado_headers.dart';
part 'novel_legado_init_scope.dart';
part 'novel_legado_variables.dart';
part 'novel_legado_fragments.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  _legadoInitScope();
  _legadoPageVariables();
  _legadoFragments();
  testWidgets('Legado row bindings and list-based next links run in QuickJS', (
    tester,
  ) async {
    final source = parseBookSourceRecord({
      'bookSourceName': '测试书源',
      'bookSourceUrl': 'https://novels.example',
      'searchUrl': '/search',
      'ruleSearch': {
        'bookList': 'li',
        'name': 'a@text@js:java.put("title",result); result',
        'bookUrl': '@js:"/read/"+java.get("title")',
      },
      'ruleContent': {
        'content': 'p@text',
        'nextContentUrl': 'a@href@js:result.filter(s=>s.endsWith("2"))',
      },
    });
    final result = await runLegadoJob(
      LegadoJob(
        source,
        source.endpoint,
        LegadoOperation.books,
        input: '<ul><li><a>one</a></li><li><a>two</a></li></ul>',
      ),
      CancellationToken(),
    );
    expect(result.books.map((b) => b.uri.path), ['/read/one', '/read/two']);
    final chapter = await runLegadoJob(
      LegadoJob(
        source,
        source.endpoint,
        LegadoOperation.content,
        input: '<p>正文</p><a href="/1">1</a><a href="/2">2</a>',
      ),
      CancellationToken(),
    );
    expect(chapter.links, ['/2']);
  });
  testWidgets(
    'Legado dynamic URL, query encoding, DOM methods and time helpers',
    (tester) async {
      final source = parseBookSourceRecord({
        'bookSourceUrl': 'https://novels.example',
        'bookSourceName': '测试',
        'searchUrl':
            '/q?q={{java.put("term",key)}}&offset={{Math.max(page-1,0)*15}}',
        'ruleSearch': {
          'bookList': 'li',
          'name': '''@js:java.getElement("a").text()+"-"+java.get("term")''',
          'bookUrl': '@js:java.getElements("a").first().attr("href")',
          'author': '@js:java.timeFormat(1609459200000,"yyyy")',
        },
        'ruleContent': {'content': 'p@text'},
      });
      final token = CancellationToken();
      final address = await runLegadoJob(
        LegadoJob(
          source,
          source.endpoint,
          LegadoOperation.address,
          address: source.legado!.search,
          query: '春&秋',
          page: 3,
        ),
        token,
      );
      expect(Uri.parse(address.links.single).queryParameters, {
        'q': '春&秋',
        'offset': '30',
      });
      final rows = await runLegadoJob(
        LegadoJob(
          source,
          source.endpoint,
          LegadoOperation.books,
          input: '<li><a href="/one">一</a></li>',
          variables: address.variables,
        ),
        token,
      );
      expect(rows.books.single.title, '一-春&秋');
      expect(rows.books.single.uri.path, '/one');
      expect(rows.books.single.author, '2021');
      final jsonRule = parseBookSourceRecord({
        'bookSourceUrl': 'https://novels.example',
        'bookSourceName': '测试',
        'searchUrl': '/q?q={{key}}',
        'ruleSearch': {
          'bookList': r'$.items',
          'name': r'@js:"{{$.label}}" + "卷"',
          'bookUrl': r'$.path',
        },
        'ruleContent': {'content': 'p@text'},
      });
      final items = await runLegadoJob(
        LegadoJob(
          jsonRule,
          jsonRule.endpoint,
          LegadoOperation.books,
          input: r'{"items":[{"label":"书\"名","path":"/one"}]}',
        ),
        token,
      );
      expect(items.books.single.title, '书"名卷');
    },
  );
  _scriptCases();
  _titleFormatting();
  _webPages();
  _batchDownloads();
  _metadataDownloads();
  _fieldDownloads();
  testWidgets(
    'Legado inline media downloads and reopens in a private library',
    (_) => checkLegadoIllustrations(),
  );
  _reviewedSearch();
  _searchSite();
  _readingSite();
  _legadoFiles();
  _legadoPageCalls();
  _legadoBig5();
  _legadoCache();
  _legadoChoices();
  _legadoZip();
  _legadoFonts();
  _legadoSelectors();
  _legadoJsoup();
  _legadoCookies();
  _legadoSearchPages();
  _legadoPostResponses();
  _legadoReadingQueries();
  _legadoCatalogPages();
  _legadoBookLookup();
  _legadoListDetails();
  _legadoPaging();
  _legadoHeaders();
  _scriptConnections();
  _scriptCodecs();
  testWidgets(
    'online voice converts a non-PCM16 WAV through the bundled audio decoder',
    (tester) async {
      final bytes = Uint8List(8044);
      ByteData.sublistView(bytes)
        ..setUint32(0, 0x52494646)
        ..setUint32(4, 8036, Endian.little)
        ..setUint32(8, 0x57415645)
        ..setUint32(12, 0x666d7420)
        ..setUint32(16, 16, Endian.little)
        ..setUint16(20, 1, Endian.little)
        ..setUint16(22, 1, Endian.little)
        ..setUint32(24, 8000, Endian.little)
        ..setUint32(28, 8000, Endian.little)
        ..setUint16(32, 1, Endian.little)
        ..setUint16(34, 8, Endian.little)
        ..setUint32(36, 0x64617461)
        ..setUint32(40, 8000, Endian.little);
      bytes.fillRange(44, bytes.length, 128);
      final clip = await decodeOnlineSpeech(bytes, CancellationToken());
      expect(clip.duration.inMilliseconds, closeTo(1000, 3));
    },
  );
  testWidgets('network novel sources expose three GitHub sections', (
    tester,
  ) async {
    final root = await VerifiedTempDirectory.create('novel-sources-');
    final services = AppServices.scoped(root.directory, AppDatabase.memory());
    try {
      await services.settings.load();
      await services.supervision.load();
      final caution = parseBookSourceRecord({
        'bookSourceUrl': 'https://reader.example',
        'bookSourceName': '审核示例书源',
        'searchUrl': '/search?q={{key}}',
        'ruleContent': {'content': 'p@text@js:result.trim()'},
      });
      await services.books.importSources([caution]);
      await services.books.store.saveSubscription(
        BookSourceSubscription(LegadoPackage.curated.url(), 1, 1),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: BookSourcesPage(services: services, kind: BookKind.text),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('导入书源'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('从 GitHub 加载书源、订阅和朗读'));
      await tester.pumpAndSettle();
      expect(find.text('XIU2 精品书源'), findsOneWidget);
      expect(find.text('通过所选地址刷新一次，保留原订阅链接'), findsOneWidget);
      await tester.tap(find.text('通过作者的 GitHub Pages 加载'));
      await tester.pumpAndSettle();
      expect(find.text('已订阅 · 点击刷新'), findsOneWidget);
      expect(find.text('raw.githubusercontent.com'), findsOneWidget);
      for (final (tab, label) in [('订阅源', '阅读 APP 源目录'), ('在线朗读', '三舞313')]) {
        await tester.ensureVisible(find.text(tab).last);
        await tester.tap(find.text(tab).last);
        await tester.pumpAndSettle();
        expect(find.text(label), findsOneWidget);
      }
      await tester.tap(find.text('关闭').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('搜索渠道'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '审核示例书源');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      final toggle = find.descendant(
        of: find.widgetWithText(ListTile, '审核示例书源'),
        matching: find.byType(Switch),
      );
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(find.textContaining('隔离环境'), findsWidgets);
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(toggle).value, isFalse);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认启用'));
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(toggle).value, isTrue);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await services.close();
      await root.delete();
    }
  });
}

void _scriptCases() {
  testWidgets(
    'Legado chapter labels, Han folding, byte arrays and UTC offset',
    (_) async {
      final source = parseBookSourceRecord({
        'bookSourceUrl': 'https://novels.example',
        'bookSourceName': '编码测试',
        'searchUrl': '/q?q={{key}}',
        'ruleSearch': {
          'bookList': r'$.books',
          'name': r'@JSON:{$.title}、{$.author}',
          'bookUrl': r'/book/{{parseInt(java.getString("$.id"))}}',
        },
        'ruleContent': {
          'content': '''@js:[
          java.toNumChapter("第一万零二十章 测试"),
          java.t2s("網絡小說"),
          java.timeFormatUTC(0,"yyyy-MM-dd HH:mm:ss.SSS",28800000),
          java.timeFormatUTC(12,"yyyy-MM-dd'T'HH:mm:ss.SSSXXX",20700000),
          java.timeFormatUTC(0,"D u kk:mm Z",-12600000),
          java.bytesToStr(java.strToBytes("中文","gbk"),"gbk"),
          java.bytesToStr(java.base64DecodeToByteArray(java.base64Encode("字节"))),
          java.decodeURI(java.encodeURI("A +中文","GBK"),"GBK"),
          java.encodeURI("A +B"),
          java.bytesToStr(java.hexDecodeToByteArray(java.hexEncodeToString("汉字")))
        ].join("|")''',
        },
      });
      final result = await runLegadoJob(
        LegadoJob(
          source,
          source.endpoint,
          LegadoOperation.content,
          input: '<p>内容</p>',
        ),
        CancellationToken(),
      );
      expect(
        result.content,
        '第10020章|网络小说|1970-01-01 08:00:00.000|'
        '1970-01-01T05:45:00.012+05:45|365 3 20:30 -0330|'
        '中文|字节|A +中文|A+%2BB|汉字',
      );
      final search = await runLegadoJob(
        LegadoJob(
          source,
          source.endpoint,
          LegadoOperation.books,
          input: '{"books":[{"title":"春秋","author":"作者","id":"0123"}]}',
        ),
        CancellationToken(),
      );
      expect(search.books.single.title, '春秋、作者');
      expect(search.books.single.uri.path, '/book/123');
    },
  );

  testWidgets('QuickJS resolves a long result list in a single script', (
    _,
  ) async {
    final source = parseBookSourceRecord({
      'bookSourceUrl': 'https://novels.example',
      'bookSourceName': '多条结果',
      'searchUrl': '/q?q={{key}}',
      'ruleSearch': {
        'bookList': '''@js:
          if (typeof sendMessage !== "undefined") throw Error("exposed");
          java.getElements("a").toArray().map(a => ({
            title: a.text(), path: a.attr("href")
          }))''',
        'name': r'$.title',
        'bookUrl': r'$.path',
      },
      'ruleContent': {'content': 'p@text'},
    });
    final rows = await runLegadoJob(
      LegadoJob(
        source,
        source.endpoint,
        LegadoOperation.books,
        input: List.generate(32, (i) => '<a href="/$i">第$i本</a>').join(),
      ),
      CancellationToken(),
    );
    expect(rows.books, hasLength(32));
    expect(rows.books.last.title, '第31本');
    expect(rows.books.last.uri.path, '/31');
  });
  testWidgets(
    'DOM references survive filtering, sibling reads and chained rules',
    (_) async {
      final source = parseBookSourceRecord({
        'bookSourceUrl': 'https://novels.example',
        'bookSourceName': '节点上下文',
        'searchUrl': '/q?q={{key}}',
        'ruleSearch': {
          'bookList': '''li>a@js:result.toArray()
          .filter(e => e.parent().attr("data-id") !== "0")
          .sort((a,b) => +a.parent().attr("data-id") - +b.parent().attr("data-id"))''',
          'name': '''text@js:result + java.getString("data-suffix")''',
          'bookUrl': 'href',
          'author': '@js:result.nextElementSibling().text()',
        },
        'ruleContent': {
          'content': '''@js:
          const doc = org.jsoup.Jsoup.parse(src);
          doc.select("article>*").not("p,span").remove();
          doc.select("p").html() + java.getString("h3@text##^原##旧")''',
        },
      });
      final rows = await runLegadoJob(
        LegadoJob(
          source,
          source.endpoint,
          LegadoOperation.books,
          input: [
            '<ul>',
            for (final i in [2, 0, 1])
              '<li data-id="$i"><a href="/$i" data-suffix="卷">第$i</a><b>作者$i</b></li>',
            '</ul>',
          ].join(),
        ),
        CancellationToken(),
      );
      expect(rows.books.map((b) => b.title), ['第1卷', '第2卷']);
      expect(rows.books.first.author, '作者1');
      expect(rows.books.last.uri.path, '/2');
      final chapter = await runLegadoJob(
        LegadoJob(
          source,
          source.endpoint,
          LegadoOperation.content,
          input: '<article><p>正文</p><h3>原标题</h3></article>',
        ),
        CancellationToken(),
      );
      expect(chapter.content, '正文旧标题');
    },
  );

  testWidgets('JS cannot swallow document guards or exceed the call budget', (
    _,
  ) async {
    LegadoJob job(String script) {
      final source = parseBookSourceRecord({
        'bookSourceUrl': 'https://novels.example',
        'bookSourceName': '辅助请求',
        'searchUrl': '/q?q={{key}}',
        'ruleContent': {'content': '@js:$script'},
      });
      return LegadoJob(
        source,
        source.endpoint,
        LegadoOperation.content,
        input: '<p>正文</p>',
      );
    }

    final request = job('try {java.ajax("/more")} catch(e) {"隐藏错误"}');
    await expectLater(
      runLegadoJob(request, CancellationToken()),
      throwsA(
        isA<LegadoNeedsDocument>().having((e) => e.address, 'url', '/more'),
      ),
    );
    final chapter = await runLegadoJob(
      request.withDocuments({'/more': '补充正文'}),
      CancellationToken(),
    );
    expect(chapter.content, '补充正文');
    final viaGet = await runLegadoJob(
      job('java.get("/more",{}).body()').withDocuments({'/more': '辅助正文'}),
      CancellationToken(),
    );
    expect(viaGet.content, '辅助正文');
    await expectLater(
      runLegadoJob(
        job('for(let i=0;i<4100;i++) java.md5Encode("a");"不完整"'),
        CancellationToken(),
      ),
      throwsFormatException,
    );
  });
}

class _LocalNetwork extends HttpOverrides {}

void _reviewedSearch() {
  testWidgets(
    'reviewed mobile search sends one query and keeps chapters on the original site',
    (_) async {
      final temp = await VerifiedTempDirectory.create('legado-form-');
      try {
        final posted = <String>[];
        await HttpOverrides.runWithHttpOverrides(
          () => withPublicationCatalogue(
            (server) async {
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
                  'bookSourceName': '双站查询示例',
                  'bookSourceUrl': 'https://www.fixture.example',
                  'searchUrl':
                      r'''@js:url="https://m.fixture.example/search.php,{'method':'POST','body':'keyword={{key}}&page={{page}}'}";
              var data=JSON.parse(java.ajax(url));
              java.put("query",data.q);
              result=url;''',
                  'ruleSearch': {
                    'bookList': r'$.items',
                    'name': r'$.title',
                    'bookUrl': r'$.url##m\.##www.',
                    'author': '@get:{query}',
                  },
                  'ruleToc': {
                    'chapterList': 'a',
                    'chapterName': 'text',
                    'chapterUrl': 'href',
                  },
                  'ruleContent': {'content': 'p@text'},
                });
                expect(source.alternateLegadoSearch?.host, 'm.fixture.example');
                expect(source.needsSearchReview, isTrue);
                expect(
                  () => source.resolve(
                    source.endpoint,
                    'https://m.fixture.example/search.php',
                  ),
                  throwsFormatException,
                );
                await repo.importSources([source]);
                Future<List<Book>> find() async => (await repo.find(
                  BookKind.text,
                  '春&秋',
                  token,
                  sourceId: source.id,
                  searchPages: {source.id: 2},
                  onSourceFailure: (_, error) =>
                      debugPrint('Reviewed search fixture: $error'),
                )).books;
                await repo.saveSource(source, {'enabled': true});
                expect(await find(), isEmpty);
                expect(posted, isEmpty);
                await repo.setSourcesEnabled(BookKind.text, {source.id}, false);
                final before = (await repo.sources(
                  BookKind.text,
                )).singleWhere((s) => s.source.id == source.id);
                await repo.setSourcesEnabled(
                  BookKind.text,
                  {source.id},
                  true,
                  reviewed: [before],
                );
                final after = (await repo.sources(
                  BookKind.text,
                )).singleWhere((s) => s.source.id == source.id);
                expect(after.searchReviewed, isTrue);
                final found = await find();
                expect(posted, hasLength(1));
                expect(Uri.splitQueryString(posted.single), {
                  'keyword': '春&秋',
                  'page': '2',
                });
                final book = found.single;
                expect(book.uri.host, 'www.fixture.example');
                expect(book.author, '春&秋');
                final chapter = (await repo.chapters(book, token)).single;
                await repo.download(book, chapter, token);
                expect(
                  (await repo.offlineText(book, chapter, token)).body,
                  '正文',
                );
                expect(server.requests.map((uri) => uri.host), [
                  'm.fixture.example',
                  'www.fixture.example',
                  'www.fixture.example',
                ]);
                await repo.setSourcesEnabled(BookKind.text, {source.id}, false);
                final disabled = (await repo.sources(
                  BookKind.text,
                )).singleWhere((s) => s.source.id == source.id);
                expect(disabled.searchReviewed, isFalse);
              } finally {
                await services.close();
              }
            },
            host: 'www.fixture.example',
            extraHosts: {'m.fixture.example'},
            respond: (req) async {
              final res = req.response;
              if (req.uri.path == '/search.php') {
                final body = await utf8.decoder.bind(req).join();
                posted.add(body);
                res.headers.contentType = ContentType.json;
                res.write(
                  jsonEncode({
                    'q': Uri.splitQueryString(body)['keyword'],
                    'items': [
                      {'title': '春&秋', 'url': 'https://m.fixture.example/1'},
                    ],
                  }),
                );
              } else {
                res.headers.contentType = ContentType(
                  'text',
                  'html',
                  charset: 'utf-8',
                );
                res.write(
                  req.uri.path == '/1'
                      ? '<a href="/chapter">第一章</a>'
                      : '<p>正文</p>',
                );
              }
              await res.close();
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

void _titleFormatting() {
  testWidgets(
    'formatJs keeps numbering across chunks, isolates a broken title and cannot redirect a chapter',
    (_) async {
      final source = parseBookSourceRecord({
        'bookSourceName': '目录测试',
        'bookSourceUrl': 'https://novels.example',
        'searchUrl': '/s',
        'ruleToc': {
          'formatJs': r'''if (index==4) throw Error('bad title');
           chapter.url='/different';
           (++gInt)+' '+index+'/'+chapter.getIndex()+' '+title;''',
        },
        'ruleContent': {
          'content':
              '@js:[book.durChapterTitle,title,chapter.getIndex(),book.getDurChapterIndex()].join("|")',
        },
      });
      final chapters = [
        for (var i = 0; i < 270; i++)
          BookChapter(
            '标题',
            source.endpoint.resolve('/$i'),
            volume: '卷',
            isVip: true,
            variables: const {'cid': '34'},
          ),
      ];
      final token = CancellationToken();
      final list = (await runLegadoJob(
        LegadoJob(
          source,
          source.endpoint,
          LegadoOperation.formatToc,
          chapters: chapters,
        ),
        token,
      )).chapters;
      expect(list.first.title, '1 1/0 标题');
      expect(list[3].title, '标题');
      expect(list.last.title, '269 270/269 标题');
      expect(list.last.id, chapters.last.id);
      expect(list.last.volume, '卷');
      expect(list.last.isVip, isTrue);
      expect(list.last.variables, {'cid': '34'});
      final item = BookChapter.fromJson(list.last.toJson());
      final result = await runLegadoJob(
        LegadoJob(
          source,
          item.uri,
          LegadoOperation.content,
          chapter: item,
          input: '<p>body</p>',
        ),
        token,
      );
      expect(result.content, '${item.title}|${item.title}|269|269');
    },
  );
}
