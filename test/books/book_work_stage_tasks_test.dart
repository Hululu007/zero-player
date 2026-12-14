import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/diagnostics/performance_counters.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/core/persistence/installation_metadata.dart';
import 'package:zero_player/features/books/application/book_chapter_variants.dart';
import 'package:zero_player/features/books/application/book_reading_assistant.dart';
import 'package:zero_player/features/books/application/book_work_reading.dart';
import 'package:zero_player/features/books/application/book_work_stage.dart';
import 'package:zero_player/features/books/application/book_work_stage_repair.dart';
import 'package:zero_player/features/books/application/book_work_stage_run.dart';
import 'package:zero_player/features/books/application/book_work_stage_task_open.dart';
import 'package:zero_player/features/books/application/book_work_stage_tasks.dart';
import 'package:zero_player/features/books/application/book_work_trial_context.dart';
import 'package:zero_player/features/books/data/book_vault.dart';
import 'package:zero_player/features/books/data/local_book_library.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_assistant.dart';
import 'package:zero_player/features/books/domain/book_work_archive.dart';
import 'package:zero_player/features/books/domain/book_story_entry.dart';
import 'package:zero_player/features/books/domain/book_work_stage_instructions.dart';
import 'package:zero_player/features/settings/data/model_scene_bindings.dart';
import 'package:zero_player/features/settings/data/backup_service.dart';
import 'package:zero_player/features/supervision/domain/supervision_rules.dart';

import '../../test_support/book_assistant_fixture.dart';
import '../../test_support/book_archive_output_fixture.dart';
import '../../test_support/book_work_continuity_fixture.dart';
import '../../test_support/book_work_stage_fixture.dart';
import '../../test_support/book_work_stage_history_fixture.dart';

part 'book_work_stage_impact_cases.dart';
part 'book_work_stage_fact_cases.dart';
part 'book_work_stage_repair_cases.dart';
part 'book_work_stage_redo_cases.dart';
part 'book_work_stage_scale_cases.dart';
part 'book_work_stage_summary_cases.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'a disk restart resumes only missing chapters within the same task budget',
    _resumeFromDisk,
  );
  test(
    'a cancelled request keeps its reservation and explicit retry identity',
    _reservedRetry,
  );
  test(
    'historical drafts reassemble or fork independently and follow the book vault',
    _reviewOldDraft,
  );
  test(
    'a reply received after the branch advances becomes a historical draft',
    _saveReplyAcrossHeadChange,
  );
  test(
    'a stage redo carries unchanged drafts and resumes only affected chapters',
    _redoOnlyAffected,
  );
  test(
    'an out-of-scope edit reuses every draft and stale redo cannot commit',
    _redoWithoutRequests,
  );
  test(
    'a stage checkpoint survives restart after hundreds of earlier tasks',
    _measureStageHistory,
  );
  test(
    'a cancelled stage conversion restores the complete legacy record',
    _verifyStageConversionRollback,
  );
  test(
    'an encrypted legacy stage converts and rolls back within the vault',
    () => _verifyStageConversionRollback(private: true),
  );
  test(
    'SQLite space exhaustion preserves legacy stage progress for retry',
    _verifyStageConversionDiskFull,
  );
  test(
    'an adopted chapter summary follows its revision across writing, reopen, rollback and vault lock',
    _verifyAdoptedStageSummary,
  );
  test(
    'a filtered adopted summary disappears from the restored reader and gates repacking',
    _verifyFilteredStageSummary,
  );
  test(
    'a filtered stage checkpoint gates live and recovered work packages',
    () => _verifyFilteredStageSummary(checkpointOnly: true),
  );
  test(
    'stage inputs propagate across revisions, restart, fork, rollback and work archives',
    _verifyStageImpact,
  );
  test(
    'blocking an upstream summary invalidates downstream access after a warm read',
    _verifyStageInputPolicy,
  );
  test(
    'a used fact revision marks its target chapter and carries through stage history and archives',
    _verifyStageFacts,
  );
  test(
    'rebuilding adopted chapters keeps other revisions and resumes the sparse job',
    _verifyAdoptedStageRepair,
  );
}

