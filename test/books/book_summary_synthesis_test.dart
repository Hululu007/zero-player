import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/application/book_summary_overview_plan.dart';
import 'package:zero_player/features/books/application/book_summary_synthesis.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_text_version.dart';

void main() {
  _testSegments();
  _testVolumeResults();
  _testVolumeRanges();
}

void _testSegments() {
  test(
    'large volumes use contiguous reviewed windows with exact coverage and no sampled chapters',
    () {
      final completed = {
        for (final n in [1, 3, 13, 24, 25]) n: _chapter(n),
      };
      final eligible = [
        for (final n in [1, 3, 4, 12, 13, 24, 25])
          (chapter: _chapter(n).chapter, index: n - 1, fingerprint: 'proof$n'),
      ];
      final windows = BookSummarySynthesis.windows(
        const BookSummarySection(1, 25, '长卷样本'),
        eligible,
        completed,
        {12},
      );
      expect(
        windows.map((scope) => (scope.section.first, scope.section.last)),
        [(1, 12), (13, 24), (25, 25)],
      );
      expect(windows.first.unavailable, [2, 5, 6, 7, 8, 9, 10, 11, 12]);
      expect(windows.first.pending, [4]);
      expect(windows.first.sources.keys, ['1.1', '1.2', '3.1', '3.2']);
      expect(
        windows.expand(
          (scope) => scope.covered.map((chapter) => chapter.number),
        ),
        [1, 3, 13, 24, 25],
      );
      final payload =
          jsonDecode(windows.first.render('要求').split('\n')[3]) as Map;
      expect(payload['coverage']['summarized'], [1, 3]);
      expect(payload['coverage']['pending'], [4]);
      expect(windows.first.render('要求'), isNot(contains('private body')));
      expect(windows.first.render('要求'), isNot(contains('proof1')));
      expect(windows.map((window) => window.digest).toSet(), hasLength(3));
    },
  );

  test(
    'the same reviewed sources accept only bounded findings with real citations',
    () {
      final chapter = _chapter(7);
      final scope = BookSummarySynthesis.windows(
        const BookSummarySection(7, 7, ''),
        [(chapter: chapter.chapter, index: 6, fingerprint: 'proof7')],
        {7: chapter},
        {},
      ).single;
      final answer = BookSummarySynthesisAnswer.decode(
        '{"points":[{"text":"对照两个位置","sources":["7.1","7.2"]}]}',
        scope,
      );
      expect(answer.points.single.sources, ['7.1', '7.2']);
      for (final ids in ['[]', '["7.1","7.1"]', '["8.1"]', '[14]']) {
        expect(
          () => BookSummarySynthesisAnswer.decode(
            '{"points":[{"text":"结论","sources":$ids}]}',
            scope,
          ),
          throwsFormatException,
        );
      }
      expect(
        BookSummarySynthesisAnswer.decode(
          '{"points":[],"limitations":"材料不足"}',
          scope,
        ).points,
        isEmpty,
      );
      expect(
        () => BookSummarySynthesisAnswer.decode('{"points":[]}', scope),
        throwsFormatException,
      );
    },
  );
}

void _testVolumeResults() {
  test(
    'range merging keeps only saved findings and their exact source IDs',
    () async {
      final windows = _preparedWindows(30, [1, 3, 13, 14, 25], pending: [5]);
      final volume = BookSummaryVolumeGroup.plan(windows);
      final answers = {
        windows[0].digest: _answer(windows[0], '沿岸记下起点', ['1.2']),
        windows[1].digest: _answer(windows[1], '船长核对终点', ['13.2']),
      };
      final rollup = await volume.prepare(
        (scope) async => answers[scope.digest],
      );
      expect(rollup.isRollup, isTrue);
      expect(rollup.covered.map((chapter) => chapter.number), [1, 13]);
      expect(rollup.pending, [5]);
      expect(rollup.unavailable, containsAll([2, 4, 30]));
      expect(rollup.notIncluded, [3, 14, 25]);
      expect(
        rollup.covered.length +
            rollup.pending.length +
            rollup.unavailable.length +
            rollup.notIncluded.length,
        30,
      );
      expect(rollup.sources.keys, ['1.2', '13.2']);
      expect(
        rollup.sources['13.2']!.point.citation.proofFingerprint,
        'proof13',
      );
      final prompt = rollup.render('核对');
      expect(prompt, contains('沿岸记下起点'));
      expect(prompt, contains('船长核对终点'));
      expect(prompt, isNot(contains('第 13 章要点')));
      expect(prompt, isNot(contains('proof13')));
      expect(() => _answer(rollup, '引用未纳入章节', ['3.1']), throwsFormatException);
      expect(_answer(rollup, '比对起终点', ['1.2', '13.2']).points.single.sources, [
        '1.2',
        '13.2',
      ]);
      answers[windows[1].digest] = _answer(windows[1], '修正终点', ['13.2']);
      final changed = await volume.prepare(
        (scope) async => answers[scope.digest],
      );
      expect(changed.digest, isNot(rollup.digest));
    },
  );

  test(
    'a long volume can read a saved subrange and merge it with a later segment',
    () async {
      final windows = _preparedWindows(60, [1, 13, 50]);
      final volume = BookSummaryVolumeGroup.plan(windows);
      final answers = {
        windows[0].digest: _answer(windows[0], '开卷证据', ['1.1']),
        windows[1].digest: _answer(windows[1], '前半卷证据', ['13.2']),
        windows[4].digest: _answer(windows[4], '卷末证据', ['50.1']),
      };
      Future<BookSummarySynthesisAnswer?> read(
        BookSummarySynthesis scope,
      ) async => answers[scope.digest];
      await expectLater(volume.prepare(read), throwsFormatException);
      final first = await volume.children.first.prepare(read);
      expect(first.section.range, '第 1–36 章');
      answers[first.digest] = _answer(first, '前半卷结论', ['1.1', '13.2']);
      final full = await volume.prepare(read);
      expect(full.section.range, '第 1–60 章');
      expect(full.segments.map((part) => part.scope.section.range), [
        '第 1–36 章',
        '第 49–60 章',
      ]);
      expect(full.sources.keys, ['1.1', '13.2', '50.1']);
      expect(full.render('要求'), contains('前半卷结论'));
      answers[windows[0].digest] = _answer(windows[1], '错误阅读范围', ['13.2']);
      await expectLater(volume.prepare(read), throwsFormatException);
    },
  );
}

