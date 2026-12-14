part of 'book_chapter_version_dialog.dart';

Future<BookWorkBranch?> showBookWorkStageRun(
  BuildContext context, {
  required BookWorkStageRun run,
  required CancellationToken lifetime,
  required Listenable changes,
  required Future<bool> Function() canDispatch,
  ValueChanged<BookWorkStageRun>? reprepare,
}) {
  bool allowed() {
    try {
      lifetime.check();
      run.checkAccess();
      return true;
    } on Exception {
      return false;
    }
  }

  return showDialog<BookWorkBranch>(
    context: context,
    builder: (_) => _versionAccess(
      allowed,
      changes,
      _StageRunDialog(run, lifetime, changes, allowed, canDispatch, reprepare),
    ),
  );
}

final class _StageRunDialog extends StatefulWidget {
  const _StageRunDialog(
    this.run,
    this.lifetime,
    this.changes,
    this.allowed,
    this.canDispatch,
    this.reprepare,
  );

  final BookWorkStageRun run;
  final CancellationToken lifetime;
  final Listenable changes;
  final bool Function() allowed;
  final Future<bool> Function() canDispatch;
  final ValueChanged<BookWorkStageRun>? reprepare;

  @override
  State<_StageRunDialog> createState() => _StageRunDialogState();
}

final class _StageAdoptionReview extends StatefulWidget {
  const _StageAdoptionReview(this.chapters, this.pending, this.proposed);
  final List<int> chapters;
  final int pending;
  final String proposed;

  @override
  State<_StageAdoptionReview> createState() => _StageAdoptionReviewState();
}

final class _StageAdoptionReviewState extends State<_StageAdoptionReview> {
  late final _summary = TextEditingController(text: widget.proposed);
  bool get _overLimit =>
      _summary.text.trim().length > BookWorkStageCheckpoint.maxSummaryLength;

  @override
  void dispose() {
    _summary.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('采用前核对'),
    scrollable: true,
    content: SizedBox(
      width: 520,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('将采用第 ${widget.chapters.join('、')} 章'),
          if (widget.pending > 0) Text('${widget.pending} 项仍需核对'),
          TextField(
            controller: _summary,
            minLines: 2,
            maxLines: 5,
            maxLength: BookWorkStageCheckpoint.maxSummaryLength,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: '阶段汇总',
              errorText: _overLimit ? '汇总过长，请缩短后采用' : null,
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('返回核对'),
      ),
      FilledButton(
        onPressed: _overLimit || _summary.text.trim().isEmpty
            ? null
            : () => Navigator.pop(context, _summary.text.trim()),
        child: Text(widget.pending > 0 ? '采用所选并保留待核对' : '确认采用'),
      ),
    ],
  );
}

