import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_client.dart';
import 'package:zero_player/features/books/domain/book.dart';

import '../../test_support/publication_catalogue_fixture.dart';

const _keys = ['alpha', 'gamma', 'beta', 'wind', 'fire', 'rain', 'end'];

BookSource _source({
  bool reverse = false,
  String next = 'option@value||text.下一页@href',
}) => parseBookSourceRecord({
  'bookSourceName': '目录翻页',
  'bookSourceUrl': 'https://catalogue.fixture.example',
  'searchUrl': '/find?q={{key}}',
  'ruleBookInfo': {'tocUrl': '#toc@href'},
  'ruleToc': {
    'chapterList': '${reverse ? '-' : ''}#rows@children',
    'chapterName': 'text',
    'chapterUrl': 'href',
    'isVolume': 'h2@text',
    'nextTocUrl': next,
  },
  'ruleContent': {'content': 'article@text', 'nextContentUrl': 'a.next@href'},
});

String _path(int i) => '/toc/${_keys[i]}';
String _view(int i, Iterable<int> menu) => [
  '<div id="rows">',
  if (i == 0) '<h2>山</h2>',
  if (i == 3) '<h2>水</h2>',
  '<a href="/read/$i">章节$i</a></div>',
  '<select>',
  for (final n in menu) '<option value="${_path(n)}">$n</option>',
  '</select>',
].join();

Future<List<BookChapter>> _catalog(BookSource s, int concurrency) async {
  final book = Book(s.id, s.kind, '山川', '南方', s.endpoint.resolve('/book'));
  final http = MediaHttpClient();
  try {
    return await LegadoBookClient(
      DocumentClient(http),
    ).chapters(s, book, CancellationToken(), pageConcurrency: concurrency);
  } finally {
    http.close();
  }
}

void main() {
  for (final width in [1, 4]) {
    for (final reverse in [false, true]) {
      test(
        'sliding directory keeps logical order across $width fetches, reverse=$reverse',
        () async {
          final tail = Completer<void>();
          var overlap = false;
          await withPublicationCatalogue(
            (site) async {
              final chapters = await _catalog(_source(reverse: reverse), width);
              final pages = List<int>.generate(_keys.length, (i) => i);
              final expected = reverse ? pages.reversed : pages;
              expect(chapters.map((c) => c.title), expected.map((i) => '章节$i'));
              expect(
                chapters.map((c) => c.volume),
                expected.map((i) => i < 3 ? '山' : '水'),
              );
              expect(
                chapters.map((c) => c.index),
                expected.map((i) {
                  final index = i + (i < 3 ? 1 : 2);
                  return reverse ? 8 - index : index;
                }),
              );
              for (final (i, c) in chapters.indexed) {
                expect(c.nextChapterId, chapters[(i + 1) % chapters.length].id);
              }
              expect(
                site.requests.map((u) => u.path),
                unorderedEquals(['/book', ...pages.map(_path)]),
              );
              expect(overlap, width > 1);
            },
            respond: (req) async {
              req.response.headers.contentType = ContentType.html;
              if (req.uri.path == '/book') {
                req.response.write('<a id="toc" href="${_path(0)}">目录</a>');
              } else {
                final i = _keys.indexOf(req.uri.pathSegments.last);
                if (i == 1 && width > 1) {
                  await tail.future.timeout(
                    const Duration(seconds: 2),
                    onTimeout: () {},
                  );
                  overlap = tail.isCompleted;
                }
                if (i == 6 && !tail.isCompleted) tail.complete();
                req.response.write(
                  _view(i, {0, if (i > 0) i - 1, i, if (i < 6) i + 1, 6}),
                );
              }
              await req.response.close();
            },
          );
        },
      );
    }
  }

  for (final conflict in [false, true]) {
    test('merging multiple new page ranges, conflict=$conflict', () async {
      await withPublicationCatalogue(
        (site) async {
          final reading = _catalog(_source(), 4);
          if (conflict) {
            await expectLater(
              reading,
              throwsA(
                isA<FormatException>().having(
                  (e) => e.message,
                  'message',
                  contains('目录分页顺序冲突'),
                ),
              ),
            );
            expect(site.requests.map((u) => u.path), isNot(contains(_path(2))));
          } else {
            final chapters = await reading;
            expect(chapters.map((e) => e.uri.path), [
              for (var i = 0; i < 7; i++) '/read/$i',
            ]);
            expect(site.requests, hasLength(8));
          }
        },
        respond: (req) async {
          req.response.headers.contentType = ContentType.html;
          if (req.uri.path == '/book') {
            req.response.write('<a id="toc" href="${_path(0)}">目录</a>');
          } else {
            final i = _keys.indexOf(req.uri.pathSegments.last);
            final menu = switch (i) {
              0 => [0, 1, 3, 6],
              1 when conflict => [1, 6, 2, 3],
              1 => [0, 1, 2, 3, 4, 5, 6, 6],
              _ => [0, i, 6],
            };
            req.response.write(_view(i, menu));
          }
          await req.response.close();
        },
      );
    });
  }
}