Future<void> _resumeFromDisk() async {
  final disk = await _StageDisk.open();
  final instructions = BookWorkStageInstructions(
    stage: '统一使用旧仓和木桥的地名',
    chapters: {1: '让甲暂留在码头', 2: '让乙先查访旧木桥', 3: '两人在旧仓会合'},
  );
  final seed = await disk.seed(
    requests: 2,
    instructions: instructions,
    browseThrough: 4,
  );
  final wave = await seed.run.prepareNext(disk.token);
  for (final item in wave.requests) {
    final prompt = workStageFixturePrompt(item.preview.request.jsonBody);
    expect(prompt, contains(instructions.stage));
    for (final goal in instructions.chapters.entries) {
      expect(prompt.contains(goal.value), goal.key == item.chapter.number);
    }
  }
  await seed.run.execute(wave, disk.token, canDispatch: _allow);
  final first = await disk.tasks.read(seed.book, seed.id, disk.token.check);
  expect(first.completed, {1, 2});
  expect(first.browseThrough, 4);
  expect(first.usedCalls, 2);
  expect(
    first.usedCharacters,
    disk.calls.fold<int>(0, (n, item) => n + item.body.length),
  );
  final store = disk.services.books.store;
  final taskKey = BookWorkStageTasks.storageKey(seed.book, taskId: seed.id);
  final record = await store.read(taskKey);
  expect(record, isA<Map>());
  final manifest = jsonEncode(record);
  for (final excluded in [
    BookWorkContinuityFixture.rescuedBody,
    BookWorkStageFixture.drafts[1]!,
    BookWorkStageFixture.name,
    'https://work-stage-fixture.example',
    'isolated-fixture-key',
  ]) {
    expect(manifest, isNot(contains(excluded)));
  }
  expect(await disk.tasks.publicBookIds(), {seed.book.id});

  // Exercise the conversion from a book-wide list to single-task records.
  final legacyKey = BookWorkStageTasks.storageKey(seed.book);
  await store.db.transaction(() async {
    await store.writeBookValue(seed.book, legacyKey, [record]);
    await store.db.write('DELETE FROM app_meta WHERE key=?', [taskKey]);
  });
  await disk.restart();
  expect(
    (await disk.tasks.read(seed.book, seed.id, disk.token.check)).browseThrough,
    4,
  );
  final restored = await disk.reopen(seed.book, seed.chapter, seed.id);
  await restored.restore(disk.token);
  expect(restored.plan.scope.instructions.toJson(), instructions.toJson());
  expect(restored.usedCalls, 2);
  expect(restored.draft(1)?.text, BookWorkStageFixture.drafts[1]);
  final blocked = await restored.prepareNext(disk.token);
  expect(blocked.requests.single.chapter.number, 3);
  expect(restored.withinStageBudget(blocked), isFalse);
  await expectLater(
    restored.execute(blocked, disk.token, canDispatch: _allow),
    throwsFormatException,
  );
  expect(disk.calls.map((item) => item.chapter).toSet(), {1, 2});
  await restored.adjustBudget(
    const BookAssistantBudget(requests: 3),
    disk.token,
  );
  expect(await disk.services.books.store.read(legacyKey), 2);
  final next = await restored.prepareNext(disk.token);
  final prompt = workStageFixturePrompt(
    next.requests.single.preview.request.jsonBody,
  );
  expect(prompt, contains(BookWorkStageFixture.summaries[1]!));
  expect(prompt, contains(instructions.stage));
  expect(prompt, contains(instructions.chapters[3]!));
  expect(prompt, isNot(contains(instructions.chapters[2]!)));
  await restored.execute(next, disk.token, canDispatch: _allow);
  expect(disk.calls.map((item) => item.chapter).toSet(), {1, 2, 3});
  expect(disk.calls.length, 3);
  final completed = await disk.tasks.read(seed.book, seed.id, disk.token.check);
  expect(completed.completed, {1, 2, 3});
  expect(completed.usedCalls, 3);
  expect(completed.scope.budget.requests, 3);
}