final class _StageRunDialogState extends State<_StageRunDialog> {
  BookWorkStageRun get _run => widget.run;
  final _lifetime = CancellationToken();
  late final StreamSubscription<void> _updates;
  final _selected = <int>{};
  BookWorkStageWave? _wave;
  String? _message;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _updates = _run.plan.reading.books.store.db
        .changesFor(const {'app_meta'})
        .listen((_) {
          if (!widget.allowed()) return;
          unawaited(
            _run.watchAccess().then<void>(
              (_) {},
              onError: (Object _) {
                if (mounted) widget.lifetime.cancel();
              },
            ),
          );
        });
    unawaited(_open());
  }

  @override
  void dispose() {
    unawaited(_updates.cancel());
    _lifetime.cancel();
    super.dispose();
  }

  Future<void> _perform(Future<void> Function(CancellationToken) action) async {
    if (_busy || !widget.allowed()) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await withLinkedCancellation(widget.lifetime, _lifetime, action);
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (mounted && widget.allowed()) setState(() => _message = error.message);
    } on Exception {
      if (mounted && widget.allowed()) {
        setState(() => _message = '此批阶段稿暂不可用，可重新准备');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _open() => _perform((token) async {
    await _track(token, _run.restore);
    if (!_run.complete && !_run.readOnly) await _prepareWave(token);
  });

  Future<void> _prepare() => _perform(_prepareWave);

  Future<void> _prepareWave(CancellationToken token) async {
    final wave = await _track(token, _run.prepareNext);
    if (mounted && widget.allowed()) setState(() => _wave = wave);
  }

  Future<void> _adjustBudget() => _perform((token) async {
    final budget = await showBookAssistantUsageLimits(
      context,
      _run.stageBudget,
      _run.modelBudget,
      title: '本阶段任务用量上限',
    );
    if (budget == null || !mounted || !widget.allowed()) return;
    await _track(token, (active) => _run.adjustBudget(budget, active));
    if (mounted && widget.allowed()) setState(() => _wave = null);
    if (!_run.complete) await _prepareWave(token);
  });

  Future<void> _execute(BookWorkStageWave wave) => _perform((token) async {
    setState(() => _wave = null);
    await _track(
      token,
      (active) => _run.execute(wave, active, canDispatch: widget.canDispatch),
    );
  });

  Future<T> _track<T>(
    CancellationToken token,
    Future<T> Function(CancellationToken) work,
  ) => _run.plan.reading.books.runChapterModelWork(token, work);

  Future<void> _compare(BookWorkStageChapter chapter) =>
      _perform((token) async {
        final (review, latest) = await _track(
          token,
          (active) async => (
            await _run.compare(chapter, active),
            await _run.compareLatest(chapter, active),
          ),
        );
        if (!mounted || !widget.allowed()) return;
        await showDialog<void>(
          context: context,
          builder: (_) => _versionAccess(
            widget.allowed,
            widget.changes,
            _StageChapterCompare(
              chapter,
              review,
              historical: _run.historical,
              latest: latest,
            ),
          ),
        );
      });

  Future<void> _adopt() => _perform((token) async {
    final selected = Set<int>.of(_selected);
    String? fork;
    if (_run.historical) {
      fork = await chooseBookWorkBranchName(
        context,
        '从任务原版本另存分支',
        widget.allowed,
        widget.changes,
      );
      if (fork == null || !mounted || !widget.allowed()) return;
    }
    final summary = await _confirmReview(selected);
    if (summary == null || !mounted || !widget.allowed()) return;
    final updated = await _track(
      token,
      (active) =>
          _run.adopt(selected, active, forkName: fork, stageSummary: summary),
    );
    if (mounted && widget.allowed()) Navigator.pop(context, updated);
  });

  Future<String?> _confirmReview(Set<int> selected) {
    final chapters = selected.toList()..sort();
    final pending = _run.review(selected).length;
    final proposed = _run.adoptionSummary(selected);
    return showDialog<String>(
      context: context,
      builder: (_) => _versionAccess(
        widget.allowed,
        widget.changes,
        _StageAdoptionReview(chapters, pending, proposed),
      ),
    );
  }

  bool _canExecute(BookWorkStageWave wave) =>
      _run.withinStageBudget(wave) && wave.withinDailyBudget;

  Widget _savedInstructions(BookWorkStageScope scope) => ExpansionTile(
    title: const Text('查看已保存的写作要求'),
    tilePadding: EdgeInsets.zero,
    expandedCrossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (scope.instructions.stage.isNotEmpty) ...[
        const Text('整个阶段'),
        SelectableText(scope.instructions.stage),
      ],
      for (final number in scope.numbers)
        if (scope.instructions.chapters[number] case final goal?) ...[
          Text('第 $number 章写作目标'),
          SelectableText(goal),
        ],
    ],
  );

  List<Widget> _requests(BookWorkStageWave wave) {
    final usage = wave.requests.first.preview.usage;
    return [
      Text('本批 ${wave.calls} 次 · ${wave.characters} 请求字符'),
      if (_run.plan.scope.adoptedChapters.isNotEmpty)
        Text('带入前文第 ${_run.plan.scope.adoptedChapters.join('、')} 章的采用片段'),
      if (_run.plan.scope.previousStage case final revision?)
        if (_run.plan.reading.stageCheckpoint(
              revision,
              _run.plan.scope.range.first,
            )
            case final stage?)
          Text('带入阶段汇总 · ${stage.title} · 版本 ${stage.version}'),
      Text(
        '今日用量 ${usage.requests}/${usage.budget.requests} 次 · '
        '${usage.characters}/${usage.budget.characters} 请求字符',
      ),
      if (wave.calls > 0)
        Text(
          '输出最多 ${wave.requests.fold<int>(0, (sum, item) => sum + item.preview.requests * item.preview.request.completionTokens)} token · 费用未知',
        ),
      if (!_canExecute(wave)) const Text('本批当前不可执行，请核对模型或调整阶段及今日用量。'),
      for (final (:chapter, :preview) in wave.requests)
        ExpansionTile(
          title: Text('第 ${chapter.number} 章的完整请求'),
          subtitle: Text(
            preview.requests == 0
                ? '已保存 · 读取用量为零'
                : preview.request.endpoint.toString(),
          ),
          tilePadding: EdgeInsets.zero,
          children: [
            if (preview.sendsToService && preview.requests > 0)
              const Text('确认后向上方 HTTPS 地址发送下面核对的请求。'),
            if (preview.state == BookConfiguredRequestState.pending)
              const Text('上次结果未知，重试可能再次计费。'),
            SelectableText(preview.request.jsonBody),
          ],
        ),
    ];
  }

  List<Widget> _results() {
    final reviewable = _run.complete || _run.historical || _run.sourceUpdated;
    final issues = reviewable
        ? _run.review(
            _selected.isEmpty ? _run.plan.scope.numbers.toSet() : _selected,
          )
        : const <BookWorkStageIssue>[];
    return [
      for (final item in _run.plan.chapters)
        if (_run.draft(item.number) case final draft?)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: reviewable && !_run.adopted && !_run.sourceUpdated
                ? Checkbox(
                    semanticLabel: '选择第 ${item.number} 章',
                    value: _selected.contains(item.number),
                    onChanged: _busy
                        ? null
                        : (selected) => setState(() {
                            if (selected == true) {
                              _selected.add(item.number);
                            } else {
                              _selected.remove(item.number);
                            }
                          }),
                  )
                : null,
            title: Text('第 ${item.number} 章 · ${item.chapter.title}'),
            subtitle: Text(draft.summary),
            trailing: IconButton(
              tooltip: '对照第 ${item.number} 章',
              onPressed: _busy ? null : () => _compare(item),
              icon: const Icon(Icons.compare_arrows),
            ),
          ),
      if (reviewable && _selected.isNotEmpty && !_run.canAdopt(_selected))
        const Text('采用前请同时勾选所依赖的章节。'),
      if (issues.isNotEmpty)
        ExpansionTile(
          title: Text('一致性核对 · ${issues.length} 项'),
          initiallyExpanded: true,
          tilePadding: EdgeInsets.zero,
          children: [
            for (final issue in issues)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('第 ${issue.chapter} 章 · ${issue.title}'),
                subtitle: Text(issue.detail),
              ),
          ],
        ),
    ];
  }

  Widget? _action() {
    final wave = _wave;
    if (_run.adopted ||
        _run.sourceUpdated ||
        _run.historical && !_run.hasDrafts) {
      return null;
    }
    if (_run.complete || _run.historical) {
      return FilledButton(
        onPressed: _busy || !_run.canAdopt(_selected) ? null : _adopt,
        child: Text(_run.historical ? '从旧版本另存所选章节' : '采用所选章节'),
      );
    }
    if (wave != null) {
      return FilledButton(
        onPressed: _busy || !_canExecute(wave) ? null : () => _execute(wave),
        child: Text(wave.calls == 0 ? '读取已保存阶段稿' : '确认本批生成'),
      );
    }
    return FilledButton(
      onPressed: _busy ? null : _prepare,
      child: const Text('准备下一批请求'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scope = _run.plan.scope;
    final budget = _run.stageBudget;
    final action = _action();
    return AlertDialog(
      title: const Text('阶段稿准备与核对'),
      scrollable: true,
      content: SizedBox(
        width: 620,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('${scope.chapterLabel} · ${_run.plan.outline.entry.subject}'),
            Text(
              '阶段用量 ${_run.usedCalls}/${budget.requests} 次 · '
              '${_run.usedCharacters}/${budget.characters} 请求字符',
            ),
            if (!scope.instructions.isEmpty) _savedInstructions(scope),
            if (_run.adopted)
              const Text('任务已采用，可回看保留的稿件。')
            else if (_run.sourceUpdated)
              const Text('接收稿件时分支版本已变化。已保存稿件可从任务页重审。')
            else if (_run.historical)
              const Text('分支版本已变化，阶段稿待重审。可对照旧稿和当前版本。'),
            if (_run.canAdjustBudget && !_run.complete)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  onPressed: _busy ? null : _adjustBudget,
                  child: const Text('调整任务用量上限'),
                ),
              ),
            if (_busy) const LinearProgressIndicator(),
            if (_message case final message?) Text(message),
            if (_wave case final wave?) ..._requests(wave),
            ..._results(),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
        if (widget.reprepare case final prepare? when _run.historical)
          TextButton(
            onPressed: _busy
                ? null
                : () {
                    prepare(_run);
                    Navigator.pop(context);
                  },
            child: const Text('按当前版本重新准备'),
          ),
        ?action,
      ],
    );
  }
}

