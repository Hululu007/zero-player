import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_client.dart';
import 'package:zero_player/features/books/data/legado/legado_worker.dart';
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

  test('only inert options allow the declared next-page alternative', () async {
    await withPublicationCatalogue(
      (site) async {
        final chapters = await _catalog(_source(), 4);
        expect(chapters.map((e) => e.title), ['章节0', '章节1', '章节2']);
        expect(site.requests.map((u) => u.path), [
          '/book',
          _path(0),
          _path(1),
          _path(2),
        ]);
      },
      respond: (req) async {
        req.response.headers.contentType = ContentType.html;
        if (req.uri.path == '/book') {
          req.response.write('<a id="toc" href="${_path(0)}">目录</a>');
        } else {
          final i = _keys.indexOf(req.uri.pathSegments.last);
          req.response.write(_view(i, i == 1 ? [1, 2] : [i]));
          req.response.write(
            '<select><option value="#">跳转</option></select>'
            '<a href="${i == 0
                ? _path(1)
                : i == 1
                ? '/wrong'
                : 'javascript:void(0);'}">下一页</a>',
          );
        }
        await req.response.close();
      },
    );
  });

  test('inactive chapter controls leave indexes and real links intact', () async {
    Future<List<String>> links(String next, String input) async {
      final source = parseBookSourceRecord({
        'bookSourceName': '章节分页',
        'bookSourceUrl': 'https://catalogue.fixture.example',
        'ruleContent': {'content': 'article@text', 'nextContentUrl': next},
      });
      final uri = source.endpoint.resolve('/read/1');
      return (await runLegadoJob(
        LegadoJob(
          source,
          uri,
          LegadoOperation.content,
          input: '<article>正文</article>$input',
        ),
        CancellationToken(),
      )).links;
    }

    const wrapped =
        '<a href="/read/2"><span>下一</span><em>页</em> »</a>'
        '<a href="/read/2"><b>下一页</b></a>'
        '<a href="/wrong"><span>下一页</span>广告</a>'
        '<a href="/next"><span>下一章</span></a>';
    expect(await links('text.下一页@href', wrapped), ['/read/2']);
    expect(await links('text.下一@href', wrapped), ['/read/2']);
    expect(await links('text.下一页.0@href', wrapped), isEmpty);
    expect(await links('text.下一页@href', '$wrapped<a href="/direct">下一页</a>'), [
      '/direct',
    ]);
    expect(await links('text.NEXT PAGE@href', '<a href="/en">Next Page</a>'), [
      '/en',
    ]);
    expect(
      await links(
        'text.下一页@href',
        '<a href="//other.invalid/x"><b>下一页</b></a>'
            '<a href="javascript:load()"><b>下一页</b></a>'
            '<a href="#" onclick="load()"><b>下一页</b></a>'
            '<a aria-disabled="true" href="/disabled"><b>下一页</b></a>'
            '<a href="/page,{&quot;method&quot;:&quot;POST&quot;}"><b>下一页</b></a>'
            '<a href="/ad"><b>打开下一页</b></a>',
      ),
      isEmpty,
    );
    await expectLater(
      links('text.下一页@href', '$wrapped<a href="/conflict"><b>下一页</b></a>'),
      throwsFormatException,
    );
    const page =
        '<a class="end" href="#">下一页</a><a class="other" href="/more">下页</a>';
    expect(await links('a.0@href', page), isEmpty);
    expect(await links('a.1@href', page), ['/more']);
    expect(await links('.end@href||.other@href', page), ['/more']);
    expect(await links('a@href', page), ['/more']);
    for (final address in ['#', 'javascript:;', 'JavaScript: void( 0 );']) {
      expect(
        await links('text.下一页@href', '<a href="$address">下一页</a>'),
        isEmpty,
      );
    }
    // An actual loop, dynamic control or unsafe address is still subject
    // to the ordinary request and pagination guards.
    for (final address in [
      '/read/1',
      'javascript:load(2)',
      'https://other.invalid/read',
    ]) {
      expect(await links('a@href', '<a href="$address">下一页</a>'), [address]);
    }
    expect(await links('a@href', '<a href="#" onclick="load(2)">下一页</a>'), [
      '#',
    ]);
    expect(
      await links(r'a@href##^#$##/replacement', page.split('</a>').first),
      ['/replacement'],
    );
  });
}
