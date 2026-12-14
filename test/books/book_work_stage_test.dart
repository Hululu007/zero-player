import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/diagnostics/performance_counters.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/application/book_chapter_variants.dart';
import 'package:zero_player/features/books/application/book_reading_assistant.dart';
import 'package:zero_player/features/books/application/book_work_reading.dart';
import 'package:zero_player/features/books/application/book_work_stage.dart';
import 'package:zero_player/features/books/application/book_work_stage_run.dart';
import 'package:zero_player/features/books/data/book_vault.dart';
import 'package:zero_player/features/books/data/local_book_library.dart';
import 'package:zero_player/features/books/domain/book_assistant.dart';
import 'package:zero_player/features/books/domain/book_story_entry.dart';
import 'package:zero_player/features/books/domain/book_work_archive.dart';
import 'package:zero_player/features/books/domain/book_work_stage_checkpoint.dart';
import 'package:zero_player/features/books/domain/book_work_stage_draft.dart';
import 'package:zero_player/features/books/domain/book_work_stage_instructions.dart';
import 'package:zero_player/features/settings/data/model_scene_bindings.dart';
import 'package:zero_player/features/supervision/domain/supervision_rules.dart';

import '../../test_support/book_archive_output_fixture.dart';
import '../../test_support/book_assistant_fixture.dart';
import '../../test_support/book_work_continuity_fixture.dart';
import '../../test_support/book_work_stage_fixture.dart';
import '../../test_support/mobile_app_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('draft evidence must cite the new UTF-16 text and pass policy', () {
    const original = '底本文字';
    final source = workDraftChapter(
      'book',
      'chapter',
      'head',
      original,
    ).anchor('chapter', 0, original.length);
    final reply = BookWorkStageFixture.reply(1);
    final result = BookWorkStageDraft.decode(reply, source, (_) {});
    expect(result.facts.single.evidence.quote, BookWorkStageFixture.drafts[1]);
    expect(result.facts.single.evidence.end, result.text.length);
    final changed = jsonDecode(reply) as Map;
    (changed['facts'] as List).single['quote'] = original;
    expect(
      () => BookWorkStageDraft.decode(jsonEncode(changed), source, (_) {}),
      throwsFormatException,
    );
    final escaped = reply.replaceFirst('由甲持有', r'\u7531\u7532\u6301\u6709');
    expect(
      () => BookWorkStageDraft.decode(escaped, source, (text) {
        if (text.contains('由甲持有')) throw const ContentBlocked();
      }),
      throwsA(isA<ContentBlocked>()),
    );
  });

  test('stage scope confines dependencies to earlier selected chapters', () {
    const allowed = (first: 1, last: 4);
    const limits = BookAssistantBudget();
    for (final links in <Map<int, Set<int>>>[
      {
        1: {2},
      },
      {
        3: {3},
      },
      {
        3: {4},
      },
      {
        3: {0},
      },
      {
        4: {1},
      },
    ]) {
      expect(
        () => BookWorkStageFixture.scope(
          dependencies: links,
        ).validate(allowed, limits),
        throwsFormatException,
      );
    }
    expect(
      () => BookWorkStageFixture.scope(requests: 13).validate(allowed, limits),
      throwsFormatException,
    );
    BookWorkStageFixture.scope().validate(allowed, limits);
  });

  test(
    'saved stage scope only accepts distinct chapters before the batch',
    _verifySavedStageScope,
  );

  test(
    'stage requirements stay within the selected chapters',
    _verifyStageInstructionBounds,
  );

  test(
    'stage instructions bind plan identity and recheck read access',
    _verifyStageInstructionReadAccess,
  );

  test(
    'stage budgets, frozen independent work, causal resume and adoption',
    _verifyStageRun,
  );

  test(
    'a second bad chapter rolls back the entire stage adoption',
    _verifyStageRollback,
  );

  test(
    'a 10,000-chapter outline prepares only its chosen ending window',
    _verifyLargeStageWindow,
  );

  test(
    'shared story reads respect the private session and cancellation between windows',
    _verifySharedStoryAccess,
  );
}

