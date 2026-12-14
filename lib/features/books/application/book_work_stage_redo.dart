part of 'book_work_stage_run.dart';

typedef _StageCarry = ({_StageRequest original, _StageRequest current});

/// Reviews a retained stage against the current branch before creating a task.
final class BookWorkStageRedo {
  BookWorkStageRedo._(
    this._original,
    this._current,
    this._source,
    Map<int, List<String>> reasons,
    this._carried,
  ) : reasons = Map.unmodifiable(reasons);

  final BookWorkStageRun _original, _current;
  final BookWorkStageTask _source;
  final List<_StageCarry> _carried;
  final Map<int, List<String>> reasons;
  int get reused => _carried.length;
  int get affected => reasons.length - reused;
  BookAssistantBudget get budget => _current.stageBudget;

  static Future<BookWorkStageRedo> prepare(
    BookWorkStageRun original,
    BookWorkStagePlan current,
    CancellationToken token,
  ) async {
    await original.restore(token);
    final source = original._task;
    final previous = original.plan;
    if (source == null ||
        !original.historical ||
        current.historical ||
        previous.head == current.head ||
        previous.branch.id != current.branch.id ||
        previous.reading.book.id != current.reading.book.id ||
        previous.outline.entry.id != current.outline.entry.id ||
        !identical(
          previous.reading.books.store.db,
          current.reading.books.store.db,
        ) ||
        jsonEncode(previous.scope.toJson()) !=
            jsonEncode(current.scope.toJson())) {
      throw const FormatException('请从同一分支的旧任务核对当前阶段');
    }

    final next = BookWorkStageRun(
      current,
      original.binding,
      original._assistant,
    );
    final reasons = <int, List<String>>{};
    final carried = <_StageCarry>[];
    for (final (index, item) in current.chapters.indexed) {
      token.check();
      final old = previous.chapters[index];
      final draft = original._drafts[old.number];
      final changedDependencies = current.scope
          .predecessors(item.number)
          .where((number) => reasons[number]!.isNotEmpty)
          .toList();
      final changes = [
        if (old.anchor.displayVersion != item.anchor.displayVersion ||
            old.chapter.title != item.chapter.title)
          '章名或正文已变化',
        if (_stageFactsDigest(old) != _stageFactsDigest(item)) '所用设定或依据已变化',
        if (previous.outline.entry.digest != current.outline.entry.digest)
          '提纲已变化',
        if (previous.template?.id != current.template?.id) '提示词模板已变化',
        if (draft == null) '原任务尚无已保存稿',
        if (changedDependencies.isNotEmpty)
          '所依赖的第 ${changedDependencies.join('、')} 章需要重做',
      ];
      if (changes.isEmpty && draft != null) {
        final saved = await original._preview(old, token, recorded: true);
        if (saved.preview.state != BookConfiguredRequestState.saved) {
          throw const FormatException('已保存的阶段稿件不可用');
        }
        final target = await next._preview(item, token, redoFrom: source.id);
        if (saved.preview.request.endpoint == target.preview.request.endpoint &&
            saved.preview.request.jsonBody == target.preview.request.jsonBody) {
          next._drafts[item.number] = draft;
          carried.add((original: saved, current: target));
        } else {
          changes.add('实际请求材料已变化');
        }
      }
      reasons[item.number] = List.unmodifiable(changes);
    }
    final review = BookWorkStageRedo._(
      original,
      next,
      source,
      reasons,
      carried,
    );
    await review._validateCurrent(token);
    return review;
  }

  void checkAccess() {
    _original.checkAccess();
    _current.checkAccess();
  }

  Future<void> _validateCurrent(CancellationToken token) async {
    token.check();
    checkAccess();
    await _current.watchAccess();
    if (!await _current.plan.hasEditableHead(token)) {
      throw const FormatException('分支版本已变化，请重新核对阶段稿');
    }
    token.check();
    checkAccess();
  }

  Future<BookWorkStageRun> start(CancellationToken token) async {
    final plan = _current.plan;
    final book = plan.reading.book;
    final db = plan.reading.books.store.db;
    final tasks = _current._tasks;
    void require() {
      token.check();
      checkAccess();
    }

    final task = await db.transaction(() async {
      await _validateCurrent(token);
      db.beforeCommit(require);
      final latest = await tasks.read(book, _source.id, require);
      if (latest.adopted != _source.adopted ||
          latest.completed.length != _source.completed.length ||
          !latest.completed.containsAll(_source.completed)) {
        throw const FormatException('原任务的进度已变化，请重新核对');
      }
      var task = await tasks.begin(
        plan,
        _current.binding,
        require,
        redoFrom: _source.id,
        browseThrough: _source.browseThrough,
      );
      for (final item in _carried) {
        await item.current.selection.carryStageReply(
          item.original.preview,
          item.current.preview,
          token,
        );
        task = await tasks.complete(
          book,
          task.id,
          item.current.chapter.number,
          require,
        );
      }
      return task;
    });
    return BookWorkStageRun(
      plan,
      _current.binding,
      _current._assistant,
      task: task,
    );
  }
}

String _stageFactsDigest(BookWorkStageChapter chapter) => versionTextDigest(
  jsonEncode([
    chapter.facts.digest,
    for (final item in chapter.facts.facts)
      [item.note.chapter.id, item.note.entry.digest, item.historical],
  ]),
);