Future<void> _reservedRetry() async {
  final inFlight = Completer<void>();
  final lateReply = Completer<void>();
  final disk = await _StageDisk.open((number, attempt) async {
    if (attempt == 1) {
      inFlight.complete();
      await lateReply.future;
    }
  });
  final seed = await disk.seed(requests: 2, single: true);
  final before = await seed.run.prepareNext(disk.token);
  final stopped = CancellationToken();
  final running = seed.run.execute(before, stopped, canDispatch: _allow);
  final check = expectLater(running, throwsA(isA<RequestCancelled>()));
  await inFlight.future.timeout(const Duration(seconds: 5));
  stopped.cancel();
  await check;
  lateReply.complete();
  final reserved = await disk.tasks.read(seed.book, seed.id, disk.token.check);
  expect(reserved.usedCalls, 1);
  expect(reserved.completed, isEmpty);
  await disk.restart();

  final reopened = await disk.reopen(seed.book, seed.chapter, seed.id);
  final retry = await reopened.prepareNext(disk.token);
  expect(
    retry.requests.single.preview.state,
    BookConfiguredRequestState.pending,
  );
  expect(
    retry.requests.single.preview.request.jsonBody,
    before.requests.single.preview.request.jsonBody,
  );
  expect(reopened.usedCalls, 1);
  expect(disk.calls, hasLength(1));
  await reopened.execute(retry, disk.token, canDispatch: _allow);
  expect(disk.calls, hasLength(2));
  expect(disk.calls.last.id, disk.calls.first.id);
  final complete = await disk.tasks.read(seed.book, seed.id, disk.token.check);
  expect(complete.usedCalls, 2);
  expect(complete.completed, {1});
}

Future<void> _reviewOldDraft() async {
  final disk = await _StageDisk.open();
  final seed = await disk.seed(
    requests: 3,
    instructions: BookWorkStageInstructions(
      stage: '阶段私密要求：让甲保留灯塔地图',
      chapters: {2: '仅本章查阅灯塔地图'},
    ),
  );
  await seed.run.execute(
    await seed.run.prepareNext(disk.token),
    disk.token,
    canDispatch: _allow,
  );
  final item = seed.run.plan.chapters[1];
  final versions = disk.variants(seed.book, item.chapter);
  const replacement = '另一条分支进度中的正文😊。';
  final newer = await versions.adoptWorkDraft(
    branchId: seed.run.plan.branch.id,
    edition: seed.run.plan.head,
    anchor: item.anchor,
    draft: replacement,
    token: disk.token,
  );
  await disk.restart();
  final stale = await disk.reopen(seed.book, seed.chapter, seed.id);
  await stale.restore(disk.token);
  expect(stale.historical, isTrue);
  expect(stale.complete, isFalse);
  final oldChapter = stale.plan.chapters[1];
  expect(
    (await stale.compare(oldChapter, disk.token)).draft,
    BookWorkStageFixture.drafts[2],
  );
  expect(await stale.compareLatest(oldChapter, disk.token), replacement);
  await expectLater(stale.prepareNext(disk.token), throwsFormatException);
  await expectLater(stale.adopt({1}, disk.token), throwsFormatException);
  final prior = await disk.tasks.read(seed.book, seed.id, disk.token.check);
  final current = await openBookWorkStageTask(
    disk.variants(seed.book, seed.chapter),
    prior,
    limits: disk.assistant.budget,
    check: (_) {},
    token: disk.token,
    current: true,
  );
  expect(current.id, isNot(stale.plan.id));
  expect(current.chapters[1].anchor.quote, replacement);
  expect(current.historical, isFalse);

  final fork = await stale.adopt({1, 2}, disk.token, forkName: '核对后另存阶段稿');
  expect(fork.fork?.revision, prior.head);
  final after = await disk.tasks.read(seed.book, seed.id, disk.token.check);
  expect(after.adopted, (branch: fork.id, revision: fork.head!));
  final heads = await disk
      .variants(seed.book, seed.chapter)
      .workBranches(disk.token);
  expect(heads, contains(newer));
  expect(heads, contains(fork));
  expect(disk.calls, hasLength(2));
  await _checkPrivateStage(disk, seed.book, seed.id);
}