void _verifyStageInstructionBounds() {
  final legacy = BookWorkStageFixture.scope().toJson();
  final scope = BookWorkStageFixture.scope(
    instructions: BookWorkStageInstructions(
      stage: ' 保留既定的航线 ',
      chapters: {3: '在旧仓会合', 1: '在老码头等候', 2: '   '},
    ),
  );
  final wire = scope.toJson();
  final saved = BookWorkStageScope.fromJson(wire);
  expect(BookWorkStageScope.fromJson(legacy).toJson(), legacy);
  expect(saved.toJson(), wire);
  expect(wire['instructions'], {
    'stage': '保留既定的航线',
    'chapters': [
      [1, '在老码头等候'],
      [3, '在旧仓会合'],
    ],
  });
  expect(saved.instructions.forChapter(2), {'stage': '保留既定的航线'});
  expect(saved.instructions.forChapter(3), {
    'stage': '保留既定的航线',
    'chapter': '在旧仓会合',
  });
  for (final entries in [
    [
      [2, '同章第一次'],
      [2, '同章第二次'],
    ],
    [
      [4, '范围外'],
    ],
    [
      [2, '字' * (BookWorkStageInstructions.maxChapterLength + 1)],
    ],
  ]) {
    expect(
      () => BookWorkStageScope.fromJson({
        ...legacy,
        'instructions': {'stage': '', 'chapters': entries},
      }),
      throwsFormatException,
    );
  }
  expect(
    () => BookWorkStageInstructions(
      stage: '字' * (BookWorkStageInstructions.maxStageLength + 1),
    ),
    throwsFormatException,
  );
}

Future<void> _verifyStageInstructionReadAccess() async {
  final app = MobileAppFixture();
  await app.initialize();
  addTearDown(app.dispose);
  final fixture = await BookWorkStageFixture.seed(app.services);
  const goal = '让陌生人稍后到达';
  final scope = BookWorkStageFixture.scope(
    instructions: BookWorkStageInstructions(chapters: {2: goal}),
  );
  var blocked = true;
  void check(String text) {
    if (blocked && text.contains(goal)) throw const ContentBlocked();
  }

  await expectLater(
    fixture.plan(scope, check: check),
    throwsA(isA<ContentBlocked>()),
  );
  blocked = false;
  final plan = await fixture.plan(scope, check: check);
  expect(plan.id, isNot((await fixture.plan(BookWorkStageFixture.scope())).id));
  blocked = true;
  final first = plan.chapters.first;
  final second = plan.chapters[1];
  plan.check(first, first.anchor.quote);
  expect(
    () => plan.check(second, second.anchor.quote),
    throwsA(isA<ContentBlocked>()),
  );
  expect(plan.checkInstructions, throwsA(isA<ContentBlocked>()));
}

Future<void> _verifySharedStoryAccess() async {
  final app = MobileAppFixture();
  await app.initialize();
  addTearDown(app.dispose);
  final fixture = await BookWorkStageFixture.seed(app.services);
  final scope = BookWorkStageFixture.scope();
  final publicPlan = await fixture.plan(scope);
  final store = app.services.books.store;
  final book = fixture.work.book;
  final key = 'books_variants:${book.id}:work:history:${fixture.branch.head}';
  const password = 'synthetic-writing-vault';
  await store.vault.create(password);
  await store.moveToVault(book);
  expect(await store.read(key), isNull);
  expect(await store.readBookValue(book, key), isA<List>());
  final privatePlan = await fixture.plan(scope);
  expect(
    privatePlan.chapters.map((item) => item.facts.digest),
    publicPlan.chapters.map((item) => item.facts.digest),
  );

  var visited = 0;
  await expectLater(
    fixture.plan(
      scope,
      check: (text) {
        if (!text.startsWith('{"startChapter"')) return;
        visited++;
        store.vault.lock();
      },
    ),
    throwsA(anyOf(isA<ContentBlocked>(), isA<VaultLockedException>())),
  );
  expect(visited, 1);
  expect(store.vault.unlocked, false);
  expect(await store.vault.unlock(password), isTrue);

  final reading = await fixture.work.reading(fixture.branch);
  final token = CancellationToken();
  const windows = [(first: 1, through: 1), (first: 1, through: 2)];
  await expectLater(
    reading.visitStoryWindows(windows, token, (index, _) {
      expect(index, 0);
      token.cancel();
    }),
    throwsA(isA<RequestCancelled>()),
  );
  expect((await fixture.plan(scope)).chapters, hasLength(3));
}

