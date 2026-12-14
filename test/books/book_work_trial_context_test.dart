import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/application/book_chapter_variants.dart';
import 'package:zero_player/features/books/application/book_work_trial_context.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_story_entry.dart';
import 'package:zero_player/features/books/domain/book_text_version.dart';
import 'package:zero_player/features/books/domain/book_work_stage_checkpoint.dart';

void main() {
  test('trial material uses reviewed dependencies and hides future data', () {
    final evidence = _fact('钥匙曾在窗边', active: (first: 1, last: 1));
    final unrelated = _fact('已经失效且无关', active: (first: 1, last: 1));
    final current = _fact(
      '信使带走钥匙',
      locked: true,
      dependencies: {evidence.id: evidence.digest},
    );
    final future = _fact('未来同章伏笔', active: (first: 3, last: null));
    final anotherChapter = _fact('范围外章节秘密');
    final unchecked = _fact('未核对资料', checked: false);
    final entries = [
      (1, evidence),
      (1, unrelated),
      (2, current),
      (2, future),
      (2, unchecked),
      (3, anotherChapter),
    ];
    final enough = _context(entries, first: 1);
    expect(enough.facts.map((fact) => fact.note.entry), [current, evidence]);
    expect(enough.facts.last.historical, isTrue);
    expect(enough.unchecked, 1);
    expect(enough.uncheckedLocked, 0);
    expect(enough.json, contains('"historicalEvidence":true'));
    for (final item in [unrelated, future, anotherChapter, unchecked]) {
      expect(enough.json, isNot(contains(item.content)));
    }

    final noDependency = _context(entries, first: 2);
    expect(noDependency.facts, isEmpty);
    expect(noDependency.uncheckedLocked, 1);
    expect(noDependency.unchecked, 2);
    expect(noDependency.json, isNot(contains(evidence.content)));
    expect(noDependency.json, isNot(contains(current.content)));
  });

  test('locked facts take priority and budget drops whole optional rows', () {
    final lock = _fact('锁定${'甲' * 2700}', locked: true);
    final optional = _fact('优先可用${'乙' * 2700}');
    final excess = _fact('余量不足${'丙' * 2700}');
    final result = _context([(2, optional), (2, excess), (2, lock)]);
    expect(result.facts.map((fact) => fact.note.entry), [lock, optional]);
    expect(result.overBudget, 1);
    expect(
      result.json.length,
      lessThanOrEqualTo(BookWorkTrialContext.maxCharacters),
    );
    expect(jsonDecode(result.json)['facts'], hasLength(2));
    expect(result.json, isNot(contains(excess.subject)));
    expect(
      () => _context([
        (2, lock),
        (2, _fact('第二条${'乙' * 2700}', locked: true)),
        (2, _fact('第三条${'丙' * 2700}', locked: true)),
      ]),
      throwsFormatException,
    );
  });

  test('adopted summaries use remaining space after the reviewed facts', () {
    const summary = '阶段章摘要，钥匙转交给旧仓守门人。';
    final locked = [
      (2, _fact('第一条锁定${'甲' * 2600}', locked: true)),
      (2, _fact('第二条锁定${'乙' * 2600}', locked: true)),
    ];
    final available = _context(locked, adopted: [_adopted(summary: summary)]);
    expect(available.json, contains('"stageSummary":"$summary"'));
    expect(available.appendTo('试写'), contains('阶段章摘要来自已采用稿'));

    final base = _context(locked, adopted: [_adopted()]);
    final extra = BookWorkTrialContext.maxCharacters - base.json.length - 8;
    expect(extra, greaterThan(0));
    final squeezed = _context(
      locked,
      adopted: [_adopted(before: '原${'档' * extra}', summary: summary)],
    );
    expect(
      squeezed.facts.map((item) => item.note.entry),
      locked.map((item) => item.$2),
    );
    expect(squeezed.json, contains('"after":"已采用片段"'));
    expect(squeezed.json, isNot(contains('stageSummary')));
    expect(
      squeezed.json.length,
      lessThanOrEqualTo(BookWorkTrialContext.maxCharacters),
    );
  });

  test(
    'selected stage material is bounded by earlier chapters and budget',
    _verifyStageMaterialLimits,
  );
}

void _verifyStageMaterialLimits() {
  final stage = (
    revision: _revision,
    version: 7,
    title: '木桥接应阶段',
    summary: '灯号调整后改走水路',
    pending: 2,
    chapters: [1],
  );
  final available = _context([], previousStage: stage);
  expect(jsonDecode(available.json)['previousStage'], {
    'version': 7,
    'title': stage.title,
    'summary': stage.summary,
    'pendingAtAdoption': 2,
    'chapters': [1],
  });
  expect(_context([]).json, isNot(contains(stage.summary)));
  expect(
    () => _context(
      [],
      previousStage: (
        revision: stage.revision,
        version: stage.version,
        title: stage.title,
        summary: stage.summary,
        pending: stage.pending,
        chapters: [1, 2],
      ),
    ),
    throwsFormatException,
  );
  final availableLength =
      BookWorkTrialContext.maxCharacters - _context([]).json.length - 120;
  expect(
    () => _context(
      [],
      adopted: [_adopted(before: '档' * availableLength)],
      previousStage: (
        revision: stage.revision,
        version: stage.version,
        title: stage.title,
        summary: '前情' * 300,
        pending: stage.pending,
        chapters: stage.chapters,
      ),
    ),
    throwsFormatException,
  );
}

final _chapters = [
  for (var number = 1; number <= 3; number++)
    BookChapter('第 $number 章', Uri.https('trial.example', '/$number')),
];
final _revision = versionTextDigest('trial-edition');

BookWorkAdoptedChange _adopted({String before = '原', String? summary}) => (
  number: 1,
  title: _chapters.first.title,
  revision: _revision,
  before: before,
  after: '已采用片段',
  stageSummary: summary,
);

BookStoryEntry _fact(
  String content, {
  bool locked = false,
  bool checked = true,
  StoryChapterWindow? active,
  Map<String, String> dependencies = const {},
}) => BookStoryEntry(
  id: versionTextDigest(content),
  kind: BookStoryEntryKind.fact,
  subject: content.substring(0, 4),
  property: '记录',
  content: content,
  revision: _revision,
  locked: locked,
  checked: checked,
  activeChapters: active,
  dependencies: dependencies,
);

BookWorkTrialContext _context(
  List<(int, BookStoryEntry)> entries, {
  int first = 2,
  List<BookWorkAdoptedChange> adopted = const [],
  BookWorkStageMaterial? previousStage,
}) => BookWorkTrialContext.select(
  (
    notes: reviewWorkStoryNotes([
      for (final (number, entry) in entries)
        (chapter: _chapters[number - 1], entry: entry, revision: _revision),
    ]),
    withoutNotes: 0,
  ),
  first: first,
  through: 2,
  chapterIds: _chapters.getRange(first - 1, 2).map((item) => item.id).toSet(),
  adoptedChanges: adopted,
  previousStage: previousStage,
);
