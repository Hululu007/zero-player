part of 'book_detail_page.dart';

extension _BookDetailDownload on _BookDetailPageState {
  bool get _canRefreshChapter => !_offline && !_comic && !_audio;

  Future<void> _manageOfflineChapter(BookChapter chapter) async {
    final book = _book;
    final description = _canRefreshChapter
        ? '重新下载《${chapter.title}》成功后才会替换本机副本。'
        : '将从本机删除《${chapter.title}》的离线内容。';
    final action = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_canRefreshChapter ? '管理离线章节' : '删除离线章节？'),
        content: Text(description + (_rebuilt.isEmpty ? '' : '删除章节会一并清除重建目录。')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          if (_canRefreshChapter)
            TextButton(
              onPressed: () => Navigator.pop(context, 'refresh'),
              child: const Text('重新下载本章'),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(context, 'delete'),
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
    if (!mounted ||
        action == null ||
        _busy ||
        _book.id != book.id ||
        widget.services.bookDownloads.active(book) != null) {
      return;
    }
    if (action == 'refresh') {
      await _download(
        BookDownloadPlan(
          1,
          1,
          false,
          chapterIds: [chapter.id],
          refreshText: true,
        ),
        keepPlan: false,
        selectedChapter: chapter,
      );
      return;
    }
    await _run((token) async {
      _requirePageBook(book, chapter);
      token.check();
      if (_audio) {
        await _books.removeSavedAudio(book, chapter: chapter);
      } else if (_comic) {
        await _books.store.deleteImages(book, chapter);
      } else {
        await _books.store.deleteText(book, chapter);
      }
      if (mounted) {
        _updateCatalog(() {
          _saved.remove(chapter.id);
          _rebuilt = [];
        });
      }
    });
  }

  List<Widget> _downloadIndicators() {
    final task = _downloadTask;
    if (task == null) return [if (_busy) const LinearProgressIndicator()];
    return [
      ListenableBuilder(
        listenable: task,
        builder: (context, _) => Column(
          children: [
            LinearProgressIndicator(
              value: task.total > 0 ? task.finished / task.total : null,
            ),
            if (task.preparation case final preparation?)
              Text(preparation)
            else if (task.total > 0)
              Text(
                '下载进度 ${task.finished}/${task.total} · 失败 ${task.failedChapters.length} · 过滤 ${task.blockedChapters.length}',
              ),
            if (task.aggregationProgress case final progress?) Text(progress),
            if (task.aggregationNotice case final notice?) Text(notice),
          ],
        ),
      ),
    ];
  }

  Widget _downloadActions() => Wrap(
    spacing: 6,
    children: [
      if (_plan case final plan? when _downloadTask == null)
        Text(
          '待续传 · ${plan.rangeDescription} · ${plan.sourceDescription}。已校验的章节会跳过。',
        ),
      if (_plan case final BookDownloadPlan plan)
        FilledButton.tonal(
          onPressed: _busy || _downloadTask != null
              ? null
              : () => _download(plan),
          child: const Text('继续计划内未完成章节'),
        ),
      if (_plan case final plan? when !_local && !_comic)
        TextButton(
          onPressed: _busy || _downloadTask != null
              ? null
              : () => _download(plan.withFallback(!plan.fallback)),
          child: Text(plan.fallback ? '改为仅用原源续传' : '续传并在失败后换源'),
        ),
      OutlinedButton(
        onPressed: _busy || _downloadTask != null ? null : _chooseDownload,
        child: Text(_plan == null ? '离线下载' : '新建下载计划'),
      ),
      if (_plan == null &&
          _downloadTask == null &&
          _catalogOmitted == 0 &&
          canInspectDownloadedBook(_books, _book) &&
          hasDownloadedCatalog(_chapters, _saved))
        TextButton(
          onPressed: _busy
              ? null
              : () => showLibraryWholeTranslation(
                  context,
                  books: _books,
                  book: _book,
                  platform: widget.services.platform,
                ),
          child: const Text(translateDownloadedBookLabel),
        ),
    ],
  );

  Future<void> _finishDownload(BookDownloadTask task) async {
    final generation = _downloadGeneration;
    try {
      final saved = task.book.kind == BookKind.audio
          ? await _books.savedAudio(task.book)
          : task.book.kind == BookKind.comic
          ? await _books.store.savedImages(task.book)
          : await _books.store.savedText(task.book);
      final plan = BookDownloadPlan.fromJson(
        await _books.store.readBookValue(
          task.book,
          'books_download:${task.book.id}',
        ),
      );
      if (!mounted ||
          _book.id != task.book.id ||
          generation != _downloadGeneration) {
        return;
      }
      _updateCatalog(() {
        _saved = saved;
        _chapters = List.of(task.chapters);
        if (task.fetchedCatalog) _catalogOmitted = 0;
        _plan = plan;
      });
    } on Exception {
      if (mounted &&
          _book.id == task.book.id &&
          generation == _downloadGeneration) {
        _toast('下载状态读取失败，请刷新目录');
      }
      return;
    }
    final retry = _retryChaptersAction(task, generation);
    switch (task.status) {
      case BookDownloadStatus.completed:
      case BookDownloadStatus.partial:
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            action: retry,
            content: Text(
              '已保存 ${task.total - task.failures} 章，过滤跳过 ${task.blockedChapters.length} 章，其他失败 ${task.failures - task.blockedChapters.length} 章${task.failures > 0 ? '；可在下载管理中查看' : ''}'
              '${task.missingChapterIds.isEmpty ? '' : '。目录缺少 ${task.missingChapterIds.length} 个目标章节，计划已保留'}'
              '${task.aggregationNotice == null ? '' : '。${task.aggregationNotice}'}',
            ),
          ),
        );
        if (task.blockedChapters.isNotEmpty && mounted) {
          await showBlockedChaptersDialog(
            context,
            chapters: [
              for (final (index, chapter) in task.chapters.indexed)
                if (task.blockedChapters[chapter.id] case final block?)
                  (
                    position: index + 1,
                    reason: block.supervised ? '监管关键词命中' : '成人正文规则命中',
                    review: () => reviewBlockedChapter(context, _books, block),
                  ),
            ],
            replacements: () => showBookTextReplacements(context, _books),
          );
        }
      case BookDownloadStatus.paused:
        _toast(task.error ?? '下载已暂停');
      case BookDownloadStatus.failed:
        _toast(task.error ?? '下载未完成');
      case BookDownloadStatus.running:
        break;
    }
  }

  SnackBarAction? _retryChaptersAction(BookDownloadTask task, int generation) {
    final retryIds = task.failedChapters.keys.toSet();
    return retryIds.isEmpty
        ? null
        : SnackBarAction(
            label: '原源重试失败章',
            onPressed: () {
              if (!mounted ||
                  _downloadGeneration != generation ||
                  _book.id != task.book.id ||
                  !_pageBookAllowed) {
                return;
              }
              final ids = [
                for (final chapter in _chapters)
                  if (retryIds.contains(chapter.id) &&
                      _books.policy.textAllowed(chapter.title))
                    chapter.id,
              ];
              if (ids.isEmpty) {
                _toast('当前目录没有可重试的章节');
                return;
              }
              unawaited(
                _download(
                  BookDownloadPlan(
                    1,
                    _chapters.length,
                    false,
                    chapterIds: ids,
                    retryCount:
                        _plan?.retryCount ?? BookDownloadPlan.defaultRetryCount,
                  ),
                  keepPlan: false,
                ),
              );
            },
          );
  }
}