void _verifySavedStageScope() {
  final scope = BookWorkStageScope(
    range: (first: 3, last: 4, factsFrom: 2),
    dependencies: const {},
    budget: const BookAssistantBudget(),
    adoptedChapters: const [2, 1],
  );
  final stored = scope.toJson();
  final restored = BookWorkStageScope.fromJson(stored);
  expect(restored.adoptedChapters, [1, 2]);
  expect(restored.withBudget(const BookAssistantBudget()).toJson(), stored);
  for (final invalid in [
    [0],
    [3],
    [4],
    [1, 1],
    [1, 2, 3, 4, 5],
    ['1'],
    null,
  ]) {
    expect(
      () =>
          BookWorkStageScope.fromJson({...stored, 'adoptedChapters': invalid}),
      throwsFormatException,
    );
  }
  final legacy = {...stored, 'carryPrevious': true}..remove('adoptedChapters');
  expect(BookWorkStageScope.fromJson(legacy).toJson(), legacy);
}

Future<void> _verifyLargeStageWindow() async {
  final app = MobileAppFixture();
  await app.initialize();
  addTearDown(app.dispose);
  const count = 10000;
  const window = (first: count - 1, last: count);
  final fixture = await BookWorkContinuityFixture.seed(
    app.services,
    longCatalog: true,
    longCatalogLength: count,
    penultimateBody: '第九千九百九十九章留有明确的离线底本。',
  );
  const older = 280;
  const adoptedBody = '印信已经交由甲保管。';
  final changed = await _adoptDistantStageChapter(fixture, older, adoptedBody);
  final versions = fixture.variants(1);
  final branch = await versions.saveWorkStoryEntry(
    expected: changed,
    chapterId: fixture.at(1).id,
    entry: const BookStoryEntry(
      kind: BookStoryEntryKind.outline,
      subject: '万章样书的收尾',
      content: '结尾两章整理遗落的书信。',
      activeChapters: window,
    ),
    entryDigest: null,
    token: fixture.token,
  );
  final reading = await fixture.reading(branch);
  expect(reading.chapters, hasLength(count));
  expect(
    (await reading.storyIndex(
      1,
      1,
      fixture.token,
    )).notes.any((item) => item.entry.subject == '万章样书的收尾'),
    isFalse,
  );
  final previousCounters = PerformanceCounters.enabled;
  PerformanceCounters.enabled = true;
  addTearDown(() => PerformanceCounters.enabled = previousCounters);
  final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;
  final timer = Stopwatch()..start();
  expect(reading.adoptedChaptersBefore(count - 1), [older, 1]);
  final outline = (await reading.storyIndex(
    1,
    count,
    fixture.token,
  )).notes.singleWhere((item) => item.entry.subject == '万章样书的收尾');
  final scope = BookWorkStageScope(
    range: BookWorkStageScope.suggestRange(
      reading,
      outline.entry.activeChapters!,
    )!,
    dependencies: const {
      count: {count - 1},
    },
    budget: const BookAssistantBudget(requests: 2),
    adoptedChapters: const [older, 1],
  );
  final restored = BookWorkStageScope.fromJson(scope.toJson());
  expect(restored.adoptedChapters, [1, older]);
  final plan = await BookWorkStagePlan.prepare(
    reading: reading,
    branch: branch,
    outline: outline,
    scope: restored,
    limits: const BookAssistantBudget(),
    checkScope: (_) {},
    token: fixture.token,
  );
  expect(plan.chapters.map((item) => item.number), [count - 1, count]);
  expect(plan.chapters.first.anchor.quote, contains('明确的离线底本'));
  expect(plan.chapters.last.anchor.quote, BookWorkContinuityFixture.lateBody);
  for (final item in plan.chapters) {
    expect(item.facts.adoptedChanges.map((change) => change.after), [
      BookWorkContinuityFixture.rescuedBody,
      adoptedBody,
    ]);
    expect(
      item.facts.adoptedChanges.last.before,
      BookWorkContinuityFixture.inheritBody,
    );
    expect(item.facts.facts, isEmpty);
    await plan.verifyPinned(item);
  }
  final dispatched =
      (PerformanceCounters.snapshot()['network.started'] ?? 0) - requests;
  expect(dispatched, 0);
  debugPrintSynchronously(
    'ZP_AI_WRITING_LONG_CATALOG chapters=$count selected=2 '
    'network=$dispatched elapsedMs=${timer.elapsedMilliseconds}',
  );
}

