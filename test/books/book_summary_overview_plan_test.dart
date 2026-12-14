import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/features/books/application/book_summary_overview_plan.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_client.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_text_version.dart';

import '../../test_support/publication_catalogue_fixture.dart';

void main() {
  _catalogVolumeCases();
  _summaryScopeCases();
}

void _catalogVolumeCases() {
  for (final reverse in [false, true]) {
    test(
      'volume survives paginated catalog round-trip (reverse=$reverse)',
      () async {
        await withPublicationCatalogue((fixture) async {
          final source = parseBookSourceRecord({
            'bookSourceName': '分卷夹具',
            'bookSourceUrl': 'https://catalogue.fixture.example',
            'searchUrl': '/search?key={{key}}',
            'ruleSearch': {
              'bookList': '.book',
              'name': 'a@text',
              'bookUrl': 'a@href',
            },
            'ruleToc': {
              'chapterList': '${reverse ? '-' : ''}.catalog@a',
              'chapterName': '@text',
              'chapterUrl': '@href',
              'isVolume': '@data-volume',
              'nextTocUrl': '.next@href',
            },
            'ruleContent': {'content': '.content'},
          });
          final book = Book(
            source.id,
            BookKind.text,
            '分卷样书',
            '',
            source.endpoint.resolve('/book'),
          );
          final network = MediaHttpClient();
          try {
            final chapters = await LegadoBookClient(
              DocumentClient(network),
            ).chapters(source, book, CancellationToken());
            expect(fixture.requests.map((uri) => uri.path), [
              '/book',
              '/toc/2',
            ]);
            expect(
              chapters.map((item) => item.title),
              reverse
                  ? ['第一章', '序章', '第三章', '第二章']
                  : ['序章', '第一章', '第二章', '第三章'],
            );
            expect(
              chapters.map((item) => item.volume),
              reverse ? ['上卷', '', '下卷', '上卷'] : ['', '上卷', '上卷', '下卷'],
            );
            final second = chapters.singleWhere((item) => item.title == '第二章');
            expect(BookChapter.fromJson(second.toJson()).volume, '上卷');
            final previous = second.toJson()..remove('volume');
            expect(BookChapter.fromJson(previous).volume, isEmpty);
            expect(BookChapter.fromJson(previous).id, second.id);
          } finally {
            network.close();
          }
        }, respond: _volumePage);
      },
    );
  }
}

void _summaryScopeCases() {
  test(
    'summary scopes keep exact ten-thousand-chapter and missing boundaries',
    () {
      final catalog = List.generate(10000, (index) {
        final volume = switch (index) {
          < 9720 => '',
          < 9800 => '后卷一',
          _ => '后卷二',
        };
        return _chapter(index + 1, volume: volume);
      });
      final plan = BookSummaryOverviewPlan(
        catalog: catalog,
        current: 0,
        chapters: [
          for (final (index, chapter) in catalog.indexed)
            if (index != 9988)
              (chapter: chapter, index: index, fingerprint: 'record'),
        ],
        canDisplayVolume: (volume) => volume != '后卷二',
      );
      final read = plan.scope(9989);
      expect(read.chapters.last.index + 1, 9988);
      expect(read.sections.first.range, '第 1–12 章');
      expect(read.sections[read.sections.length - 2].volume, '后卷一');
      expect(read.sections.last.first, 9801);
      expect(read.sections.last.last, 9989);
      expect(read.sections.last.volume, isEmpty);
      expect(read.gaps({9988}), [(first: 9988, last: 9989)]);
      expect(plan.scope(10000).chapters.last.index + 1, 10000);
    },
  );

  test(
    'a section merges distinct points and resolves their exact UTF-16 anchors',
    () {
      final first = _chapter(1);
      final third = _chapter(3);
      const repeated = '星灯🙂';
      const paragraph = '首次 $repeated 再次 $repeated';
      final firstVersion = _version(first, paragraph);
      final thirdVersion = _version(third, paragraph);
      final index = paragraph.lastIndexOf(repeated);
      final source = BookSummaryCitation(
        thirdVersion.anchor('body', index, index + repeated.length),
        proofFingerprint: 'fixture-three',
      );
      const section = BookSummarySection(1, 3, '航线');
      final points = section.summarize({
        1: (
          chapter: first,
          number: 1,
          blocks: 1,
          points: [
            (
              block: 0,
              text: '相同提示',
              citation: BookSummaryCitation(
                firstVersion.anchor('body', 0, 2),
                proofFingerprint: 'fixture-one',
              ),
            ),
          ],
        ),
        3: (
          chapter: third,
          number: 3,
          blocks: 2,
          points: [
            (block: 0, text: '相同提示', citation: source),
            (block: 1, text: '末章的星灯', citation: source),
          ],
        ),
      });
      expect(points.map((item) => (item.chapter.number, item.point.text)), [
        (1, '相同提示'),
        (3, '末章的星灯'),
      ]);
      final resolved = points.last.point.citation.resolve(thirdVersion);
      expect(
        (resolved.start, resolved.end, resolved.quote),
        (index, index + repeated.length, repeated),
      );
      expect(
        () => source.resolve(_version(third, '$paragraph。')),
        throwsFormatException,
      );
    },
  );
}

Future<void> _volumePage(HttpRequest request) async {
  final page = switch (request.uri.path) {
    '/book' =>
      '<div class="catalog">'
          '<a href="/one">序章</a><a data-volume="true">上卷</a>'
          '<a href="/two">第一章</a></div><a class="next" href="/toc/2">继续</a>',
    '/toc/2' =>
      '<div class="catalog">'
          '<a href="/three">第二章</a><a data-volume="true">下卷</a>'
          '<a href="/four">第三章</a></div>',
    _ => throw StateError('Unexpected fixture request'),
  };
  request.response
    ..headers.contentType = ContentType('text', 'html', charset: 'utf-8')
    ..write(page);
  await request.response.close();
}

BookChapter _chapter(int number, {String volume = ''}) => BookChapter(
  '第 $number 章',
  Uri.https('summary.fixture.example', '/chapter/$number'),
  volume: volume,
);

VersionChapter _version(BookChapter chapter, String body) => VersionChapter(
  baseId: 'summary-book',
  chapterId: chapter.id,
  revision: 'source',
  displayPolicyVersion: 'v1',
  paragraphs: [VersionParagraph('body', body)],
);
