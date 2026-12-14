import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/application/book_question_search.dart';
import 'package:zero_player/features/books/domain/book_question_answer.dart';
import 'package:zero_player/features/books/domain/book_text_version.dart';

void main() {
  test(
    'local retrieval ranks late display passages and retains UTF-16 anchors',
    () async {
      const hidden = '独有词只存在于标题';
      final start = '$hidden\r\n\r\n'.length;
      final body = '$hidden\r\n\r\n${'😊' * 1751} 铜铃🙂 铜铃🙂在北门出现。';
      final checked = <(int, int)>[];
      final result = await BookQuestionSearch('铜铃，北门 独有词').scan(
        [1, 2, 3, 4],
        (number) async => switch (number) {
          1 => _document(number, '铜铃🙂'),
          2 => _document(number, body, start: start),
          3 => _document(number, '$hidden\n其他文字', start: hidden.length + 1),
          _ => null,
        },
        CancellationToken(),
        (count, total) => checked.add((count, total)),
      );
      expect(result.eligible, 4);
      expect(result.readable, 3);
      expect(result.matched, 2);
      expect(checked, [(0, 4), (4, 4)]);
      expect(result.hits.map((item) => item.source.number), [2, 1]);
      final hit = result.hits.first;
      final anchor = hit.source.anchor;
      expect(anchor.start, greaterThan(start + 2800));
      expect(versionTextBoundary(body, anchor.start), isTrue);
      expect(versionTextBoundary(body, anchor.end), isTrue);
      expect(hit.source.excerpt, isTrue);
      expect(hit.preview, contains('铜铃🙂 铜铃🙂在北门'));
      expect(anchor.quote, body.substring(anchor.start, anchor.end));
      final scope = BookQuestionScope.retrieved(
        [hit.source],
        through: 2,
        entireBook: false,
      );
      expect(scope.retrievalLabel, '已读范围 · 截至第 2 章');
      expect(
        () => BookQuestionScope.retrieved(
          [hit.source],
          through: 1,
          entireBook: false,
        ),
        throwsFormatException,
      );
    },
  );

  test(
    'local retrieval retains bounded matches while checking the whole scope',
    () async {
      final read = <int>[];
      final result = await BookQuestionSearch('tower [map]').scan(
        List.generate(100, (index) => index + 1),
        (number) async {
          read.add(number);
          return _document(
            number,
            'The TOWER ${number == 100 ? '[map]' : 'stood west'}.',
          );
        },
        CancellationToken(),
        (_, _) {},
      );
      expect(read, List.generate(100, (index) => index + 1));
      expect(result.matched, 100);
      expect(result.hits, hasLength(BookQuestionSearch.maxResults));
      expect(result.hits.first.source.number, 100);
      expect(result.hits.first.score, 2);
      expect(result.hits.last.source.number, 11);
    },
  );

  test('cancelling a scan discards retained results', () async {
    final token = CancellationToken();
    final read = <int>[];
    await expectLater(
      BookQuestionSearch('铜铃').scan(
        [1, 2, 3],
        (number) async {
          read.add(number);
          if (number == 2) token.cancel();
          return _document(number, '铜铃🙂');
        },
        token,
        (_, _) {},
      ),
      throwsA(isA<RequestCancelled>()),
    );
    expect(read, [1, 2]);
  });
}

BookQuestionSearchDocument _document(int number, String body, {int start = 0}) {
  final id = 'chapter-$number';
  final version = VersionChapter(
    baseId: 'book',
    chapterId: id,
    revision: 'edition',
    displayPolicyVersion: 'policy',
    paragraphs: [VersionParagraph(id, body)],
  );
  return (
    title: '第 $number 章',
    body: body,
    visibleFrom: start,
    anchor: (start, end) => version.anchor(id, start, end),
  );
}
