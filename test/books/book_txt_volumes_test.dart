import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:enough_convert/gbk.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/core/platform/protected_book_export.dart';
import 'package:zero_player/features/books/data/book_offline_export.dart';
import 'package:zero_player/features/books/data/book_download_coordinator.dart';
import 'package:zero_player/features/books/data/book_txt_volumes.dart';
import 'package:zero_player/features/books/data/books_repository.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_download_plan.dart';

import '../../test_support/publication_catalogue_fixture.dart';

final class _LoopbackHttp extends HttpOverrides {}

const sudu = 'www.suduguu.com';
const deqi = 'www.deqixss.com';
const name = '分卷样书';
String _title(int i) => i == 1 || i == 3 ? '题记' : '第$i章 标题$i';
String _url(String host, int start, int end) => host == sudu
    ? '/txt/?id=31&p=${start ~/ 500 + 1}'
    : '/modules/article/packdown.php?aid=31&start=$start&end=$end';
String _link(String host, int start, int end) =>
    '<a href="${_url(host, start, end)}">$name($start-$end章).txt</a>';
String _index(String host, int count) =>
    '<a href="https://mirror.example/get">下载全本</a>'
    '${[for (var first = 1; first <= count; first += 500) _link(host, first, (first + 499).clamp(1, count))].reversed.join()}';

String _content(String host, int first, int last) {
  final data = StringBuffer(
    host == sudu
        ? '《$name》\r\n作者：样本\r\n来源：速读谷\r\n网址：http://$host/31/\r\n'
        : '《$name》  作者：样本\r\n章节范围：$first-$last章\r\n来源：得奇小说网\r\n网址：https://$host/\r\n',
  );
  for (var i = first; i <= last; i++) {
    final title = _title(i);
    data.writeln(host == sudu ? '\r\n$title\r\n　　$title' : '\r\n $title \r\n');
    data.writeln('　　这是编号$i的正文。');
  }
  if (host == sudu) {
    data.writeln('\r\n更多精彩小说，请访问：速读谷 http://www.suduguu.com/');
  }
  return data.toString();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final host in [sudu, deqi]) {
    final uri = Uri.https(host, host == sudu ? '/31/' : '/books/31/');
    final book = Book('test', BookKind.text, name, '样本', uri);
    final index = bookVolumeIndex(book)!;
    List<BookTextVolume>? parse(String html) =>
        parseBookTextVolumes((Document(index, utf8.encode(html)), book, 502));

    test(
      '$host validates all volume ranges, identity and order before use',
      () {
        final valid = _index(host, 502);
        final links = parse(valid)!;
        expect(links.map((v) => v.start), [0, 500]);
        expect(links.map((v) => v.end), [500, 502]);
        for (final bad in [
          _link(host, 1, 500),
          valid + _link(host, 501, 502),
          valid.replaceFirst('501-502', '500-502'),
          valid.replaceFirst('501-502', '501-503'),
          valid.replaceFirst('501-502', '502-502'),
          valid.replaceFirst(name, '另一本书'),
          valid.replaceFirst('id=31', 'id=32'),
          valid.replaceFirst(
            _url(host, 501, 502),
            'https://mirror.example/book.txt',
          ),
          valid.replaceFirst(_url(host, 501, 502), _url(host, 1, 500)),
          valid.replaceFirst(
            _url(host, 501, 502),
            '${_url(host, 501, 502)}&p=4',
          ),
        ]) {
          expect(parse(bad), isNull, reason: bad);
        }
      },
    );

    test(
      '$host rejects broken headings, unsafe payloads and swapped volumes',
      () {
        final part = parse(_index(host, 502))!.last;
        final rows = [
          for (var i = 501; i <= 502; i++)
            BookChapter(_title(i), uri.resolve('$i.html')),
        ];
        Map<String, String>? split(String data) => splitBookTextVolume((
          Document(
            part.uri,
            utf8.encode(data),
            contentType: 'application/octet-stream; charset=utf-8',
          ),
          book,
          part,
          rows,
        ));
        final valid = _content(host, 501, 502);
        expect(split(valid)![rows.last.id], '这是编号502的正文。');
        for (final bad in [
          _content(host, 1, 2),
          valid.replaceFirst(name, '别的作品'),
          valid.replaceAll(_title(502), _title(501)),
          valid.replaceAll(_title(502), '第503章'),
          valid.replaceAll('这是编号502的正文。', ''),
          '$valid<script>',
          '$valid\x00',
          '$valid\uFFFD',
        ]) {
          expect(split(bad), isNull);
        }
      },
    );
    test(
      '$host full download merges by catalog position, including repeated titles',
      () => _download(host, 502, pause: host == sudu),
      timeout: const Timeout(Duration(minutes: 2)),
    );
  }
  test(
    'only a mismatched final volume falls back to its chapter URLs',
    () => _download(sudu, 502, damaged: true),
    timeout: const Timeout(Duration(minutes: 2)),
  );
  test(
    'switching a stalled TXT transfer retains the saved volume and fills only its tail',
    () => _download(sudu, 502, switchTail: true),
    timeout: const Timeout(Duration(minutes: 1)),
  );
  test(
    'four volumes use at most three transfers and keep catalog order',
    () => _download(deqi, 1502),
    timeout: const Timeout(Duration(minutes: 2)),
  );
  test(
    'a filtered chapter never falls back online or discards its neighbors',
    () => _download(sudu, 3, filtered: true),
  );
  test(
    'TXT rate limiting pauses the saved plan without starting chapter requests',
    () => _download(sudu, 3, throttle: true),
  );
  test(
    'turning off TXT or missing the advertised index prevents any direct requests',
    () async {
      await _download(sudu, 3, optOut: true);
      await _download(sudu, 3, advertised: false);
    },
  );
  test(
    'an attachment redirect is never followed, even on the same site',
    () => _download(sudu, 3, redirect: true),
  );
  test(
    'an HTML error with plausible headings cannot become a book',
    () => _download(sudu, 3, htmlError: true),
  );
}

