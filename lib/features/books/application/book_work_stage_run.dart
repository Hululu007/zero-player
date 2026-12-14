import '../../settings/domain/book_parallelism.dart';
import 'dart:convert';

import '../../../core/network/cancellation_token.dart';
import '../domain/book_assistant.dart';
import '../domain/book_story_entry.dart';
import '../domain/book_text_version.dart';
import '../domain/book_work_stage_checkpoint.dart';
import '../domain/book_work_stage_draft.dart';
import 'book_chapter_variants.dart';
import 'book_model_authorization.dart';
import 'book_reading_assistant.dart';
import 'book_work_reading.dart';
import 'book_work_stage.dart';
import 'book_work_stage_tasks.dart';

part 'book_work_stage_review.dart';
part 'book_work_stage_progress.dart';
part 'book_work_stage_redo.dart';

typedef _StageRequest = ({
  BookWorkStageChapter chapter,
  BookConfiguredSelection selection,
  BookConfiguredRequestPreview preview,
});

final class BookWorkStageWave {
  BookWorkStageWave._(List<_StageRequest> requests)
    : _items = List.unmodifiable(requests);

  final List<_StageRequest> _items;

  Iterable<
    ({BookWorkStageChapter chapter, BookConfiguredRequestPreview preview})
  >
  get requests sync* {
    for (final item in _items) {
      yield (chapter: item.chapter, preview: item.preview);
    }
  }

  int get calls => _items.fold(0, (sum, item) => sum + item.preview.requests);
  int get characters => _items.fold(
    0,
    (sum, item) =>
        sum + item.preview.requests * item.preview.request.characters,
  );

  bool get withinDailyBudget {
    if (calls == 0) return true;
    return _items.every((item) {
      final usage = item.preview.usage;
      return usage.requests + calls <= usage.budget.requests &&
          usage.characters + characters <= usage.budget.characters &&
          (item.preview.requests == 0 || item.selection.canExecute);
    });
  }
}

/// Prepares exact requests by dependency order. Completed requests are retrieved
/// using the existing durable, scoped assistant cache.
final class BookWorkStageRun {
  BookWorkStageRun(
    this.plan,
    this.binding,
    this._assistant, {
    BookWorkStageTask? task,
  }) : _task = task {
    _usedCalls = task?.usedCalls ?? 0;
    _usedCharacters = task?.usedCharacters ?? 0;
  }

  final BookWorkStagePlan plan;
  final BookModelPreflight binding;
  final BookConfiguredAssistant _assistant;
  final _drafts = <int, BookWorkStageDraft>{};
  late final _authorization = plan.authorization(
    plan.chapters.first,
    readOnly: true,
  );
  BookWorkStageTask? _task;
  BookWorkStageWave? _ready;
  bool _busy = false;
  bool _sourceUpdated = false;
  int _usedCalls = 0;
  int _usedCharacters = 0;

  int get usedCalls => _usedCalls;
  int get usedCharacters => _usedCharacters;
  bool get complete => _drafts.length == plan.chapters.length;
  bool get historical => plan.historical;
  bool get adopted => _task?.adopted != null;
  bool get sourceUpdated => _sourceUpdated;
  bool get readOnly => historical || adopted || sourceUpdated;
  bool get hasDrafts => _drafts.isNotEmpty;
  bool get canAdjustBudget => _task != null && !readOnly;
  BookAssistantBudget get stageBudget =>
      _task?.scope.budget ?? plan.scope.budget;
  BookAssistantBudget get modelBudget => _assistant.budget;

  BookWorkStageDraft? draft(int number) {
    checkAccess();
    return _drafts[number];
  }

  void checkAccess() {
    _authorization.checkAllowed(binding);
    if (_task case final task?
        when task.planId != plan.id ||
            task.provider != binding.binding?.choice.signature) {
      throw const FormatException('原阶段模型或材料已变化');
    }
    for (final item in plan.chapters) {
      plan.check(item, item.anchor.quote);
    }
  }

  Future<void> watchAccess() => _authorization.validateBinding(binding);

  bool withinStageBudget(BookWorkStageWave wave) =>
      usedCalls + wave.calls <= stageBudget.requests &&
      usedCharacters + wave.characters <= stageBudget.characters;

  Future<BookWorkStageWave> prepareNext(CancellationToken token) async {
    _start(token);
    _ready = null;
    try {
      await _recoverProgress(token);
      _checkRunnable();
      final available = plan.chapters.where(
        (item) =>
            !_drafts.containsKey(item.number) &&
            plan.scope.predecessors(item.number).every(_drafts.containsKey),
      );
      final requests = [
        for (final item in available.take(
          plan.reading.books.parallelism[BookPool.writing],
        ))
          await _preview(item, token),
      ];
      if (requests.isEmpty) throw const FormatException('阶段范围中的章节均已生成');
      token.check();
      checkAccess();
      return _ready = BookWorkStageWave._(requests);
    } finally {
      _busy = false;
    }
  }

