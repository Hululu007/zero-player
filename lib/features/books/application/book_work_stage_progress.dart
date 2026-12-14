part of 'book_work_stage_run.dart';

extension BookWorkStageProgress on BookWorkStageRun {
  BookWorkStageTasks get _tasks => BookWorkStageTasks(plan.reading.books.store);

  Future<void> restore(CancellationToken token) async {
    _start(token);
    try {
      await _recoverProgress(token);
    } finally {
      _busy = false;
    }
  }

  Future<void> _recoverProgress(CancellationToken token) async {
    await _syncTask();
    final completed = _task?.completed ?? const <int>{};
    for (final chapter in plan.chapters) {
      if (!completed.contains(chapter.number) ||
          _drafts.containsKey(chapter.number)) {
        continue;
      }
      token.check();
      final item = await _preview(chapter, token, recorded: true);
      if (item.preview.state != BookConfiguredRequestState.saved) {
        throw const FormatException('此章的已保存稿件无法核对，请返回任务页');
      }
      final reply = await item.selection.execute(
        item.preview,
        token,
        canDispatch: () async => false,
      );
      token.check();
      checkAccess();
      _saveInMemory(item, reply);
    }
  }

  Future<void> _syncTask() async {
    final id = _task?.id;
    if (id == null) return;
    final task = await _tasks.read(plan.reading.book, id, checkAccess);
    _task = task;
    checkAccess();
    _usedCalls = task.usedCalls;
    _usedCharacters = task.usedCharacters;
  }

  ConfiguredWorkStageJournal? _journal(_StageRequest item) {
    final id = _task?.id;
    if (id == null) return null;
    final book = plan.reading.book;
    final number = item.chapter.number;
    return (
      reserve: (check) async {
        await _tasks.reserve(
          book,
          id,
          number,
          item.preview.request.characters,
          check,
        );
      },
      complete: (check) async {
        await _tasks.complete(book, id, number, check);
      },
    );
  }

  Future<void> _recordAdoption(
    BookWorkBranch branch,
    void Function() check,
  ) async {
    final id = _task?.id;
    if (id != null) await _tasks.adopt(plan.reading.book, id, branch, check);
  }

  Future<void> adjustBudget(
    BookAssistantBudget budget,
    CancellationToken token,
  ) async {
    _start(token);
    try {
      await _syncTask();
      final task = _task;
      if (task == null || readOnly) throw const FormatException('此任务的用量不可编辑');
      await _authorization.validateAllowed(binding);
      await plan.revalidate(plan.chapters.first);
      _task = await _tasks.adjustBudget(
        plan.reading.book,
        task.id,
        budget,
        modelBudget,
        () {
          token.check();
          checkAccess();
        },
      );
      _ready = null;
    } finally {
      _busy = false;
    }
  }

  Future<String?> compareLatest(
    BookWorkStageChapter item,
    CancellationToken token,
  ) async {
    if (!historical) return null;
    await _authorization.validateAllowed(binding);
    final source = await _variants(
      item,
    ).openWorkVersion(plan.branch.id, null, token);
    if (source.revision.id == plan.head) return null;
    final current = BookWorkReading.fromWork(
      variants: _variants(item),
      branch: source.branch,
      revision: source.revision,
      edition: source.edition,
    );
    final chapter = current.chapters
        .where((chapter) => chapter.id == item.chapter.id)
        .firstOrNull;
    if (chapter == null || !current.canOpen(chapter)) return null;
    final shown = await current.read(chapter, token);
    checkAccess();
    return shown.body;
  }
}