Future<BookWorkBranch> _adoptDistantStageChapter(
  BookWorkContinuityFixture fixture,
  int number,
  String draft,
) async {
  final reading = await fixture.reading(fixture.rescued);
  final chapter = fixture.at(number);
  final original = (await reading.read(chapter, fixture.token)).body;
  return fixture
      .variants(number)
      .adoptWorkDraft(
        branchId: fixture.rescued.id,
        edition: fixture.rescued.head!,
        anchor: workDraftChapter(
          fixture.book.id,
          chapter.id,
          reading.scope,
          original,
        ).anchor(chapter.id, 0, original.length),
        draft: draft,
        token: fixture.token,
      );
}

Future<void> _verifyStageRun() async {
  final app = MobileAppFixture();
  await app.initialize();
  addTearDown(app.dispose);
  final fixture = await BookWorkStageFixture.seed(app.services);
  final target = await bindWorkStageFixture(app.services);
  await app.services.externalSharingPolicy.setConsent(target, true);
  final calls = <int, String>{};
  final parallel = Completer<void>();
  final assistant = BookConfiguredAssistant(
    completeLocally: (request, _, token) async {
      final number = workStageFixtureChapter(request.jsonBody);
      expect(calls, isNot(contains(number)));
      calls[number] = request.jsonBody;
      if (number < 3) {
        if (calls.length == 2) parallel.complete();
        await parallel.future.timeout(const Duration(seconds: 4));
      }
      token.check();
      return chatCompletionFixture(BookWorkStageFixture.reply(number));
    },
  );
  final paused = await _prepareRun(fixture, assistant, requests: 2);
  final token = fixture.work.token;
  final first = await paused.prepareNext(token);
  expect(first.requests.map((item) => item.chapter.number), [1, 2]);
  for (final item in first.requests) {
    final prompt = workStageFixturePrompt(item.preview.request.jsonBody);
    expect(prompt, contains('"dependencies":[]'));
    expect(prompt, contains(BookWorkStageFixture.name));
    expect(prompt, isNot(contains(BookWorkContinuityFixture.lateBody)));
    for (final prior in BookWorkStageFixture.summaries.values) {
      expect(prompt, isNot(contains(prior)));
    }
  }
  await expectLater(
    paused.execute(first, token, canDispatch: () async => false),
    throwsFormatException,
  );
  expect(paused.usedCalls, 0);
  expect(calls, isEmpty);
  await paused.execute(
    await paused.prepareNext(token),
    token,
    canDispatch: _online,
  );
  expect(paused.usedCalls, 2);
  final next = await paused.prepareNext(token);
  expect(next.requests.single.chapter.number, 3);
  expect(paused.withinStageBudget(next), isFalse);
  await expectLater(
    paused.execute(next, token, canDispatch: _online),
    throwsFormatException,
  );
  expect(calls.keys.toSet(), {1, 2});
  await _finishStage(fixture, assistant, calls);
}