  Future<_StageRequest> _preview(
    BookWorkStageChapter item,
    CancellationToken token, {
    bool recorded = false,
    String? redoFrom,
  }) async {
    if (!recorded) await plan.revalidate(item);
    final range = plan.scope.range;
    final requirements = plan.scope.instructions.forChapter(item.number);
    final input = jsonEncode({
      'outline': {
        'name': plan.outline.entry.subject,
        'text': plan.outline.entry.content,
      },
      'stage': [range.first, range.last],
      'chapter': item.number,
      'title': item.chapter.title,
      if (plan.scope.targets.isNotEmpty) 'selectedChapters': plan.scope.targets,
      if (requirements.isNotEmpty) 'readerInstructions': requirements,
      'dependencies': [
        for (final prior in plan.scope.predecessors(item.number))
          {'chapter': prior, 'summary': _drafts[prior]!.summary},
      ],
    });
    plan.check(item, input);
    final origin = redoFrom ?? _task?.redoFrom;
    final recipeId = origin == null
        ? plan.id
        : versionTextDigest(jsonEncode([plan.id, 'redo', origin]));
    final selection = _assistant.open(
      plan.authorization(item, readOnly: true),
      binding,
      (text) => plan.check(item, text),
      storyContext: item.facts,
      stageRecipe: (planId: recipeId, material: input, template: plan.template),
    );
    final request = requirements.isEmpty
        ? '按已核对的阶段材料生成本章完整替换稿。'
        : '按已核对的提纲、锁定设定、前稿摘要及读者的写作要求生成本章完整替换稿。';
    final preview = await selection.preview(request, token);
    return (chapter: item, selection: selection, preview: preview);
  }

  Future<void> execute(
    BookWorkStageWave wave,
    CancellationToken token, {
    required Future<bool> Function() canDispatch,
  }) async {
    _start(token);
    try {
      await _syncTask();
      _checkRunnable();
      if (!identical(_ready, wave)) {
        throw const FormatException('请重新核对当前批次的实际请求');
      }
      if (!withinStageBudget(wave) || !wave.withinDailyBudget) {
        throw const FormatException('本批请求超出已确认的阶段或今日上限');
      }
      _ready = null;
      await Future.wait([
        for (final item in wave._items) _generate(item, token, canDispatch),
      ]);
      _sourceUpdated = !await plan.hasEditableHead(token);
    } finally {
      _busy = false;
    }
  }

  Future<void> _generate(
    _StageRequest item,
    CancellationToken token,
    Future<bool> Function() canDispatch,
  ) async {
    final reply = await item.selection.execute(
      item.preview,
      token,
      canDispatch: () async {
        if (!await canDispatch()) return false;
        // A request starts from the current head. Its response can still be
        // saved against the approved edition if the branch advances.
        await plan.revalidate(item.chapter);
        token.check();
        return true;
      },
      onRequestReserved: () {
        _usedCalls++;
        _usedCharacters += item.preview.request.characters;
      },
      stageJournal: _journal(item),
    );
    token.check();
    checkAccess();
    _saveInMemory(item, reply);
  }

  void _saveInMemory(_StageRequest item, BookConfiguredReply reply) {
    _drafts[item.chapter.number] = BookWorkStageDraft.decode(
      reply.result.text,
      item.chapter.anchor,
      (text) => plan.check(item.chapter, text),
    );
  }

  List<BookWorkStageIssue> review(Set<int> numbers) {
    checkAccess();
    return _stageIssues(plan, _drafts, numbers);
  }

  String adoptionSummary(Set<int> numbers) {
    checkAccess();
    final chapters = plan.chapters
        .where(
          (item) =>
              numbers.contains(item.number) && _drafts.containsKey(item.number),
        )
        .toList();
    if (chapters.isEmpty) throw const FormatException('请先选择已生成的章节');
    final perChapter =
        BookWorkStageCheckpoint.maxSummaryLength ~/ chapters.length - 20;
    return [
      for (final item in chapters)
        '第 ${item.number} 章 · ${_stageSummaryExcerpt(_drafts[item.number]!.summary, perChapter)}',
    ].join('\n');
  }

  bool canAdopt(Set<int> numbers) =>
      !adopted &&
      !sourceUpdated &&
      (complete || historical) &&
      numbers.isNotEmpty &&
      numbers.every(
        (number) =>
            _drafts.containsKey(number) &&
            plan.scope.predecessors(number).every(numbers.contains),
      );

  Future<BookWorkDraftReview> compare(
    BookWorkStageChapter item,
    CancellationToken token,
  ) async {
    final draft = _drafts[item.number];
    checkAccess();
    if (draft == null) throw const FormatException('本章阶段稿尚未生成');
    await _authorization.validateAllowed(binding);
    if (readOnly) {
      await plan.verifyPinned(item);
    } else {
      await plan.revalidate(item);
    }
    return _variants(item).reviewWorkDraft(
      branchId: plan.branch.id,
      edition: plan.head,
      anchor: item.anchor,
      draft: draft.text,
      token: token,
    );
  }