Future<void> _download(
  String host,
  int count, {
  bool damaged = false,
  bool switchTail = false,
  bool filtered = false,
  bool throttle = false,
  bool pause = false,
  bool optOut = false,
  bool advertised = true,
  bool redirect = false,
  bool htmlError = false,
}) async {
  final root = await Directory.systemTemp.createTemp('book-volume-');
  final path = host == sudu ? '/31/' : '/books/31/';
  final responses = <String>[];
  final simultaneous = Completer<void>();
  final tailStarted = Completer<void>();
  final tailFallback = switchTail || damaged;
  final expectedPeak = damaged
      ? 2
      : count > 1500
      ? 3
      : 0;
  var active = 0;
  var peak = 0;
  var overlap = false;
  try {
    await HttpOverrides.runZoned(
      () => withPublicationCatalogue(
        (fixture) async {
          final app = AppServices.scoped(root, AppDatabase.memory());
          try {
            await app.settings.load();
            await app.supervision.load();
            final books = app.books;
            final entry = (await books.sources(
              BookKind.text,
            )).singleWhere((e) => e.source.endpoint.host == host && e.enabled);
            final book = Book(
              entry.source.id,
              BookKind.text,
              name,
              '样本',
              Uri.https(host, path),
            );
            expect(books.canOfferDirectText(book), isTrue);
            final catalog = await books.chapters(book, CancellationToken());
            expect(catalog, hasLength(count));
            expect(books.hasDirectText(book), advertised);
            var plan = BookDownloadPlan(
              1,
              count,
              false,
              fullBook: true,
              preferDirect: !optOut,
            );
            final manager = app.bookDownloads;
            if (pause) {
              final serial = BookDownloadCoordinator(books, maxConcurrency: 1);
              final first = serial.start(book, catalog, plan);
              first.addListener(() {
                if (first.preparation?.contains('2/2') == true) first.pause();
              });
              await first.done;
              await serial.close();
              plan = BookDownloadPlan.fromJson(
                await books.store.readBookValue(
                  book,
                  'books_download:${book.id}',
                ),
              )!;
              expect(plan.chapterIds, hasLength(count));
              expect(plan.preferDirect, isTrue);
              expect(
                first.status,
                BookDownloadStatus.paused,
                reason: first.error,
              );
              expect(first.savedChapterIds, hasLength(500));
            }
            final task = manager.start(book, catalog, plan);
            if (switchTail) {
              final ready = Completer<void>();
              task.addListener(() {
                if (!ready.isCompleted && task.savedChapterIds.length == 500) {
                  ready.complete();
                }
              });
              await Future.wait([
                tailStarted.future,
                ready.future,
              ]).timeout(const Duration(seconds: 20));
              expect(task.canSwitchToChapters, isTrue);
              task.switchToChapters();
              expect(task.canSwitchToChapters, isFalse);
            }
            await task.done.timeout(const Duration(seconds: 30));
            final online = responses.where(
              (url) => url.endsWith('.html') && !url.endsWith('/txt.html'),
            );
            if (throttle) {
              expect(task.status, BookDownloadStatus.paused);
              expect(task.error, contains('429'));
              expect(online, isEmpty);
              expect(task.savedChapterIds, isEmpty);
              expect(
                await books.store.readBookValue(
                  book,
                  'books_download:${book.id}',
                ),
                isNotNull,
              );
              return;
            }
            expect(
              task.status,
              filtered
                  ? BookDownloadStatus.partial
                  : BookDownloadStatus.completed,
              reason: task.error,
            );
            expect(task.finished, task.total);
            expect(
              task.savedChapterIds,
              hasLength(count - (pause ? 500 : 0) - (filtered ? 1 : 0)),
            );
            if (filtered) {
              expect(task.blockedChapters.keys, [catalog[1].id]);
              expect(await books.store.provenText(book, catalog[1]), isNull);
            }
            if (expectedPeak > 0) {
              expect(peak, expectedPeak);
              expect(overlap, isFalse);
            }
            if (tailFallback) {
              expect(
                online,
                unorderedEquals(['${path}501.html', '${path}502.html']),
              );
            }
            final direct = advertised && !optOut;
            final usable = direct && !redirect && !htmlError;
            expect(responses, isNot(contains('/redirected')));
            expect(
              responses.where((s) => s == _url(host, 1, count.clamp(1, 500))),
              hasLength(direct ? 1 : 0),
            );
            for (var first = 501; first <= count; first += 500) {
              final url = _url(host, first, (first + 499).clamp(1, count));
              expect(responses.where((s) => s == url), hasLength(1));
            }
            expect(
              online,
              hasLength(
                !usable
                    ? count
                    : tailFallback
                    ? 2
                    : 0,
              ),
            );
            if (!direct) expect(responses, isNot(contains('/31/txt.html')));
            if (pause) {
              final file = File('${root.path}/joined.txt');
              final exporter = BookOfflineExport(
                books,
                output: ProtectedBookExport(
                  android: false,
                  chooseLocation: (_) async => file.path,
                  temporaryDirectory: () async => root,
                ),
              );
              final exported = await exporter.save(
                book,
                catalog,
                CancellationToken(),
                visible: () => true,
              );
              expect(exported, count);
              final joined = await file.readAsString();
              expect(
                RegExp(
                  r'这是编号(\d+)的正文。',
                ).allMatches(joined).map((m) => int.parse(m[1]!)),
                List.generate(count, (i) => i + 1),
              );
              expect(joined, isNot(contains('来源：速读谷')));
            }
            for (final i in {1, 3, count}) {
              final saved = await books.store.provenText(book, catalog[i - 1]);
              final fromVolume = usable && (!tailFallback || i <= 500);
              expect(saved!.body, fromVolume ? '这是编号$i的正文。' : '逐章备用正文$i。');
              final from = (i - 1) ~/ 500 * 500 + 1;
              final target = fromVolume
                  ? _url(host, from, (from + 499).clamp(1, count))
                  : '$path$i.html';
              expect(
                saved.evidence.originChapter.uri,
                book.uri.resolve(target),
              );
            }
          } finally {
            await app.close();
          }
        },
        host: host,
        respond: (request) async {
          final uri = request.uri;
          final url = uri.toString();
          responses.add(url);
          final response = request.response;
          response.headers.contentType = ContentType.html;
          if (url == path) {
            if (advertised) {
              response.write('<a href="/31/txt.html#dir">TXT下载</a>');
            }
            response.write(
              host == sudu ? '<ul id="list">' : '<dl id="list-chapterAll">',
            );
            final tag = host == sudu ? 'li' : 'dd';
            for (var i = 1; i <= count; i++) {
              response.write(
                '<$tag><a href="$path$i.html">${_title(i)}</a></$tag>',
              );
            }
            response.write(host == sudu ? '</ul>' : '</dl>');
          } else if (url == '/31/txt.html') {
            response.write(_index(host, count));
          } else if (uri.path == '/txt/' ||
              uri.path == '/modules/article/packdown.php') {
            if (redirect) {
              response.statusCode = HttpStatus.found;
              response.headers.set('location', '/redirected');
              await response.close();
              return;
            }
            if (throttle) {
              response.statusCode = HttpStatus.tooManyRequests;
              response.headers.set('retry-after', '1');
              await response.close();
              return;
            }
            final start = host == sudu
                ? (int.parse(uri.queryParameters['p']!) - 1) * 500 + 1
                : int.parse(uri.queryParameters['start']!);
            if (switchTail && start == 501) {
              tailStarted.complete();
              // Hold the response open until the client aborts this request.
              return;
            }
            if (expectedPeak > 0) {
              active++;
              if (active > peak) peak = active;
              if (active == expectedPeak && !simultaneous.isCompleted) {
                simultaneous.complete();
              }
              await simultaneous.future.timeout(
                const Duration(seconds: 3),
                onTimeout: () {},
              );
              await Future<void>.delayed(
                Duration(milliseconds: start == 1 ? 300 : 100),
              );
              active--;
            }
            final content = _content(
              host,
              start,
              (start + 499).clamp(1, count),
            );
            final data = damaged && start > 1
                ? content.replaceAll('第502章', '第501章')
                : filtered
                ? content.replaceAll('这是编号2的正文。', '正文提到色情一词。')
                : content;
            response.headers.contentType = ContentType(
              'application',
              'octet-stream',
              charset: host == sudu ? 'utf-8' : 'gbk',
            );
            if (htmlError) response.headers.contentType = ContentType.html;
            response.headers.set(
              'content-disposition',
              'attachment; filename="volume.txt"',
            );
            response.add(host == sudu ? utf8.encode(data) : gbk.encode(data));
          } else if (uri.path.startsWith(path)) {
            if (active > 0) overlap = true;
            final chapter = uri.pathSegments.last.split('.').first;
            response.write('<div class="con">逐章备用正文$chapter。</div>');
          } else {
            response.statusCode = 404;
          }
          await response.close();
        },
      ),
      createHttpClient: _LoopbackHttp().createHttpClient,
    );
  } finally {
    await root.delete(recursive: true);
  }
}
