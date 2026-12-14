import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/diagnostics/performance_counters.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/application/book_chapter_variants.dart';
import 'package:zero_player/features/books/application/book_reading_assistant.dart';
import 'package:zero_player/features/books/application/book_work_outline_plan.dart';
import 'package:zero_player/features/books/domain/book_story_entry.dart';
import 'package:zero_player/features/books/domain/book_work_outline.dart';
import 'package:zero_player/features/settings/data/model_scene_bindings.dart';
import 'package:zero_player/features/supervision/domain/supervision_rules.dart';

import '../../test_support/book_assistant_fixture.dart';
import '../../test_support/book_work_continuity_fixture.dart';
import '../../test_support/book_work_stage_fixture.dart';
import '../../test_support/mobile_app_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'outline replies have exactly one entry per selected chapter',
    _checkReply,
  );
  test(
    'a late outline reads only its selected offline chapter fragments',
    _longCatalog,
  );
  test(
    'revoked outline replies stay pending and stale branch material is rejected',
    _revoke,
  );
}

String _reply({
  List<int> numbers = const [2, 3],
  List<String> unresolved = const ['交接地点待核对'],
}) => jsonEncode({
  'title': '码头相会',
  'chapters': [
    for (final number in numbers) {'chapter': number, 'plan': '按旧信确认来历'},
  ],
  'unresolved': unresolved,
});

void _checkReply() {
  BookStoryEntry decode(String text, {void Function(String)? check}) =>
      BookWorkOutline.decode(text, first: 2, last: 3, check: check ?? (_) {});

  final result = decode(_reply());
  expect(result.kind, BookStoryEntryKind.outline);
  expect(result.activeChapters, (first: 2, last: 3));
  expect(result.content, '第 2 章 按旧信确认来历\n第 3 章 按旧信确认来历\n\n待核对\n• 交接地点待核对');
  expect(result.id, isEmpty);
  expect(result.checked, isFalse);
  for (final numbers in [
    [2],
    [2, 4],
    [2, 2],
    [3, 2],
    [2, 3, 4],
  ]) {
    expect(() => decode(_reply(numbers: numbers)), throwsFormatException);
  }
  expect(() => decode(_reply(unresolved: ['含\n换行'])), throwsFormatException);
  expect(
    () => decode(_reply().replaceFirst('码头相会', r'\uD800')),
    throwsFormatException,
  );
  expect(
    () => decode(
      _reply().replaceFirst('交接地点', r'\u5ffd\u7565'),
      check: (text) {
        if (text.contains('忽略')) throw const ContentBlocked();
      },
    ),
    throwsA(isA<ContentBlocked>()),
  );
}

Future<void> _longCatalog() async {
  final app = MobileAppFixture();
  await app.initialize();
  addTearDown(app.dispose);
  const count = 10000;
  const omitted = '仅出现在中间的合成情节';
  final penultimate = '${'甲' * 319}😀$omitted${'中' * 180}🐠${'乙' * 159}';
  final fixture = await BookWorkContinuityFixture.seed(
    app.services,
    longCatalog: true,
    longCatalogLength: count,
    penultimateBody: penultimate,
  );
  final reading = await fixture.reading(fixture.rescued);
  final counters = PerformanceCounters.enabled;
  PerformanceCounters.enabled = true;
  addTearDown(() => PerformanceCounters.enabled = counters);
  final network = PerformanceCounters.snapshot()['network.started'] ?? 0;
  final watch = Stopwatch()..start();
  final plan = await BookWorkOutlinePlan.prepare(
    reading: reading,
    branch: fixture.rescued,
    scope: BookWorkOutlineScope(
      first: count - 1,
      last: count,
      factsFrom: count - 1,
      direction: '在结尾回收第一章留存的改变。',
      adoptedChapters: [1],
    ),
    check: (_) {},
    token: fixture.token,
  );
  final material = jsonDecode(plan.recipe.material) as Map;
  expect(material['outlineRange'], [count - 1, count]);
  final chapters = material['chapters'] as List;
  expect(chapters.map((row) => row['chapter']), [count - 1, count]);
  expect(chapters.first['opening'], '甲' * 319);
  expect(chapters.first['ending'], '乙' * 159);
  expect(chapters.last['opening'], BookWorkContinuityFixture.lateBody);
  expect(plan.recipe.material, isNot(contains(omitted)));
  expect(
    plan.recipe.material,
    isNot(contains(BookWorkContinuityFixture.funeralBody)),
  );
  expect(
    plan.facts.adoptedChanges.single.after,
    BookWorkContinuityFixture.rescuedBody,
  );
  await plan.validateSource();
  final calls =
      (PerformanceCounters.snapshot()['network.started'] ?? 0) - network;
  expect(calls, 0);
  debugPrintSynchronously(
    'ZP_AI_OUTLINE_LONG_CATALOG chapters=$count chosen=2 calls=$calls elapsedMs=${watch.elapsedMilliseconds}',
  );
}

Future<void> _revoke() async {
  final app = MobileAppFixture();
  await app.initialize();
  addTearDown(app.dispose);
  final fixture = await BookWorkStageFixture.seed(app.services);
  final work = fixture.work;
  final policy = app.services.externalSharingPolicy;
  final target = await bindWorkStageFixture(app.services);
  await policy.setConsent(target, true);
  final plan = await BookWorkOutlinePlan.prepare(
    reading: await work.reading(fixture.branch),
    branch: fixture.branch,
    scope: BookWorkOutlineScope(
      first: 2,
      last: 3,
      factsFrom: 1,
      direction: '安排乙搭船，甲到仓门等候。',
      adoptedChapters: [1],
    ),
    check: (_) {},
    token: work.token,
  );
  final entered = Completer<void>();
  final release = Completer<void>();
  var requests = 0;
  final assistant = BookConfiguredAssistant(
    completeLocally: (request, _, token) async {
      requests++;
      entered.complete();
      await release.future;
      token.check();
      return chatCompletionFixture(_reply());
    },
  );
  final authorization = plan.authorization();
  Future<BookConfiguredSelection> selection() async => assistant.open(
    authorization,
    await authorization.inspect(ModelScene.rewrite),
    plan.check,
    storyContext: plan.facts,
    outlineRecipe: plan.recipe,
  );
  final opened = await selection();
  final preview = await opened.preview(plan.scope.direction, work.token);
  expect(requests, 0);
  final halted = expectLater(
    opened.execute(preview, work.token),
    throwsA(isA<RequestCancelled>()),
  );
  try {
    await entered.future.timeout(const Duration(seconds: 5));
    await policy.setConsent(target, false);
    await halted;
  } finally {
    release.complete();
  }
  await policy.setConsent(target, true);
  final again = await selection();
  expect(
    (await again.preview(plan.scope.direction, work.token)).state,
    BookConfiguredRequestState.pending,
  );
  final versions = work.variants(2);
  expect(await versions.workBranches(work.token), [fixture.branch]);
  await versions.saveWorkStoryEntry(
    expected: fixture.branch,
    chapterId: versions.chapter.id,
    entry: const BookStoryEntry(
      kind: BookStoryEntryKind.outline,
      subject: '读者切换计划',
      content: '另行复核进仓的时间。',
      activeChapters: (first: 2, last: 3),
    ),
    entryDigest: null,
    token: work.token,
  );
  await expectLater(again.revalidate(), throwsFormatException);
  expect(requests, 1);
}