void _testVolumeRanges() {
  test('a ten-thousand-chapter volume keeps contiguous bounded ranges', () {
    final windows = _preparedWindows(10000, [1, 10000]);
    final volume = BookSummaryVolumeGroup.plan(windows);
    final original = <(int, int)>[];
    void check(BookSummaryVolumeGroup group) {
      if (group.segment case final segment?) {
        original.add((segment.section.first, segment.section.last));
        return;
      }
      expect(
        group.children.length,
        inInclusiveRange(2, BookSummaryVolumeGroup.partsPerRequest),
      );
      for (final child in group.children) {
        check(child);
      }
    }

    check(volume);
    expect(
      original,
      windows.map((window) => (window.section.first, window.section.last)),
    );
    expect(original.length, 834);
    expect(original.last, (9997, 10000));
  });

  test(
    'a selected range spanning volumes reuses the exact individual window IDs',
    () async {
      const north = BookSummarySection(1, 5, '北线');
      const south = BookSummarySection(6, 13, '南线');
      final completed = {1: _chapter(1), 13: _chapter(13)};
      final available = [
        for (final chapter in completed.values)
          (
            chapter: chapter.chapter,
            index: chapter.number - 1,
            fingerprint: 'proof${chapter.number}',
          ),
      ];
      final windows = BookSummarySynthesis.forSections(
        [north, south],
        available,
        completed,
        {},
      );
      final separate = [
        for (final section in [north, south])
          BookSummarySynthesis.windows(
            section,
            available,
            completed,
            {},
          ).single,
      ];
      expect(
        windows.map((scope) => scope.digest),
        separate.map((scope) => scope.digest),
      );
      final answers = {
        separate[0].digest: _answer(separate[0], '北线起点', ['1.1']),
        separate[1].digest: _answer(separate[1], '南线终点', ['13.2']),
      };
      final rollup = await BookSummaryVolumeGroup.plan(
        windows,
      ).prepare((scope) async => answers[scope.digest]);
      expect(rollup.section.range, '第 1–13 章');
      expect(rollup.section.volume, isEmpty);
      expect(rollup.segments.map((segment) => segment.scope.section.volume), [
        '北线',
        '南线',
      ]);
      expect(rollup.sources.keys, ['1.1', '13.2']);
    },
  );
}

List<BookSummarySynthesis> _preparedWindows(
  int last,
  List<int> ready, {
  List<int> pending = const [],
}) => BookSummarySynthesis.windows(
  BookSummarySection(1, last, '长卷'),
  [
    for (final n in [...ready, ...pending])
      (chapter: _chapter(n).chapter, index: n - 1, fingerprint: 'proof$n'),
  ],
  {for (final n in ready) n: _chapter(n)},
  {},
);

BookSummarySynthesisAnswer _answer(
  BookSummarySynthesis scope,
  String text,
  List<String> sources,
) => BookSummarySynthesisAnswer.decode(
  jsonEncode({
    'points': [
      {'text': text, 'sources': sources},
    ],
  }),
  scope,
);

BookSummaryChapterResult _chapter(int number) {
  final chapter = BookChapter(
    '章节 $number',
    Uri.https('summary.fixture.example', '/books/$number'),
  );
  const body = 'private body';
  final version = VersionChapter(
    baseId: 'catalog',
    chapterId: chapter.id,
    revision: 'read',
    displayPolicyVersion: 'policy',
    paragraphs: const [VersionParagraph('section', body)],
  );
  return (
    chapter: chapter,
    number: number,
    blocks: 2,
    points: List<BookSummaryPoint>.generate(
      2,
      (block) => (
        block: block,
        text: '第 $number 章要点 $block',
        citation: BookSummaryCitation(
          version.anchor('section', 0, body.length),
          proofFingerprint: 'proof$number',
        ),
      ),
    ),
  );
}
