part of 'book_reader_page.dart';

extension _TextReaderReadAlong on _BookReaderPageState {
  bool _canConfigureReadAlong(BookWorkReading? reading) =>
      !widget.offlineOnly && _configuredTrialAvailable(reading);

  Future<void> _prepareRewriteSource(CancellationToken token) async {
    final chapter = _chapter;
    if (await _books.store.provenTextFingerprint(widget.book, chapter) !=
        null) {
      return;
    }
    token.check();
    if (!mounted || !await _allowChapterCache(token, follow: false)) {
      throw const RequestCancelled();
    }
    token.check();
    if (!mounted || !_foreground || chapter != _chapter) {
      throw const RequestCancelled();
    }
    await _books.download(widget.book, chapter, token);
    token.check();
    final original = await BookReadingSnapshotReader(
      _books,
    ).readLocal(widget.book, chapter, token);
    if (_chapterPresentation(chapter.title, original.body).text != _text) {
      throw const FormatException('书源正文有更新，请重新打开本章，再选择想要改写的段落');
    }
  }

  Future<bool> _allowChapterCache(
    CancellationToken token, {
    required bool follow,
  }) async {
    bool active() =>
        mounted &&
        _foreground &&
        !token.isCancelled &&
        !widget.offlineOnly &&
        _marksAllowed() &&
        !_books.store.vault.isPrivate(widget.book.id);
    if (!active()) return false;
    if (!follow || !_cacheAsRead) {
      final accepted = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(follow ? '跟着阅读进度缓存原章？' : '为改写保存本章？'),
          content: Text(
            follow
                ? '这个分支还没有本章底本。本次阅读时，翻到缺少的章节才会从原书源下载，核对来源后保留在本机。已有改写和历史版本都会保留。'
                : '改写需要核对原文。将从原书源下载这一章，保存到本机，之后可以对照原文和分支。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(follow ? '按需缓存' : '保存本章'),
            ),
          ],
        ),
      );
      if (accepted != true || !active()) return false;
      if (follow) _cacheAsRead = true;
    }
    if (!await _canDispatchReaderTask()) {
      throw const FormatException('当前为计费网络，已暂停缓存。可从目录打开已有底本的章节');
    }
    return active();
  }

  Future<void> _configureReadAlong() async {
    final reading = widget.workReading;
    final token = _token;
    if (reading == null ||
        !reading.canEditStory ||
        token == null ||
        !_canConfigureReadAlong(reading)) {
      return;
    }
    final chapter = _chapter;
    final allowed = _captureAiAccess(token);
    _stopAutomation();
    try {
      final body = (await reading.read(chapter, token)).body;
      if (!allowed()) return;
      final source = workDraftChapter(
        widget.book.id,
        chapter.id,
        reading.scope,
        body,
      );
      var end = math.min(body.length, BookReadAlong.passageLength);
      if (!versionTextBoundary(body, end)) end--;
      final anchor = source.anchor(chapter.id, 0, end);
      final auth = BookModelAuthorization(
        defaults: _books.modelBindings!,
        policy: _books.modelSharingPolicy!(),
        store: _books.store,
        book: widget.book,
        selection: anchor,
        checkScope: () {
          if (!allowed() || !_foreground) throw const RequestCancelled();
        },
        validateSource: () async {
          final visible = await reading.read(chapter, token);
          if (body != visible.body) throw const FormatException('分支正文已更新');
          return anchor;
        },
      );
      final checked = await auth.inspect(ModelScene.rewrite);
      if (!mounted || !allowed()) return;
      final result =
          await showDialog<({bool enabled, String keyword, String goal})>(
            context: context,
            builder: (_) => ListenableBuilder(
              listenable: _excerptChanges,
              builder: (context, child) =>
                  allowed() ? child! : const SizedBox.shrink(),
              child: _ReadAlongDialog(previous: _readAlong, plan: checked),
            ),
          );
      if (result == null || !mounted || !allowed()) return;
      if (!result.enabled) {
        _checkingContinuity?.cancel();
        _update(() {
          _readAlong = null;
          _continuityPatch = null;
          _continuityStatus = null;
        });
        return;
      }
      final material = BookWorkTrialContext.select(
        (notes: const [], withoutNotes: 0),
        first: 1,
        through: 1,
        chapterIds: {chapter.id},
      );
      bool supported(BookModelPreflight plan) =>
          _books.configuredAssistant!.supports(plan, storyContext: material);
      final plan = supported(checked)
          ? checked
          : await showBookModelPreflight(
              context,
              authorization: auth,
              chapter: reading.label,
              selectionLength: null,
              selectionLabel: '随读修正 · 当前分支的匹配片段和相关前文',
              changes: _excerptChanges,
              allowed: allowed,
              initialScene: ModelScene.rewrite,
              fixedScene: true,
              canPrepare: supported,
            );
      if (plan == null || !mounted || !allowed()) return;
      await auth.validateAllowed(plan);
      if (!mounted || !allowed()) return;
      _checkingContinuity?.cancel();
      _readAlong = BookReadAlong(
        branch: reading.live!.branch,
        plan: plan,
        keyword: result.keyword,
        goal: result.goal,
      );
      unawaited(_checkReadAlong());
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (allowed()) _readerNotice(error.message);
    } on Exception {
      if (allowed()) _readerNotice('请先核对本书的改写模型和授权');
    }
  }

  Future<void> _checkReadAlong() async {
    final reading = widget.workReading;
    final session = _readAlong;
    final chapter = _chapter;
    final owner = _token;
    if (widget.offlineOnly ||
        reading == null ||
        session == null ||
        owner == null ||
        !mounted ||
        !_foreground ||
        !_workContinuityReady) {
      return;
    }
    if (reading.hasAdopted(chapter) || reading.chapterNumber(chapter) < 2) {
      _update(() => _continuityStatus = '$_workProvenance\n随读修正已开启');
      return;
    }
    final visible = _text;
    final token = CancellationToken();
    final detach = owner.listen(token.cancel);
    _checkingContinuity = token;
    final verify = _captureWorkEdit(chapter, visible, token);
    bool active() =>
        mounted &&
        identical(_checkingContinuity, token) &&
        identical(_token, owner) &&
        !owner.isCancelled &&
        identical(session, _readAlong);
    void check(String text) {
      if (!active() ||
          !_foreground ||
          ModalRoute.of(context)?.isCurrent != true) {
        throw const RequestCancelled();
      }
      verify(text);
    }

    _update(() {
      _continuityStatus = '核对前文中…';
      _continuityPatch = null;
    });
    try {
      final result = await session.inspect(
        reading: reading,
        chapter: chapter,
        token: token,
        check: check,
        canDispatch: _canDispatchReaderTask,
      );
      check(visible);
      _update(() {
        _continuityPatch = result.patch;
        _continuityStatus = result.patch != null
            ? '有一处衔接建议\n查看修正稿'
            : result.matched
            ? '本段未见冲突'
            : '原作底本 · 未匹配';
      });
    } on Exception catch (error) {
      if (active()) {
        _update(
          () => _continuityStatus = error is FormatException
              ? '保留原文 · ${error.message}'
              : '原作底本 · 修正已暂停',
        );
      }
    } finally {
      detach();
      if (identical(_checkingContinuity, token)) _checkingContinuity = null;
    }
  }

  Future<void> _reviewReadAlong(
    BookWorkReading reading,
    CancellationToken token,
    bool Function() allowed,
  ) async {
    final patch = _continuityPatch;
    if (patch == null || !allowed()) return;
    final chapter = _chapter;
    final check = _captureWorkEdit(chapter, _text, token);
    check(patch.reason);
    check(patch.replacement);
    final updated = await confirmBookWorkDraft(
      context,
      variants: BookChapterVariants(
        _books,
        widget.book,
        chapter,
        stillAllowed: allowed,
        readingProof: reading.readingProof(chapter),
      ),
      edition: reading.live,
      anchor: patch.anchor,
      draft: patch.replacement,
      token: token,
      allowed: allowed,
      accessChanges: _excerptChanges,
      reason: patch.reason,
    );
    if (updated == null || !mounted || !allowed()) return;
    await _openAdoptedWorkDraft(
      chapter,
      updated,
      token,
      allowed,
      offset: _progress.value.offset ?? 0,
      replaceReading: true,
    );
  }
}