Future<void> _saveReplyAcrossHeadChange() async {
  final started = Completer<void>();
  final release = Completer<void>();
  final disk = await _StageDisk.open((_, _) async {
    started.complete();
    await release.future;
  });
  final seed = await disk.seed(requests: 1, single: true);
  final wave = await seed.run.prepareNext(disk.token);
  final running = seed.run.execute(wave, disk.token, canDispatch: _allow);
  await started.future.timeout(const Duration(seconds: 5));
  final variants = disk.variants(seed.book, seed.chapter);
  const latest = '请求发出后，读者重新写了这一章。';
  final advanced = await variants.adoptWorkDraft(
    branchId: seed.run.plan.branch.id,
    edition: seed.run.plan.head,
    anchor: seed.run.plan.chapters.single.anchor,
    draft: latest,
    token: disk.token,
  );
  release.complete();
  await running;
  expect(seed.run.sourceUpdated, isTrue);
  expect(seed.run.canAdopt({1}), isFalse);
  expect(
    (await disk.tasks.read(seed.book, seed.id, disk.token.check)).completed,
    {1},
  );
  await disk.restart();
  final reopened = await disk.reopen(seed.book, seed.chapter, seed.id);
  await reopened.restore(disk.token);
  final chapter = reopened.plan.chapters.single;
  expect(reopened.historical, isTrue);
  expect(
    (await reopened.compare(chapter, disk.token)).draft,
    BookWorkStageFixture.drafts[1],
  );
  expect(await reopened.compareLatest(chapter, disk.token), latest);
  expect(
    await disk.variants(seed.book, seed.chapter).workBranches(disk.token),
    [advanced],
  );
  expect(disk.calls, hasLength(1));
}

Future<void> _checkPrivateStage(
  _StageDisk disk,
  Book book,
  String task, {
  Set<int> completed = const {1, 2},
}) async {
  final store = disk.services.books.store;
  final key = BookWorkStageTasks.storageKey(book, taskId: task);
  final stored = await disk.tasks.read(book, task, disk.token.check);
  final instructions = stored.scope.instructions;
  final exactInstructions = [
    if (instructions.stage.isNotEmpty) instructions.stage,
    ...instructions.chapters.values,
  ];
  expect(key, isNot(contains(task)));
  final backup = await BackupService(disk.services.db).export();
  for (final excluded in [
    key,
    task,
    BookWorkStageFixture.drafts[1]!,
    'isolated-fixture-key',
    ...exactInstructions,
  ]) {
    expect(backup, isNot(contains(excluded)));
  }
  const password = 'fixture-stage-vault';
  final index = BookWorkStageTasks.storageKey(book);
  final legacyIndex = await store.read(index);
  expect(legacyIndex, isNotNull);
  await store.vault.create(password);
  await store.moveToVault(book);
  expect(await store.read(key), isNull);
  expect(await disk.tasks.publicBookIds(), isEmpty);
  expect(
    await disk.services.db.rows('SELECT key FROM app_meta WHERE key GLOB ?', [
      'books_assistant:${book.id}:*',
    ]),
    isEmpty,
  );
  final record =
      (await disk.services.db.rows('SELECT value FROM app_meta WHERE key=?', [
            '${BookVault.dataPrefix}$key',
          ])).single['value']
          as String;
  expect(record, isNot(contains(task)));
  expect(record, isNot(contains(BookWorkStageFixture.drafts[1]!)));
  for (final text in exactInstructions) {
    expect(record, isNot(contains(text)));
  }
  await store.write(index, legacyIndex);
  store.vault.lock();
  expect(await disk.tasks.publicBookIds(), isEmpty);
  expect(await disk.tasks.list(book, disk.token.check), isEmpty);
  expect(await store.vault.unlock(password), isTrue);
  expect(await store.read(index), isNull);
  final unlocked = await disk.tasks.read(book, task, disk.token.check);
  expect(unlocked.completed, completed);
  expect(unlocked.scope.instructions.toJson(), instructions.toJson());
  await store.moveOutOfVault(book);
  expect(await disk.tasks.publicBookIds(), {book.id});
}