final class _StageChapterCompare extends StatefulWidget {
  const _StageChapterCompare(
    this.chapter,
    this.review, {
    required this.historical,
    this.latest,
  });
  final BookWorkStageChapter chapter;
  final BookWorkDraftReview review;
  final bool historical;
  final String? latest;

  @override
  State<_StageChapterCompare> createState() => _StageChapterCompareState();
}

final class _StageChapterCompareState extends State<_StageChapterCompare> {
  _DraftText? _view = _DraftText.draft;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('对照第 ${widget.chapter.number} 章'),
    scrollable: true,
    content: SizedBox(
      width: 620,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            children: [
              for (final item in _DraftText.values)
                ChoiceChip(
                  label: Text(switch (item) {
                    _DraftText.draft => '阶段稿',
                    _DraftText.current when widget.historical => '任务所用版本',
                    _ => item.label,
                  }),
                  selected: _view == item,
                  onSelected: (_) => setState(() => _view = item),
                ),
              if (widget.latest != null)
                ChoiceChip(
                  label: const Text('当前分支版本'),
                  selected: _view == null,
                  onSelected: (_) => setState(() => _view = null),
                ),
            ],
          ),
          SelectableText(switch (_view) {
            _DraftText.original => widget.review.original,
            _DraftText.current => widget.review.current,
            _DraftText.draft => widget.review.draft,
            null => widget.latest!,
          }),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('关闭对照'),
      ),
    ],
  );
}
