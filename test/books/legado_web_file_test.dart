import 'dart:convert';
import 'dart:io';

import 'package:enough_convert/big5.dart';
import 'package:enough_convert/gbk.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/data/book_download_coordinator.dart';
import '../../test_support/local_book_fixtures.dart';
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

Map<String, Object> fileSource() => record('a@href')
  ..['bookSourceType'] = 3
  ..remove('ruleContent')
  ..remove('ruleToc');

Map<String, Object> indexedSource() => record('a@href')
  ..remove('ruleContent')
  ..['ruleBookInfo'] = {'tocUrl': 'id.download@a@href'}
  ..['ruleToc'] = {
    'chapterList': 'class.downfile@a',
    'chapterName': 'text',
    'chapterUrl': 'href',
    'isVip': 'data-vip',
    'isPay': 'data-paid',
    'isVolume': 'data-volume',
  };

void main() {
  test(
    'download indexes require evidence, consent and a separate identity from text variants',
    () {
      final row = indexedSource();
      final source = BookSource.fromJson(parseBookSourceRecord(row).toJson());
      expect(source.legado!.fileIndex, isTrue);
      expect(source.needsScriptReview, isTrue);
      expect(source.legado!.cautions.join(), contains('下载列表'));
      expect(
        () => parseBookSourceRecord(record('')..remove('ruleContent')),
        throwsFormatException,
      );
      for (final list in [
        [row, record('')],
        [record(''), row],
      ]) {
        expect(
          parseBookSourceRecords(list).sources.single.legado!.webFile,
          isFalse,
        );
      }
    },
  );
  for (final path in [
    'https://other.example/index',
    '/logout',
    '/index?token=none',
    '/index,{"method":"POST"}',
  ]) {
    test(
      'file indexes reject unsafe landing pages before fetching $path',
      () async {
        final source = parseBookSourceRecord(indexedSource());
        await HttpOverrides.runWithHttpOverrides(
          () => withPublicationCatalogue(
            (site) async {
              final client = MediaHttpClient();
              addTearDown(client.close);
              final reader = LegadoBookClient(
                DocumentClient(client),
                allowPage: (s, u) => true,
              );
              await expectLater(
                reader.chapters(source, sample(source), CancellationToken()),
                throwsFormatException,
              );
              expect(site.requests.map((u) => u.path), [detail.path]);
            },
            host: host,
            respond: (req) async {
              req.response.headers.contentType = ContentType.html;
              req.response.write(
                "<div id='download'><a href='$path'>下载</a></div>",
              );
              await req.response.close();
            },
          ),
          _Local(),
        );
      },
    );
  }

  TestWidgetsFlutterBinding.ensureInitialized();
  test('file-only rules round trip and do not replace a chapter source', () {
    final original = fileSource();
    final source = BookSource.fromJson(
      parseBookSourceRecord(original).toJson(),
    );
    expect(source.legado!.webFile, isTrue);
    expect(source.needsScriptReview, isTrue);
    expect(source.legado!.cautions.join(), contains('EPUB'));
    expect(
      () => parseBookSourceRecord({...original, 'ruleBookInfo': {}}),
      throwsFormatException,
    );
    for (final list in [
      [original, record('a@href')],
      [record('a@href'), original],
    ]) {
      expect(
        parseBookSourceRecords(list).sources.single.legado!.webFile,
        isFalse,
      );
    }
  });
  for (final mode in ['txt', 'epub', 'Big5', 'index-txt', 'index-epub']) {
    test(
      'approved $mode file resolves chapters, saves and reads back without more network access',
      () => _roundTrip(mode),
    );
  }
  test(
    'only the current approved rule can restore a chapter from a saved catalogue',
    () async {
      var changed = false;
      var allowed = false;
      await HttpOverrides.runWithHttpOverrides(
        () => withPublicationCatalogue(
          (site) async {
            final http = MediaHttpClient();
            addTearDown(http.close);
            final source = parseBookSourceRecord(fileSource());
            final book = sample(source);
            final token = CancellationToken();
            final client = LegadoBookClient(
              DocumentClient(http),
              allowPage: (s, u) => allowed,
            );

            await expectLater(
              client.chapters(source, book, token),
              throwsFormatException,
            );
            expect(site.requests, isEmpty);
            allowed = true;
            final chapters = await client.chapters(source, book, token);
            final saved = BookChapter.fromJson(chapters.last.toJson());
            expect(
              await client.text(source, saved, token, book: book),
              contains('原始内容'),
            );
            await expectLater(
              client.text(
                source,
                BookChapter('篡改标题', saved.uri),
                token,
                book: book,
              ),
              throwsFormatException,
            );
            final count = site.requests.length;
            allowed = false;
            await expectLater(
              client.text(source, saved, token, book: book),
              throwsFormatException,
            );
            expect(site.requests, hasLength(count));
            allowed = true;
            changed = true;
            final restored = Book.fromJson(book.toJson());
            await expectLater(
              client.text(source, saved, token, book: restored),
              throwsFormatException,
            );
            final fake = BookChapter(
              saved.title,
              saved.uri.replace(path: '/evil.txt'),
              body: '不应读取',
            );
            await expectLater(
              client.text(source, fake, token, book: restored),
              throwsFormatException,
            );
            expect(site.requests.map((u) => u.path), [
              detail.path,
              '/book.txt',
              detail.path,
              '/book.txt',
            ]);
          },
          host: host,
          respond: (req) async {
            final res = req.response;
            final html = req.uri.path == detail.path;
            res.headers.contentType = html
                ? ContentType.html
                : ContentType.text;
            res.write(
              html
                  ? '<div id="info"><a href="/book.txt">下载</a></div>'
                  : '第一章\n内容\n第二章\n${changed ? '已更换内容' : '原始内容'}',
            );
            await res.close();
          },
        ),
        _Local(),
      );
    },
  );
}