Future<bool> _allow() async => true;

typedef _Seed = ({
  Book book,
  BookChapter chapter,
  String id,
  BookWorkStageRun run,
});

final class _StageDisk {
  _StageDisk(this.root, this.replyGate);
  final Directory root;
  final Future<void> Function(int chapter, int attempt)? replyGate;
  final calls = <({int chapter, String id, String body})>[];
  final summaryOverrides = <int, String>{};
  final replyOverrides = <int, String>{};
  final token = CancellationToken();
  late AppServices services;
  late BookConfiguredAssistant assistant;
  BookWorkStageTasks get tasks => BookWorkStageTasks(services.books.store);

  static Future<_StageDisk> open([
    Future<void> Function(int, int)? replyGate,
  ]) async {
    final root = await Directory.systemTemp.createTemp(
      'zero-stage-task-sqlite-',
    );
    final fixture = _StageDisk(root, replyGate);
    await fixture._start();
    addTearDown(() async {
      await fixture.services.close();
      await root.delete(recursive: true);
    });
    return fixture;
  }

  Future<void> _start() async {
    assistant = BookConfiguredAssistant(
      completeLocally: (request, id, active) async {
        final number = workStageFixtureChapter(request.jsonBody);
        calls.add((chapter: number, id: id, body: request.jsonBody));
        await replyGate?.call(number, calls.length);
        active.check();
        return chatCompletionFixture(
          replyOverrides[number] ??
              BookWorkStageFixture.reply(
                number,
                summary: summaryOverrides[number],
              ),
        );
      },
    );
    services = AppServices.scoped(
      root,
      AppDatabase(File('${root.path}/stage.sqlite')),
      configuredBookAssistant: assistant,
    );
    await services.settings.load();
    await services.supervision.load();
  }

  Future<void> restart() async {
    await services.close();
    await _start();
  }

  BookChapterVariants variants(Book book, BookChapter chapter) =>
      BookChapterVariants(services.books, book, chapter);

  Future<_Seed> seed({
    required int requests,
    bool single = false,
    int? browseThrough,
    BookWorkStageInstructions instructions =
        const BookWorkStageInstructions.empty(),
  }) async {
    final fixture = await BookWorkStageFixture.seed(services);
    final target = await bindWorkStageFixture(services);
    await services.externalSharingPolicy.setConsent(target, true);
    final scope = single
        ? BookWorkStageScope(
            range: (first: 1, last: 1, factsFrom: 1),
            dependencies: const {},
            budget: BookAssistantBudget(requests: requests),
            instructions: instructions,
          )
        : BookWorkStageFixture.scope(
            requests: requests,
            instructions: instructions,
          );
    final plan = await fixture.plan(scope);
    final authorization = plan.authorization(plan.chapters.first);
    final binding = await authorization.inspect(ModelScene.rewrite);
    final record = await tasks.begin(
      plan,
      binding,
      () => authorization.checkAllowed(binding),
      browseThrough: browseThrough,
    );
    return (
      book: fixture.work.book,
      chapter: fixture.work.at(1),
      id: record.id,
      run: BookWorkStageRun(plan, binding, assistant, task: record),
    );
  }

  Future<BookWorkStageRun> reopen(
    Book book,
    BookChapter chapter,
    String id,
  ) async {
    final record = await tasks.read(book, id, token.check);
    final plan = await openBookWorkStageTask(
      variants(book, chapter),
      record,
      limits: assistant.budget,
      check: (_) {},
      token: token,
    );
    final binding = await plan
        .authorization(
          plan.chapters.first,
          readOnly: plan.historical || record.adopted != null,
        )
        .inspect(ModelScene.rewrite);
    return BookWorkStageRun(plan, binding, assistant, task: record);
  }
}