Future<void> _verifyStageRollback() async {
  final app = MobileAppFixture();
  await app.initialize();
  addTearDown(app.dispose);
  final fixture = await BookWorkStageFixture.seed(app.services);
  final plan = await fixture.plan(BookWorkStageFixture.scope());
  final parts = plan.chapters.take(2).toList();
  final scope = fixture.work.variants(1);
  final token = fixture.work.token;
  final before = await app.services.db.rows(
    'SELECT key, value FROM app_meta ORDER BY key',
  );
  await expectLater(
    scope.adoptWorkStage(
      expected: fixture.branch,
      chapters: [
        (
          chapter: parts[0].chapter,
          anchor: parts[0].anchor,
          draft: '本应回滚的有效正文',
          summary: '本应回滚的摘要',
          pendingChecks: ['一并回滚的核对记录'],
        ),
        (
          chapter: parts[1].chapter,
          anchor: parts[0].anchor,
          draft: '引文属于另一章',
          summary: '第二章的合成摘要',
          pendingChecks: [],
        ),
      ],
      revalidate: () async {},
      token: token,
      review: (title: '阶段事务回滚', summary: '不会留下的汇总', pending: 1),
    ),
    throwsFormatException,
  );
  expect(await scope.workBranches(token), [fixture.branch]);
  expect(
    await app.services.db.rows('SELECT key, value FROM app_meta ORDER BY key'),
    before,
  );
}

Future<bool> _online() async => true;

Future<BookWorkStageRun> _prepareRun(
  BookWorkStageFixture fixture,
  BookConfiguredAssistant assistant, {
  int requests = 3,
}) async {
  final plan = await fixture.plan(
    BookWorkStageFixture.scope(requests: requests),
  );
  final binding = await plan
      .authorization(plan.chapters.first)
      .inspect(ModelScene.rewrite);
  return BookWorkStageRun(plan, binding, assistant);
}

Future<void> _finishStage(
  BookWorkStageFixture fixture,
  BookConfiguredAssistant assistant,
  Map<int, String> calls,
) async {
  final run = await _prepareRun(fixture, assistant);
  final token = fixture.work.token;
  final replay = await run.prepareNext(token);
  expect(replay.calls, 0);
  await run.execute(replay, token, canDispatch: () async => false);
  expect(run.usedCalls, 0);
  final next = await run.prepareNext(token);
  final sent = next.requests.single.preview.request.jsonBody;
  final prompt = workStageFixturePrompt(sent);
  expect(prompt, contains(BookWorkStageFixture.summaries[1]!));
  expect(prompt, contains(BookWorkStageFixture.summaries[2]!));
  expect(prompt, isNot(contains(BookWorkStageFixture.drafts[1]!)));
  await run.execute(next, token, canDispatch: _online);
  expect(run.usedCalls, 1);
  expect(run.usedCharacters, next.characters);
  expect(calls[3], sent);
  final issues = run.review({1, 2, 3});
  expect(
    issues
        .where((item) => item.title.contains('锁定'))
        .map((item) => item.chapter),
    [1],
  );
  expect(
    issues
        .where((item) => item.detail == BookWorkStageFixture.unresolved)
        .single
        .chapter,
    3,
  );
  expect(run.canAdopt({3}), isFalse);
  expect(run.canAdopt({1, 3}), isFalse);
  expect(run.canAdopt({1, 2, 3}), isTrue);
  final review = await run.compare(run.plan.chapters.first, token);
  expect(review.original, BookWorkContinuityFixture.firstBody);
  expect(review.current, BookWorkContinuityFixture.rescuedBody);
  expect(review.draft, BookWorkStageFixture.drafts[1]);
  expect(await fixture.work.variants(1).workBranches(token), [fixture.branch]);
  final adopted = await run.adopt({1, 2, 3}, token);
  expect(adopted.count, fixture.branch.count + 3);
  final reading = await fixture.work.reading(adopted);
  for (final item in BookWorkStageFixture.drafts.entries) {
    final shown = await reading.read(fixture.work.at(item.key), token);
    expect(shown.body, item.value);
    expect(shown.stageSummary, BookWorkStageFixture.summaries[item.key]);
  }
  expect(
    (await reading.read(fixture.work.at(4), token)).body,
    BookWorkContinuityFixture.lateBody,
  );
  final savedFacts = (await reading.storyIndex(1, 1, token)).notes;
  final locked = savedFacts.singleWhere(
    (item) => item.entry.content == BookWorkStageFixture.locked,
  );
  expect(locked.entry.locked, isTrue);
  final checkpoints = (await reading.storyIndex(3, 3, token)).notes;
  final pending = checkpoints.singleWhere(
    (item) => item.entry.subject == '阶段一致性待核对',
  );
  expect(pending.entry.content, contains(BookWorkStageFixture.unresolved));
  expect(pending.entry.checked, isFalse);
  await _recoverStage(fixture, adopted);
}

