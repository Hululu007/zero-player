import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/application/book_chapter_variants.dart';
import 'package:zero_player/features/books/application/book_reading_assistant.dart';
import 'package:zero_player/features/books/domain/book_assistant.dart';
import 'package:zero_player/features/books/domain/book_prompt_template.dart';
import 'package:zero_player/features/books/domain/book_story_candidate.dart';
import 'package:zero_player/features/books/domain/book_work_archive.dart';
import 'package:zero_player/features/supervision/domain/supervision_rules.dart';

import '../../test_support/book_assistant_fixture.dart';
import '../../test_support/book_work_continuity_fixture.dart';
import '../../test_support/mobile_app_fixture.dart';

const _quote = '牌印😊';
const _selection = '第一次$_quote，第二次$_quote。';
const _prefix = '未选前段。';

Map<String, Object> _candidate({
  String evidence = _quote,
  int occurrence = 2,
}) => {
  'subject': '牌印',
  'property': '持有人',
  'content': '仍在船尾',
  'perspective': '乙',
  'quote': evidence,
  'occurrence': occurrence,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('candidate evidence resolves an exact repeated UTF-16 occurrence', () {
    const text = '$_prefix$_selection';
    final chapter = workDraftChapter('book', 'chapter', 'edition', text);
    final anchor = chapter.anchor('chapter', _prefix.length, text.length);
    final found = BookStoryCandidate.decode(
      jsonEncode([_candidate()]),
      anchor,
    ).single;
    expect(found.evidence.start, text.lastIndexOf(_quote));
    expect(found.evidence.end, text.lastIndexOf(_quote) + _quote.length);
    expect(chapter.resolves(found.evidence), isTrue);
    expect(found.entry.perspective, '乙');
    expect(found.entry.checked, isFalse);
    expect(BookStoryCandidate.decode('[]', anchor), isEmpty);
  });

  test(
    'unsupported citations, broken Unicode and duplicate candidates fail closed',
    () {
      const text = '$_prefix$_selection';
      final chapter = workDraftChapter('book', 'chapter', 'edition', text);
      final anchor = chapter.anchor('chapter', _prefix.length, text.length);
      for (final response in [
        jsonEncode([_candidate(evidence: _prefix)]),
        jsonEncode([_candidate(occurrence: 3)]),
        jsonEncode([_candidate(occurrence: 0)]),
        jsonEncode([_candidate(), _candidate(occurrence: 1)]),
        jsonEncode([_candidate()..['perspective'] = '乙\n丙']),
        jsonEncode([_candidate()..['start'] = 8]),
        r'[{"subject":"\ud800","property":"地点","content":"船尾","perspective":"","quote":"牌印","occurrence":1}]',
      ]) {
        expect(
          () => BookStoryCandidate.decode(response, anchor),
          throwsFormatException,
        );
      }
    },
  );

  test('replacement templates retain the candidate evidence contract', () {
    const purpose = BookAssistantPurpose.storyFacts;
    final template = BookPromptTemplate(
      purpose: purpose,
      name: '替换模板',
      placement: BookPromptPlacement.replace,
      instructions: '证据范围 {{正文}}\n操作 {{输入}}',
    );
    final rendered = BookPromptTemplate.render(
      purpose: purpose,
      quote: _selection,
      input: BookStoryCandidate.instruction,
      template: template,
    );
    expect(rendered, contains(_selection));
    expect(rendered, endsWith(BookStoryCandidate.outputContract));
  });

  test(
    'adopting chosen candidates is atomic, anchored and repeatable',
    () async {
      final app = MobileAppFixture();
      await app.initialize();
      addTearDown(app.dispose);
      final fixture = await BookWorkContinuityFixture.seed(app.services);
      await _checkBatch(fixture);
    },
  );

  test(
    'structured candidate policy also applies before saving and on cache replay',
    () async {
      final app = MobileAppFixture();
      await app.initialize();
      addTearDown(app.dispose);
      final fixture = await BookWorkContinuityFixture.seed(app.services);
      await _checkCandidateResultPolicy(fixture);
    },
  );
}

