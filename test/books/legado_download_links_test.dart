import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:enough_convert/big5.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/data/book_download_coordinator.dart';
import 'package:zero_player/features/books/data/book_download_evidence.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/books_repository.dart';
import 'package:zero_player/features/books/data/legado/legado_client.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_download_plan.dart';

import '../../test_support/publication_catalogue_fixture.dart';
import '../../test_support/verified_temp_directory.dart';

const host = 'text.fixture.example';
final detail = Uri.https(host, '/novel/31');
Map<String, Object> record(String rule) => {
  'bookSourceUrl': 'https://$host',
  'bookSourceName': '春秋书库',
  'searchUrl': '/search?q={{key}}',
  'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
  'ruleBookInfo': {'init': '#info', 'name': 'h1@text', 'downloadUrls': rule},
  'ruleToc': {
    'chapterList': 'li a',
    'chapterName': 'text',
    'chapterUrl': 'href',
  },
  'ruleContent': {'content': 'article@text'},
};
Book sample(BookSource source) =>
    Book(source.id, BookKind.text, '春秋', '甲', detail);

final class _Local extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'ordered file URL list scopes the details row and rejects other origins and instructions',
    () async {
      final source = BookSource.fromJson(
        parseBookSourceRecord(record('a@href')).toJson(),
      );
      expect(source.needsScriptReview, isTrue);
      expect(bookScriptApprovalKey(source), startsWith('downloads-v1:'));
      final http = MediaHttpClient();
      addTearDown(http.close);
      var approved = false;
      final client = LegadoBookClient(
        DocumentClient(http),
        allowPage: (s, u) => approved,
      );
      final doc = Document(
        detail,
        utf8.encode('''
<a href="/outside.txt">外部</a><div id="info"><h1>春秋</h1>
<a href="first.txt">1</a><a href="/novel/first.txt#ignored">重复</a>
<a href="//other.example/steal">跨站</a><a href="/logout">注销</a>
<a href="/get?token=hidden">隐藏</a><a href='/unsafe,{"method":"POST"}'>提交</a>
<a href="javascript:alert(1)">脚本</a><a href="/2.txt">2</a>
<a href="/3.txt">3</a><a href="/4.txt">4</a><a href="/5.txt">5</a></div>'''),
      );
      Future<List<Uri>> load() => client.downloadLinks(
        source,
        sample(source),
        doc,
        CancellationToken(),
      );
      await expectLater(load(), throwsFormatException);
      approved = true;
      expect((await load()).map((v) => v.path), [
        '/novel/first.txt',
        '/2.txt',
        '/3.txt',
        '/4.txt',
      ]);
    },
  );
  test(
    'bundled @put in info.init supplies the file rule after a round trip',
    () async {
      final bytes = await File(
        'assets/catalogs/books/legado/catalog.json.bz2',
      ).readAsBytes();
      final rows =
          (jsonDecode(utf8.decode(BZip2Decoder().decodeBytes(bytes)))['records']
                  as List)
              .cast<Map>();
      final row = rows.firstWhere(
        (r) =>
            r['bookSourceUrl'] == 'https://75jl.com' &&
            r['ruleBookInfo'] is Map &&
            r['ruleBookInfo']['downloadUrls'] == '@get:{d}',
      );
      final source = BookSource.fromJson(
        parseBookSourceRecord(row, stageSearchSites: true).toJson(),
      );
      final book = Book(
        source.id,
        BookKind.text,
        '春秋',
        '甲',
        source.endpoint.resolve('/books/3'),
      );
      final http = MediaHttpClient();
      addTearDown(http.close);
      final client = LegadoBookClient(
        DocumentClient(http),
        allowPage: (s, u) => true,
      );
      final doc = Document(
        book.uri,
        utf8.encode('<a href="/book.txt">TXT下载</a>'),
      );
      expect(
        await client.downloadLinks(source, book, doc, CancellationToken()),
        [source.endpoint.resolve('/book.txt')],
      );
    },
  );

  for (final mode in ['mirrors', 'big5', 'fallback', 'skip', 'throttled']) {
    test('download file choices $mode', () async {
      final root = await VerifiedTempDirectory.create('legado-txt-');
      try {
        await HttpOverrides.runWithHttpOverrides(
          () => withPublicationCatalogue(
            (fixture) async {
              final app = AppServices.scoped(
                root.directory,
                AppDatabase.memory(),
              );
              try {
                await app.settings.load();
                await app.supervision.load();
                final repo = app.books;
                final token = CancellationToken();
                final source = (await repo.subscribe(
                  'https://$host/source',
                  token,
                )).parsed.sources.single;
                final entry = (await repo.sourceEntry(
                  BookKind.text,
                  source.id,
                ))!;
                expect(entry.enabled, isFalse);
                await repo.setSourcesEnabled(
                  BookKind.text,
                  {source.id},
                  true,
                  reviewed: [entry],
                );
                final book = sample(source);
                final chapters = await repo.chapters(book, token);
                expect(chapters.map((c) => c.title), ['第一章', '第二章']);
                expect(repo.canOfferDirectText(book), isTrue);
                expect(fixture.requests.map((u) => u.path), [
                  '/source',
                  '/novel/31',
                ]);
                final task = app.bookDownloads.start(
                  book,
                  chapters,
                  BookDownloadPlan(
                    1,
                    2,
                    false,
                    fullBook: true,
                    preferDirect: mode != 'skip',
                    retryCount: 0,
                  ),
                );
                await task.done;
                final paths = fixture.requests
                    .skip(3)
                    .map((u) => u.path)
                    .toList();
                if (mode == 'throttled') {
                  expect(paths, ['/missing.txt']);
                  expect(task.status, BookDownloadStatus.paused);
                  return;
                }
                expect(
                  task.status,
                  BookDownloadStatus.completed,
                  reason: task.error,
                );
                expect(
                  paths,
                  unorderedEquals([
                    if (mode != 'skip') ...[
                      '/missing.txt',
                      '/broken.txt',
                      '/valid.txt',
                    ],
                    if (mode != 'mirrors' && mode != 'big5') ...['/1', '/2'],
                  ]),
                );
                if (mode != 'skip') {
                  expect(paths.take(3), [
                    '/missing.txt',
                    '/broken.txt',
                    '/valid.txt',
                  ]);
                }
                final before = fixture.requests.length;
                for (final chapter in chapters) {
                  final read = await repo.offlineText(book, chapter, token);
                  expect(
                    read.body,
                    mode == 'mirrors' || mode == 'big5'
                        ? '文件正文${chapter.title}'
                        : '逐章正文${chapter.title}',
                  );
                }
                expect(fixture.requests, hasLength(before));
              } finally {
                await app.close();
              }
            },
            host: host,
            respond: (req) async {
              final res = req.response;
              final path = req.uri.path;
              res.headers.contentType = ContentType.html;
              if (path == '/source') {
                res.headers.contentType = ContentType.json;
                res.write(jsonEncode([record('.file@href')]));
              } else if (path == detail.path) {
                res.write(
                  '<div id="info"><h1>春秋</h1><a class="file" href="/missing.txt">一</a><a class="file" href="/broken.txt">二</a><a class="file" href="/valid.txt">三</a></div><ol><li><a href="/1">第一章</a></li><li><a href="/2">第二章</a></li></ol>',
                );
              } else if (path == '/missing.txt') {
                res.statusCode = mode == 'throttled' ? 429 : 404;
              } else if (path == '/valid.txt' && mode == 'big5') {
                res.headers.set(
                  HttpHeaders.contentTypeHeader,
                  'text/plain;charset=Big5',
                );
                res.add(big5.encode('第一章\n文件正文第一章\n第二章\n文件正文第二章'));
              } else if (path.endsWith('.txt')) {
                res.headers.contentType = ContentType.text;
                res.write(
                  path == '/valid.txt' && mode == 'mirrors'
                      ? '第一章\n文件正文第一章\n第二章\n文件正文第二章'
                      : '第一章\n损坏文件\n第三章\n内容错误',
                );
              } else {
                res.write(
                  '<article>逐章正文${path == '/1' ? '第一章' : '第二章'}</article>',
                );
              }
              await res.close();
            },
          ),
          _Local(),
        );
      } finally {
        await root.delete();
      }
    });
  }
}