Future<void> _recoverStage(
  BookWorkStageFixture fixture,
  BookWorkBranch adopted,
) async {
  final folder = await Directory.systemTemp.createTemp('zero-adopted-stage-');
  addTearDown(() => folder.delete(recursive: true));
  final file = File('${folder.path}/stage.zpwork');
  final token = fixture.work.token;
  await withBookArchiveOutput(
    file,
    (output) => fixture.work
        .variants(1)
        .backupWorkBranch(adopted, token, visible: () => true, output: output),
  );
  expect(await bookArchiveVersion(file), 18);
  await fixture.work.services.close();
  final app = MobileAppFixture();
  await app.initialize();
  addTearDown(app.dispose);
  final books = app.services.books;
  final library = books.localBooks;
  final book = await library.restoreArchive(
    await library.previewArchive(file, token),
    token,
  );
  final archive = await library.archivedWork(book, token.check);
  final reading = BookWorkReading.fromArchive(
    books: books,
    book: book,
    work: archive,
    branch: archive.primary,
    version: archive.primary.history.length,
  );
  final restored = await reading.read(reading.chapters[2], token);
  expect(restored, (
    body: BookWorkStageFixture.drafts[3]!,
    adopted: true,
    stageSummary: BookWorkStageFixture.summaries[3],
  ));
  expect(archive.stageSummaries, hasLength(3));
  await _checkRecoveredStage(file, reading, archive, token);
  final older = BookWorkReading.fromArchive(
    books: books,
    book: book,
    work: archive,
    branch: archive.primary,
    version: archive.primary.history.length - 1,
  );
  expect((await older.read(older.chapters[2], token)).stageSummary, isNull);
  expect(
    (await older.read(older.chapters.first, token)).stageSummary,
    BookWorkStageFixture.summaries[1],
  );
  final invalidManifest = archive.toJson();
  final invalidSummaries = invalidManifest['stageSummaries'] as Map;
  final revision = invalidSummaries.keys.first;
  invalidSummaries[revision] = ['0' * 64, '不属于此章正文的摘要'];
  expect(
    () => BookWorkArchive.fromJson(invalidManifest),
    throwsFormatException,
  );
  final notes = await reading.storyIndex(1, 3, token);
  final review = notes.notes.singleWhere(
    (item) =>
        item.chapter.id == reading.chapters[2].id &&
        item.entry.subject == '阶段一致性待核对',
  );
  expect(review.entry.content, contains(BookWorkStageFixture.unresolved));
  expect(
    notes.notes
        .singleWhere(
          (item) => item.entry.content == BookWorkStageFixture.locked,
        )
        .entry
        .locked,
    isTrue,
  );
  await _repackEditedStageArchive(folder, reading, token);
}

