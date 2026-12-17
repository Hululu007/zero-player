import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/features/books/data/book_client.dart';
import 'package:zero_player/features/books/data/book_download_evidence.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/domain/book.dart';

import '../../test_support/publication_catalogue_fixture.dart';

BookSource _source([Object? rename]) => parseBookSourceRecord({
  'bookSourceName': '详情测试',
  'bookSourceUrl': 'https://catalogue.fixture.example',
  'searchUrl': '/books?q={{key}}',
  'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
  'ruleBookInfo': {'name': 'h1@text', 'author': 'b@text', 'canReName': ?rename},
  'ruleContent': {
    'content': 'p@text',
    'title': r'h1@text##(第.*章)##$1###',
    'nextContentUrl': 'a@href',
  },
});

void main() {
  test(
    'details keep search metadata unless rename is configured, missing fields are filled',
    () async {
      await withPublicationCatalogue(
        (site) async {
          final http = MediaHttpClient();
          try {
            final client = BookClient(DocumentClient(http));
            for (final flag in [null, '', false, '1', '11', true]) {
              final source = BookSource.fromJson(_source(flag).toJson());
              final url = source.endpoint.resolve('/book');
              final hit = Book(source.id, BookKind.text, '书名', '旧作者', url);
              final saved = Book.fromJson(
                (await client.details(
                  source,
                  hit,
                  CancellationToken(),
                )).toJson(),
              );
              final enabled = flag == true || flag == '1' || flag == '11';
              expect(saved.title, enabled ? '完整书名' : '书名');
              expect(saved.author, enabled ? '新作者' : '旧作者');
              expect(saved.alternateLabels, contains(enabled ? '旧作者' : '新作者'));
              expect(saved.id, hit.id);
              final blank = await client.details(
                source,
                Book(source.id, BookKind.text, '', '', url),
                CancellationToken(),
              );
              expect(blank.title, '完整书名');
              expect(blank.author, '新作者');
            }
          } finally {
            http.close();
          }
        },
        respond: (req) async {
          req.response.headers.contentType = ContentType.html;
          req.response.write('<h1>完整书名</h1><b>作 者：新作者</b>');
          await req.response.close();
        },
      );
    },
  );

  test('only the first heading is published after all pages succeed', () async {
    await withPublicationCatalogue(
      (site) async {
        final http = MediaHttpClient();
        try {
          final source = _source();
          final client = BookClient(DocumentClient(http));
          final labels = <String>[];
          Future<String> read(String url) => client.text(
            source,
            BookChapter('原名', source.endpoint.resolve(url)),
            CancellationToken(),
            onContentTitle: labels.add,
          );
          await expectLater(read('/fail'), throwsFormatException);
          expect(labels, isEmpty);
          expect(await read('/empty'), contains('无标题正文'));
          expect(labels, isEmpty);
          expect(await read('/start'), contains('第二页正文'));
          expect(labels, ['第一章']);
          expect(site.requests.where((r) => r.path == '/start'), hasLength(1));
        } finally {
          http.close();
        }
      },
      respond: (req) async {
        req.response.headers.contentType = ContentType.html;
        req.response.write(switch (req.uri.path) {
          '/start' => '<h1>第一章 春</h1><p>开篇</p><a href="/more">下一页</a>',
          '/more' => '<h1>第二章</h1><p>第二页正文</p>',
          '/empty' => '<p>无标题正文</p>',
          '/fail' => '<h1>第三章</h1><p>开篇</p><a href="/bad">下一页</a>',
          _ => '<div>无正文</div>',
        });
        await req.response.close();
      },
    );
  });

  test(
    'fallback keeps its own chapter title and cannot replace the target label',
    () {
      final source = _source();
      final target = Book(
        source.id,
        BookKind.text,
        '书名',
        '笔名',
        source.endpoint.resolve('/target'),
      );
      final origin = Book(
        'other',
        BookKind.text,
        '书名',
        '笔名',
        source.endpoint.resolve('/origin'),
      );
      final part = BookChapter(
        '目录标题',
        source.endpoint.resolve('/part'),
        volume: '卷一',
        isVip: true,
        index: 2,
        variables: const {'k': 'v'},
      );
      final fp = bookDownloadSourceFingerprint(source);
      final proof = BookDownloadEvidence(
        target: target,
        targetChapter: part,
        targetFingerprint: fp,
        targetEpoch: 1,
        origin: origin,
        originChapter: part,
        originFingerprint: fp,
        originEpoch: 1,
      );
      final restored = BookDownloadEvidence.fromJson(
        proof.withContentTitle('实际标题').toJson(),
      );
      expect(restored.targetChapter.title, part.title);
      expect(restored.originChapter.title, '实际标题');
      expect(restored.originChapter.forDownload().ruleTitle, part.title);
      expect(
        restored.originChapter.titlesAllowed((text) => text != part.title),
        isFalse,
      );
      expect(
        restored.originChapter.titlesAllowed((text) => text != '实际标题'),
        isFalse,
      );
      expect(
        restored.originChapter.withContentTitle(part.title).toJson(),
        part.toJson(),
      );
    },
  );
}
