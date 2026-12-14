import 'dart:convert';

import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/features/books/application/book_chapter_variants.dart';
import 'package:zero_player/features/books/application/book_work_stage.dart';
import 'package:zero_player/features/books/domain/book_assistant.dart';
import 'package:zero_player/features/books/domain/book_story_entry.dart';
import 'package:zero_player/features/books/domain/book_work_stage_instructions.dart';
import 'package:zero_player/features/settings/data/model_scene_bindings.dart';
import 'package:zero_player/features/settings/data/model_service_store.dart';
import 'package:zero_player/features/supervision/application/external_sharing_policy.dart';

import 'book_work_continuity_fixture.dart';

final class BookWorkStageFixture {
  const BookWorkStageFixture(this.work, this.branch, this.outline);

  final BookWorkContinuityFixture work;
  final BookWorkBranch branch;
  final BookWorkStoryNote outline;

  static const name = '印信转运阶段';
  static const locked = '由乙保管';
  static const summaries = {1: '甲带着铜钥匙踏上码头', 2: '乙在岸边看见一名陌生人', 3: '两条支线汇合于旧仓'};
  static const drafts = {
    1: '甲带着铜钥匙😊踏上码头。',
    2: '乙以为铜钥匙已到陌生人手里。',
    3: '甲与乙在旧仓会合并移交印信。',
  };
  static const unresolved = '具体交接时点待核实';

  static String reply(int number, {String? summary}) => jsonEncode({
    'text': drafts[number],
    'summary': summary ?? summaries[number],
    'facts': [
      if (number < 3)
        {
          'subject': '铜钥匙',
          'property': '归属',
          'content': number == 1 ? '由甲持有' : '由陌生人持有',
          'perspective': number == 1 ? '' : '乙',
          'quote': drafts[number],
          'occurrence': 1,
        },
    ],
    'unresolved': number == 3 ? [unresolved] : const <String>[],
  });

  static Future<BookWorkStageFixture> seed(AppServices services) async {
    final work = await BookWorkContinuityFixture.seed(services);
    final scope = work.variants(1);
    final withFact = await scope.saveWorkStoryEntry(
      expected: work.rescued,
      chapterId: scope.chapter.id,
      entry: const BookStoryEntry(
        kind: BookStoryEntryKind.fact,
        subject: '铜钥匙',
        property: '归属',
        content: locked,
        checked: true,
        activeChapters: (first: 1, last: null),
      ),
      entryDigest: null,
      token: work.token,
    );
    final fact = (await _firstChapterNotes(
      work,
      withFact,
    )).singleWhere((item) => item.entry.content == locked);
    final withLock = await scope.lockWorkStoryEntry(
      expected: withFact,
      chapterId: scope.chapter.id,
      id: fact.entry.id,
      entryDigest: fact.entry.digest,
      locked: true,
      token: work.token,
    );
    final branch = await scope.saveWorkStoryEntry(
      expected: withLock,
      chapterId: scope.chapter.id,
      entry: const BookStoryEntry(
        kind: BookStoryEntryKind.outline,
        subject: name,
        content: '前两章分别写甲和乙，第三章在旧仓会合。',
        activeChapters: (first: 1, last: 4),
      ),
      entryDigest: null,
      token: work.token,
    );
    final note = (await _firstChapterNotes(
      work,
      branch,
    )).singleWhere((item) => item.entry.subject == name);
    return BookWorkStageFixture(work, branch, note);
  }

  static Future<List<BookWorkStoryNote>> _firstChapterNotes(
    BookWorkContinuityFixture work,
    BookWorkBranch branch,
  ) async =>
      (await (await work.reading(branch)).storyIndex(1, 1, work.token)).notes;

  static BookWorkStageScope scope({
    int requests = 3,
    int characters = 48000,
    BookWorkStageInstructions instructions =
        const BookWorkStageInstructions.empty(),
    Map<int, Set<int>> dependencies = const {
      3: {1, 2},
    },
  }) => BookWorkStageScope(
    range: (first: 1, last: 3, factsFrom: 1),
    dependencies: dependencies,
    budget: BookAssistantBudget(requests: requests, characters: characters),
    instructions: instructions,
  );

  Future<BookWorkStagePlan> plan(
    BookWorkStageScope scope, {
    void Function(String)? check,
  }) async => BookWorkStagePlan.prepare(
    reading: await work.reading(branch),
    branch: branch,
    outline: outline,
    scope: scope,
    limits: const BookAssistantBudget(),
    checkScope: check ?? (_) {},
    token: work.token,
  );
}

Future<ExternalSharingTarget> bindWorkStageFixture(AppServices services) async {
  final endpoint = Uri.parse('https://work-stage-fixture.example/v1');
  await services.modelServices.save(
    label: '阶段稿验收模型',
    protocol: ModelServiceProtocol.openAiCompatible,
    endpoint: endpoint,
    model: 'stage-fixture',
    secret: 'isolated-fixture-key',
  );
  final service = (await services.modelServices.list()).single;
  final bindings = ModelSceneBindings(services.modelServices);
  await bindings.assign(
    scene: ModelScene.rewrite,
    mode: ModelBindingMode.service,
    previous: await bindings.load(() {}),
    service: service,
    check: () {},
  );
  return ExternalSharingTarget(
    endpoint: endpoint,
    serviceId: service.id,
    purpose: ExternalSharingPurpose.rewrite,
  );
}

String workStageFixturePrompt(String body) {
  final decoded = jsonDecode(body) as Map;
  return ((decoded['messages'] as List).last as Map)['content'] as String;
}

int workStageFixtureChapter(String body) => int.parse(
  RegExp(
    r'"stage":\[\d+,\d+\],"chapter":(\d+)',
  ).firstMatch(workStageFixturePrompt(body))!.group(1)!,
);