Future<void> _checkRecoveredStage(
  File file,
  BookWorkReading reading,
  BookWorkArchive archive,
  CancellationToken token,
) async {
  expect(archive.stageCheckpoints.keys, [archive.history.last.id]);
  expect(reading.stageCheckpointsBefore(3), isEmpty);
  final material = await reading.readStageCheckpoint(
    archive.history.last.id,
    4,
    token,
  );
  expect(material.chapters, [1, 2, 3]);
  expect(material.summary, contains(BookWorkStageFixture.summaries[2]!));
  expect(material.pending, greaterThan(0));
  final bad = archive.toJson();
  final stages = bad['stageCheckpoints'] as Map;
  final row = stages[archive.history.last.id] as List;
  final members = row[3] as List;
  (members.first as List)[1] = archive.history.last.chapterRevision;
  expect(() => BookWorkArchive.fromJson(bad), throwsFormatException);

  final legacy = File('${file.parent.path}/chapter-summaries-v14.zpwork');
  await writeProjectedNetworkWorkArchive(
    file,
    legacy,
    token,
    (work) => work.copyWith(stageCheckpoints: const {}),
  );
  final preview = await reading.books.localBooks.previewArchive(legacy, token);
  expect(preview.work.stageCheckpoints, isEmpty);
  expect(preview.work.stageSummaries, hasLength(3));
  final version15 = File('${file.parent.path}/stage-summary-v15.zpwork');
  await writeProjectedNetworkWorkArchive(
    file,
    version15,
    token,
    withoutStageFactInputs,
  );
  expect(await bookArchiveVersion(version15), 15);
  final older = await reading.books.localBooks.previewArchive(version15, token);
  expect(older.work.stageCheckpoints, hasLength(1));
  expect(older.work.stageSummaries, hasLength(3));
  final version17 = File('${file.parent.path}/stage-facts-v17.zpwork');
  await writeProjectedNetworkWorkArchive(
    file,
    version17,
    token,
    (work) => work.copyWith(
      stageCheckpoints: {
        for (final entry in work.stageCheckpoints.entries)
          entry.key: BookWorkStageCheckpoint(
            entry.value.review,
            entry.value.members,
            inputs: entry.value.inputs,
          ),
      },
    ),
  );
  expect(await bookArchiveVersion(version17), 17);
  final facts = await reading.books.localBooks.previewArchive(version17, token);
  expect(facts.work.stageCheckpoints.values.single.inputs?.facts, isNotEmpty);
}

Future<void> _repackEditedStageArchive(
  Directory folder,
  BookWorkReading reading,
  CancellationToken token,
) async {
  final books = reading.books;
  final library = books.localBooks;
  final chapter = reading.chapters[2];
  final pinned = await reading.read(chapter, token);
  final edition = reading.recovered!;
  const editedBody = '在恢复的作品包内改写这一章。';
  final edited = await library.adoptArchivedChapter(
    book: reading.book,
    source: edition.branch,
    version: edition.version,
    chapterId: chapter.uri.fragment,
    original: pinned.body,
    modified: editedBody,
    active: token.check,
    verifyDisplay: () async {
      expect((await reading.read(chapter, token)).body, pinned.body);
    },
  );
  final repack = File('${folder.path}/edited-stage.zpwork');
  await withBookArchiveOutput(
    repack,
    (output) => library.backupRecoveredArchive(
      reading.book,
      token,
      visible: () => true,
      output: output,
    ),
  );
  final preview = await library.previewArchive(repack, token);
  expect(preview.work.stageSummaries, edited.work.stageSummaries);
  final imported = await library.restoreArchive(preview, token);
  final work = await library.archivedWork(imported, token.check);
  BookWorkReading atVersion(int number) => BookWorkReading.fromArchive(
    books: books,
    book: imported,
    work: work,
    branch: work.primary,
    version: number,
  );
  final latest = atVersion(work.primary.history.length);
  final history = atVersion(work.primary.history.length - 1);
  final rewritten = await latest.read(latest.chapters[2], token);
  expect(rewritten.body, editedBody);
  expect(rewritten.stageSummary, isNull);
  expect(
    (await history.read(history.chapters[2], token)).stageSummary,
    pinned.stageSummary,
  );
  final stage = work.stageCheckpoints.keys.single;
  expect(latest.stageCheckpoint(stage, 4)?.current, isFalse);
  expect(history.stageCheckpoint(stage, 4)?.current, isTrue);
  final old = await latest.readStageCheckpoint(
    stage,
    4,
    token,
    reviewOriginal: true,
  );
  expect(old.summary, contains(BookWorkStageFixture.summaries[3]!));
  debugPrintSynchronously(
    'ZP_ADOPTED_SUMMARY_ARCHIVE_VERIFIED summaries=3 repacked=true historical=true '
    'stageCheckpoints=1 legacyV14=true staleAfterEdit=true',
  );
}