Future<void> _checkCandidateResultPolicy(
  BookWorkContinuityFixture fixture,
) async {
  const forbidden = '舟门暗语';
  const body = BookWorkContinuityFixture.lateBody;
  final scope = fixture.variants(fixture.points.late);
  final chapter = workDraftChapter(
    fixture.book.id,
    scope.chapter.id,
    liveWorkReadingScope(fixture.rescued.id, fixture.rescued.head!),
    body,
  );
  final anchor = chapter.anchor(scope.chapter.id, 0, body.length);
  final response = jsonEncode([
    _candidate(evidence: '远章原作', occurrence: 1)..['content'] = forbidden,
  ]).replaceFirst(forbidden, r'\u821f\u95e8\u6697\u8bed');
  var calls = 0;
  final assistant = BookReadingAssistant(
    FakeBookAssistantProvider((prompt, token) async {
      token.check();
      expect(prompt.quote, body);
      expect(prompt.purpose, BookAssistantPurpose.storyFacts);
      calls++;
      return response;
    }),
    purposes: const {BookAssistantPurpose.storyFacts},
  );
  final reading = await fixture.reading(fixture.rescued);
  Future<BookAssistantResult> run({required bool permit}) => assistant.run(
    store: fixture.services.books.store,
    book: fixture.book,
    selection: anchor,
    purpose: BookAssistantPurpose.storyFacts,
    input: BookStoryCandidate.instruction,
    token: CancellationToken(),
    check: (text) {
      if (!permit && text.contains(forbidden)) throw const ContentBlocked();
    },
    validateSource: () async {
      expect((await reading.read(scope.chapter, fixture.token)).body, body);
    },
  );
  await expectLater(run(permit: false), throwsA(isA<ContentBlocked>()));
  final pending = await fixture.services.db.rows(
    'SELECT value FROM app_meta WHERE key GLOB ?',
    ['books_assistant:${fixture.book.id}:*'],
  );
  expect(pending.single['value'], contains('"status":"pending"'));
  expect(pending.single['value'], isNot(contains('"result"')));
  expect((await run(permit: true)).text, response);
  await expectLater(run(permit: false), throwsA(isA<ContentBlocked>()));
  expect(calls, 2);
  expect(await scope.workBranches(fixture.token), [fixture.rescued]);
}

Future<void> _checkBatch(BookWorkContinuityFixture fixture) async {
  final number = fixture.points.late;
  final scope = fixture.variants(number);
  final initial = fixture.rescued;
  const text = BookWorkContinuityFixture.lateBody;
  final chapter = workDraftChapter(
    fixture.book.id,
    scope.chapter.id,
    liveWorkReadingScope(initial.id, initial.head!),
    text,
  );
  final selection = chapter.anchor(scope.chapter.id, 0, text.length);
  final candidates = BookStoryCandidate.decode(
    jsonEncode([
      _candidate(evidence: '远章原作', occurrence: 1),
      _candidate(evidence: '可以阅读', occurrence: 1)
        ..['subject'] = '卷末'
        ..['property'] = '可见内容',
    ]),
    selection,
  );
  final chosen = [
    for (final candidate in candidates)
      (entry: candidate.entry, evidence: candidate.evidence),
  ];
  int checks = 0;
  Future<BookWorkBranch> save(BookWorkBranch expected) =>
      scope.addWorkStoryFacts(
        expected: expected,
        facts: chosen,
        token: fixture.token,
        revalidate: () async {
          checks++;
        },
      );
  final db = fixture.services.db;
  Future<List<Map<String, Object?>>> rows() => db.rows(
    'SELECT key FROM app_meta WHERE key GLOB ? ORDER BY key',
    ['books_variants:${fixture.book.id}:*'],
  );
  final before = await rows();
  await db.customStatement('''
    CREATE TEMP TRIGGER reject_candidate_index BEFORE INSERT ON app_meta
    WHEN NEW.key GLOB 'books_variants:*:work:index'
    BEGIN SELECT RAISE(ABORT, 'controlled candidate write failure'); END
  ''');
  try {
    await expectLater(
      save(initial),
      throwsA(
        predicate<Object>(
          (error) =>
              error.toString().contains('controlled candidate write failure'),
        ),
      ),
    );
  } finally {
    await db.customStatement('DROP TRIGGER reject_candidate_index');
  }
  expect(await rows(), before);
  final updated = await save(initial);
  expect(updated.count, initial.count + 1);
  await expectLater(save(initial), throwsFormatException);
  final reading = await fixture.reading(updated);
  final index = await reading.storyIndex(number, number, fixture.token);
  expect(index.notes, hasLength(2));
  expect(index.notes.every((note) => !note.entry.checked), isTrue);
  final note = index.notes.singleWhere((note) => note.entry.subject == '牌印');
  expect(await reading.storyEvidence(note, fixture.token), '远章原作');
  expect(await reading.read(scope.chapter, fixture.token), (
    body: text,
    adopted: false,
    stageSummary: null,
  ));
  final locked = await scope.lockWorkStoryEntry(
    expected: updated,
    chapterId: scope.chapter.id,
    id: note.entry.id,
    entryDigest: note.entry.digest,
    locked: true,
    token: fixture.token,
  );
  expect(await save(locked), locked);
  expect(checks, 4);
  final reread = await fixture.reading(locked);
  final stillLocked = (await reread.storyIndex(
    number,
    number,
    fixture.token,
  )).notes.singleWhere((item) => item.entry.id == note.entry.id);
  expect(stillLocked.entry.locked, isTrue);
}