  Future<BookWorkBranch> adopt(
    Set<int> numbers,
    CancellationToken token, {
    String? forkName,
    String? stageSummary,
  }) async {
    _start(token);
    try {
      await _syncTask();
      if (!canAdopt(numbers) || historical != (forkName != null)) {
        throw const FormatException('请勾选本次采用的章节及其全部依赖章节');
      }
      final chapters = plan.chapters
          .where((item) => numbers.contains(item.number))
          .toList(growable: false);
      final issues = review(numbers);
      final checkpoint = (
        title: plan.outline.entry.subject,
        summary: stageSummary?.trim() ?? adoptionSummary(numbers),
        pending: issues.length,
      );
      return await _variants(plan.chapters.first).adoptWorkStage(
        expected: plan.branch,
        chapters: [
          for (final item in chapters)
            (
              chapter: item.chapter,
              anchor: item.anchor,
              draft: _drafts[item.number]!.text,
              summary: _drafts[item.number]!.summary,
              pendingChecks: _stageCheckpoint(plan, item, issues),
            ),
        ],
        token: token,
        sourceEdition: plan.head,
        forkName: forkName,
        review: checkpoint,
        inputs: _adoptedStageInputs(chapters),
        links: _adoptedStageLinks(chapters),
        onAdopted: _recordAdoption,
        revalidate: () async {
          await _authorization.validateAllowed(binding);
          for (final item in chapters) {
            token.check();
            if (forkName == null) {
              await plan.revalidate(item);
            } else {
              await plan.verifyPinned(item);
            }
            final draft = _drafts[item.number]!;
            plan.check(item, draft.text);
            plan.check(item, draft.summary);
            plan.check(item, checkpoint.summary);
          }
        },
      );
    } finally {
      _busy = false;
    }
  }

  BookWorkStageInputs? _adoptedStageInputs(
    Iterable<BookWorkStageChapter> chapters,
  ) {
    final stage = plan.scope.previousStage;
    final earlier = {
      for (final item in chapters) ...[
        ?item.facts.previousAdoption,
        ...item.facts.adoptedChanges.where(
          (change) => plan.scope.adoptedChapters.contains(change.number),
        ),
      ],
    };
    final facts = <BookWorkStageFactKey, BookWorkStageFactUse>{};
    for (final (index, item) in chapters.indexed) {
      for (final fact in item.facts.facts) {
        final note = fact.note;
        final key = (chapter: note.chapter.id, id: note.entry.id);
        final used = facts[key];
        facts[key] = (
          chapter: key.chapter,
          id: key.id,
          digest: used?.digest ?? note.entry.digest,
          targetMask: (used?.targetMask ?? 0) | (1 << index),
        );
      }
    }
    if (stage == null && earlier.isEmpty && facts.isEmpty) return null;
    return (
      stage: stage,
      chapters: [
        for (final change in earlier)
          (
            chapter: plan.reading.chapters[change.number - 1].id,
            revision: change.revision,
          ),
      ],
      facts: facts.values.toList(growable: false),
    );
  }

  BookWorkStageLinks? _adoptedStageLinks(List<BookWorkStageChapter> chapters) {
    final chapterIndexes = {
      for (final (index, item) in chapters.indexed) item.number: index,
    };
    final scoped = <BookWorkStageMember, int>{};
    for (final (index, item) in chapters.indexed) {
      final retained = plan.scope.retainedDependencies[item.number];
      if (retained == null) continue;
      for (final source in item.facts.adoptedChanges) {
        if (!retained.contains(source.number)) continue;
        final member = (
          chapter: plan.reading.chapters[source.number - 1].id,
          revision: source.revision,
        );
        scoped.update(
          member,
          (mask) => mask | (1 << index),
          ifAbsent: () => 1 << index,
        );
      }
    }
    final links = BookWorkStageLinks(
      predecessors: [
        for (final item in chapters)
          plan.scope
              .predecessors(item.number)
              .fold<int>(
                0,
                (mask, source) => mask | (1 << chapterIndexes[source]!),
              ),
      ],
      chapters: [
        for (final item in scoped.entries)
          (member: item.key, targetMask: item.value),
      ],
      repairs: plan.scope.repairOf,
    );
    return links.isEmpty ? null : links;
  }

  BookChapterVariants _variants(BookWorkStageChapter item) =>
      BookChapterVariants(
        plan.reading.books,
        plan.reading.book,
        item.chapter,
        stillAllowed: () {
          checkAccess();
          return true;
        },
      );

  void _start(CancellationToken token) {
    token.check();
    checkAccess();
    if (_busy) throw const FormatException('阶段任务正在运行');
    _busy = true;
  }

  void _checkRunnable() {
    if (readOnly) throw const FormatException('此阶段任务仅供回查');
  }
}