final class _ReadAlongDialog extends StatefulWidget {
  const _ReadAlongDialog({required this.previous, required this.plan});
  final BookReadAlong? previous;
  final BookModelPreflight plan;
  @override
  State<_ReadAlongDialog> createState() => _ReadAlongDialogState();
}

final class _ReadAlongDialogState extends State<_ReadAlongDialog> {
  late final _keyword = TextEditingController(text: widget.previous?.keyword);
  late final _goal = TextEditingController(text: widget.previous?.goal);
  @override
  void dispose() {
    _keyword.dispose();
    _goal.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final service = widget.plan.binding?.service;
    void finish(bool enabled) => Navigator.pop(context, (
      enabled: enabled,
      keyword: _keyword.text.trim(),
      goal: _goal.text.trim(),
    ));
    return AlertDialog(
      insetPadding: const EdgeInsets.all(12),
      constraints: const BoxConstraints(maxWidth: 720),
      scrollable: true,
      title: const Text('随读修正'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('只在本次阅读这条分支时开启。翻到未改写的章节，先在本机匹配已核对的人物、别名和最近三章采用稿改掉的措辞。'),
          const SizedBox(height: 16),
          TextField(
            controller: _keyword,
            maxLength: 40,
            decoration: const InputDecoration(
              labelText: '额外留意的词（可选）',
              hintText: '例如，青玉簪',
            ),
          ),
          TextField(
            controller: _goal,
            maxLength: 140,
            minLines: 2,
            maxLines: 4,
            decoration: const InputDecoration(
              labelText: '希望怎样接回后文（可选）',
              hintText: '让她把玉簪藏起来，其他人仍以为它丢了。',
            ),
          ),
          const Divider(),
          if (service == null)
            const Text('请先为本书配置改写模型。')
          else
            Text(
              '改写模型 · ${service.label} · ${service.model}\n${service.endpoint.host}',
            ),
          const SizedBox(height: 8),
          const Text(
            '每次翻到新章节，最多核对一处。匹配后会自动发送附近最多 1200 字、相关设定、至多两段前文改写对照及你的要求。服务商可能计费。只有发现冲突才会生成局部修正稿，采用前保留原文。',
          ),
        ],
      ),
      actions: [
        if (widget.previous != null)
          TextButton(
            onPressed: () => finish(false),
            child: const Text('关闭随读修正'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: service == null ? null : () => finish(true),
          child: Text(widget.previous == null ? '本次开启' : '保存并核对'),
        ),
      ],
    );
  }
}
