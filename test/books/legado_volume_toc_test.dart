import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/features/books/data/book_client.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_worker.dart';
import 'package:zero_player/features/books/domain/book.dart';

import '../../test_support/publication_catalogue_fixture.dart';

BookSource _source(Map<String, String> toc) => parseBookSourceRecord({
  'bookSourceName': '分卷目录',
  'bookSourceUrl': 'https://catalogue.fixture.example',
  'searchUrl': '/search?q={{key}}',
  'ruleToc': toc,
  'ruleContent': {'content': 'article@text##编号##{{chapter.index}}'},
});

Future<LegadoPage> _parse(Map<String, String> toc, String body) {
  final s = _source(toc);
  return runLegadoJob(
    LegadoJob(s, s.endpoint.resolve('/toc'), LegadoOperation.toc, input: body),
    CancellationToken(),
  );
}

void main() {
  test(
    'text headings selected by the bundled fallback rule are never chapters',
    () async {
      final page = await _parse(
        {
          'chapterList': '#chapterList@a[data-title], p.non, summary',
          'chapterName': 'a[data-title], p.non, summary@text',
          'chapterUrl': 'href',
          'isVolume': 'p.non@text||summary@text',
          'isVip': 'i@text',
          'isPay': 'img@src',
        },
        '''<div id="chapterList">
      <p class="non">上卷</p>
      <a data-title href="1">雨</a>
      <a data-title href="2">雪<i>VIP</i><img src="/paid.png"></a>
      <details><summary>下卷</summary><a data-title href="3">风</a></details>
      </div>''',
      );
      expect(page.chapters.map((c) => c.uri.path), ['/1', '/2', '/3']);
      expect(page.chapters.map((c) => c.volume), ['上卷', '上卷', '下卷']);
      expect(page.chapters.map((c) => c.isVip), [false, true, false]);
      expect(page.chapters.map((c) => c.isPaid), [false, true, false]);
      expect(page.lastVolume, '下卷');
    },
  );
  test(
    'web chapter links keep request options without turning a heading into a request',
    () async {
      final page = await _parse(
        {
          'chapterList': '@css:#mulun>.juan,#mulun table tbody tr td',
          'chapterName': 'a@text||.juan@text',
          'chapterUrl': r"a@href##$##,{'webView': true}",
          'isVip': 'span@tag.i@class',
          'isVolume': '.juan@text',
        },
        '''<div id="mulun"><div class="juan">春</div>
     <table><tr><td><a href="/a">一</a><span><i class="icon-vip"></i></span></td></tr></table>
     <div class="juan">夏</div></div>''',
      );
      expect(page.chapters.single.uri.path, '/a');
      expect(page.chapters.single.request, contains('webView'));
      expect(page.chapters.single.volume, '春');
      expect(page.chapters.single.isVip, isTrue);
      expect(page.lastVolume, '夏');
    },
  );
  test(
    'JSON flags use the same false strings as Legado while prices and labels are true',
    () async {
      const negative = [
        null,
        '',
        '   ',
        'null',
        ' FaLse ',
        'NO',
        'not',
        false,
        0,
        '0.0',
      ];
      const positive = [true, 1, 2, 0.5, '0.00', 'yes', '会员', '🔒', '已支付'];
      final values = [...negative, ...positive];
      final page = await _parse(
        {
          'chapterList': r'$.rows',
          'chapterName': r'$.title',
          'chapterUrl': r'$.url',
          'isVolume': r'$.volume',
          'isVip': r'$.price',
          'isPay': r'$.state',
        },
        jsonEncode({
          'rows': [
            {'title': '序', 'volume': '卷名'},
            for (final (i, v) in values.indexed)
              {
                'title': '第$i章',
                'url': '/$i',
                'volume': negative[i % negative.length],
                'price': v,
                'state': v,
              },
          ],
        }),
      );
      expect(page.chapters, hasLength(values.length));
      for (final (i, c) in page.chapters.indexed) {
        expect(c.volume, '序');
        expect(c.isVip, i >= negative.length, reason: 'VIP value ${values[i]}');
        expect(
          c.isPaid,
          i >= negative.length,
          reason: 'Paid value ${values[i]}',
        );
      }
    },
  );
  for (final reverse in [false, true]) {
    test(
      'source indexes include headings after page merge and duplicate removal (reverse=$reverse)',
      () async {
        final s = _source({
          'chapterList': '${reverse ? '-' : ''}.dir@children',
          'chapterName': 'text',
          'chapterUrl': 'href',
          'isVolume': 'h2@text',
          'nextTocUrl': 'a.next@href',
        });
        final book = Book(s.id, s.kind, '风', '作家', s.endpoint.resolve('/toc'));
        await withPublicationCatalogue(
          (site) async {
            final http = MediaHttpClient();
            try {
              final client = BookClient(DocumentClient(http));
              final token = CancellationToken();
              final list = await client.chapters(s, book, token);
              expect(
                list.map((c) => c.title),
                reverse ? ['三', '二', '一'] : ['一', '二新', '三'],
              );
              expect(
                list.map((c) => c.volume),
                reverse ? ['乙', '甲', '甲'] : ['甲', '甲', '乙'],
              );
              expect(list.map((c) => c.index), reverse ? [0, 2, 3] : [1, 2, 4]);
              final restored = BookChapter.fromJson(
                list.last.toJson(),
              ).forDownload();
              expect(
                await client.text(s, restored, token, book: book),
                reverse ? '正文3' : '正文4',
              );
              expect(site.requests.map((r) => r.path), [
                '/toc',
                '/more',
                reverse ? '/1' : '/3',
              ]);
            } finally {
              http.close();
            }
          },
          respond: (req) async {
            req.response.headers.contentType = ContentType.html;
            req.response.write(switch (req.uri.path) {
              '/toc' =>
                '<div class="dir"><h2>甲</h2><a href="/1">一</a><a href="/2">二</a></div><a class="next" href="/more">后页</a>',
              '/more' =>
                '<div class="dir"><a href="/2">二新</a><h2>乙</h2><a href="/3">三</a></div>',
              _ => '<article>正文编号</article>',
            });
            await req.response.close();
          },
        );
      },
    );
  }
}