Future<void> _roundTrip(String mode) async {
  final temp = await VerifiedTempDirectory.create('legado-file-');
  final indexed = mode.startsWith('index-');
  final epub = mode.endsWith('epub');
  final ext = epub ? 'epub' : 'txt';
  // Keep identical archive bytes across the whole-book directory refresh.
  final bytes = epub ? sampleEpub(image: 'https://other.example/image') : null;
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
            final source = (await repo.subscribe(
              'https://$host/source',
              token,
            )).parsed.sources.single;
            final entry = (await repo.sourceEntry(BookKind.text, source.id))!;
            expect(entry.enabled, isFalse);
            expect(entry.rulesReviewed, isFalse);
            await repo.setSourcesEnabled(
              BookKind.text,
              {source.id},
              true,
              reviewed: [entry],
            );
            final book = (await repo.find(
              BookKind.text,
              '春秋',
              token,
              sourceId: source.id,
            )).books.single;
            expect(book.uri, detail);
            final chapters = await repo.chapters(book, token);
            expect(repo.canOfferDirectText(book), isFalse);
            expect(chapters, hasLength(epub ? 1 : 2));
            if (!epub) expect(chapters.map((c) => c.title), ['第一章', '第二章']);
            expect(
              chapters.map((c) => c.id).toSet(),
              hasLength(chapters.length),
            );
            expect(jsonEncode(chapters), isNot(contains('正文')));
            final task = services.bookDownloads.start(
              book,
              chapters,
              BookDownloadPlan(
                1,
                chapters.length,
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
              unorderedEquals(chapters.map((c) => c.id)),
            );
            final before = site.requests.length;
            for (final part in chapters) {
              final saved = await repo.offlineText(
                Book.fromJson(book.toJson()),
                BookChapter.fromJson(part.toJson()),
                token,
              );
              expect(saved.body, contains(epub ? '中文正文' : '正文${part.title}'));
              expect(saved.body, isNot(contains('alert(')));
            }
            expect(site.requests, hasLength(before));
            expect(site.requests.map((u) => u.path), [
              '/source',
              '/search',
              detail.path,
              if (indexed) '/files/list',
              '/bad.txt',
              indexed ? '/files/main.$ext' : '/novel/main.$ext',
              detail.path,
              if (indexed) '/files/list',
              '/bad.txt',
              indexed ? '/files/main.$ext' : '/novel/main.$ext',
            ]);
          } finally {
            await services.close();
          }
        },
        host: host,
        respond: (req) async {
          final res = req.response;
          res.headers.contentType = ContentType.html;
          switch (req.uri.path) {
            case '/source':
              res.headers.contentType = ContentType.json;
              res.write(jsonEncode([indexed ? indexedSource() : fileSource()]));
            case '/search':
              res.write('<li><a href="${detail.path}">春秋</a></li>');
            case '/files/list':
              res.write(
                '<div class="downfile"><a href="/private" data-vip="true">VIP</a>'
                '<a href="/member.txt" data-vip="会员">限会员</a>'
                '<a href="/paid.txt" data-paid="已购">已购</a>'
                '<a href="/part.txt" data-volume="上卷">上卷</a>'
                '<a href="/bad.txt">错误文件</a>'
                '<a href="main.$ext" data-vip="0.0" data-paid="NO">下载</a></div>',
              );
            case '/novel/31':
              if (indexed) {
                res.write(
                  '<div id="download"><a href="/files/list">下载小说</a></div>',
                );
                break;
              }
              res.write(
                '<div id="info"><h1>春秋</h1><a href="https://other.example/book.txt">外链</a><a href="/bad.txt">不可用</a><a href="main.$ext">下载</a></div>',
              );
            case '/bad.txt':
              res.headers.contentType = ContentType.text;
              res.write('<html><body>访问失败</body></html>');
            case '/files/main.epub':
            case '/novel/main.epub':
              res.headers.contentType = ContentType('application', 'epub+zip');
              res.add(bytes!);
            case '/files/main.txt':
            case '/novel/main.txt':
              const text = '第一章\r\n正文第一章\r\n第二章\r\n正文第二章';
              if (mode == 'Big5') {
                res.headers.set(
                  HttpHeaders.contentTypeHeader,
                  'text/plain;charset=Big5',
                );
                res.add(big5.encode(text));
              } else {
                res.headers.contentType = ContentType.binary;
                res.add(gbk.encode(text));
              }
            default:
              res.statusCode = 404;
          }
          await res.close();
        },
      ),
      _Local(),
    );
  } finally {
    await temp.delete();
  }
}
