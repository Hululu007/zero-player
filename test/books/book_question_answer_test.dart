import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/domain/book_question_answer.dart';
import 'package:zero_player/features/books/domain/book_text_version.dart';

import '../../test_support/book_assistant_fixture.dart';

const _quote = '铜铃🙂';
const _passage = '前缀：第一次$_quote 在桥头，第二次$_quote 在小门。';

void main() {
  test(
    'independent conclusions anchor the exact repeated UTF-16 occurrence',
    () {
      final selection = _selection('branch-a');
      final answer = BookQuestionAnswer.decode(
        citedQuestionFixture(
          [
            _claim('在桥头听见一次。', 1),
            _claim('在小门听见一次。', 2),
            {'kind': 'inference', 'text': '钟声可能提示守门人行动。'},
            {'kind': 'insufficient', 'text': '原文未交代是谁碰了铃。'},
          ],
          followUps: ['下一段发生了什么？'],
        ),
        selection,
      );
      expect(
        answer.claims.map((row) => row.kind),
        BookQuestionClaimKind.values.expand(
          (kind) =>
              kind == BookQuestionClaimKind.source ? [kind, kind] : [kind],
        ),
      );
      final offset = _passage.lastIndexOf(_quote);
      final nested = answer.claims[1].citation!;
      expect(nested.start, offset);
      expect(nested.end, offset + _quote.length);
      expect(selection.rangeOf(nested).start, offset - selection.start);
      expect(
        () => _selection('branch-b').rangeOf(nested),
        throwsFormatException,
      );
      expect(answer.claims.skip(2).map((row) => row.citation), [null, null]);
      expect(answer.followUps, ['下一段发生了什么？']);
      expect(
        () => answer.check(_selection('branch-b'), (_) {}),
        throwsFormatException,
      );
    },
  );

  test(
    'forged evidence, invalid boundaries and unlabelled guesses are rejected',
    () {
      final selection = _selection('branch-a');
      for (final invalid in [
        [_claim('越界序号。', 3)],
        [
          {..._claim('原文之外。', 1), 'quote': '前缀：'},
        ],
        [
          {..._claim('损坏 UTF-16。', 1), 'quote': String.fromCharCode(0xD83D)},
        ],
        [
          {..._claim('猜测伪装为引文。', 1), 'kind': 'inference'},
        ],
      ]) {
        expect(
          () => BookQuestionAnswer.decode(
            citedQuestionFixture(invalid),
            selection,
          ),
          throwsFormatException,
        );
      }
      expect(
        () => BookQuestionAnswer.decode(
          jsonEncode({'claims': const [], 'followUps': const []}),
          selection,
        ),
        throwsFormatException,
      );
    },
  );

  test(
    'cross-chapter citations and history bind the exact selected sources',
    _crossChapterCitations,
  );
}

void _crossChapterCitations() {
  final first = _selection('branch-a');
  VersionAnchor later(String edition) => VersionChapter(
    baseId: first.baseId,
    chapterId: 'later-chapter',
    revision: edition,
    displayPolicyVersion: edition,
    paragraphs: const [VersionParagraph('p', _passage)],
  ).anchor('p', 3, _passage.length);
  BookQuestionScope choose(VersionAnchor last) => BookQuestionScope([
    (number: 1, title: '桥头', anchor: first, excerpt: false),
    (number: 12, title: '小门', anchor: last, excerpt: true),
  ]);
  final last = later('branch-a');
  final scope = choose(last);
  final cited = {..._claim('在小门听见第二次。', 2), 'chapter': 12};
  final answer = BookQuestionAnswer.decode(
    citedQuestionFixture([cited]),
    first,
    sources: scope,
  );
  final anchor = answer.claims.single.citation!;
  expect(anchor.chapterId, last.chapterId);
  expect(anchor.start, _passage.lastIndexOf(_quote));
  expect(anchor.end, anchor.start + _quote.length);
  expect(scope.sourceForCitation(anchor).number, 12);
  final history = BookQuestionHistory([(question: '哪里听到铃声？', answer: answer)]);
  history.check(first, (_) {}, sources: scope);
  final changed = choose(later('branch-b'));
  expect(changed.digest, isNot(scope.digest));
  expect(
    () => history.check(first, (_) {}, sources: changed),
    throwsFormatException,
  );

  for (final invalid in [
    {...cited, 'chapter': 2},
    {...cited, 'chapter': '12'},
    {...cited, 'occurrence': 3},
    _claim('缺少章节号。', 1),
    {'kind': 'inference', 'text': '猜测不能带出处。', 'chapter': 12},
  ]) {
    expect(
      () => BookQuestionAnswer.decode(
        citedQuestionFixture([invalid]),
        first,
        sources: scope,
      ),
      throwsFormatException,
    );
  }
}

VersionAnchor _selection(String edition) => VersionChapter(
  baseId: 'base',
  chapterId: 'chapter',
  revision: edition,
  displayPolicyVersion: edition,
  paragraphs: const [VersionParagraph('p', _passage)],
).anchor('p', 3, _passage.length);

Map<String, Object> _claim(String text, int occurrence) => {
  'kind': 'source',
  'text': text,
  'quote': _quote,
  'occurrence': occurrence,
};
