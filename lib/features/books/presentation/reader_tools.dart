part of 'book_reader_page.dart';

extension _ReaderTools on _BookReaderPageState {
  Widget _readingToolsMenu(
    ReaderPalette palette,
  ) => PopupMenuButton<VoidCallback>(
    tooltip: '标注与笔记',
    icon: Icon(Icons.bookmarks_outlined, color: palette.ink),
    itemBuilder: (_) => [
      if (_originalCreativeAvailable)
        PopupMenuItem(
          value: _openOriginalCreative,
          child: const Text('扇动蝴蝶的翅膀'),
        ),
      if (_chapterVariantsReady)
        PopupMenuItem(value: _openChapterVersions, child: const Text('本章版本')),
      if (_workContinuityReady)
        PopupMenuItem(value: _openChapterContinuity, child: const Text('本章衔接')),
      if (isArchivedBookWork(widget.book))
        PopupMenuItem(value: _openArchiveHistory, child: const Text('作品包历史')),
      if (widget.workReading?.canExportPinned == true)
        PopupMenuItem(
          value: _exportRecoveredEdition,
          child: const Text('另存选定版本'),
        ),
      if (_summaryReady &&
          _books.readingAssistant?.supports(BookAssistantPurpose.summary) ==
              true) ...[
        PopupMenuItem(value: _openChapterSummary, child: const Text('本章摘要')),
        if (_chapters.length > 1)
          PopupMenuItem(value: _openBookOverview, child: const Text('整书提要')),
      ],
      if (_verifiedChapterReady && _chapterTranslationAvailable) ...[
        PopupMenuItem(
          value: _openChapterTranslation,
          child: const Text('翻译本章'),
        ),
        if (_chapters.length > 1)
          PopupMenuItem(
            value: _openWholeTranslation,
            child: const Text('翻译整书'),
          ),
        PopupMenuItem(value: _openTranslationTasks, child: const Text('翻译任务')),
        PopupMenuItem(
          value: _openTranslationGlossary,
          child: const Text('本书术语表'),
        ),
      ],
      if (_verifiedChapterReady && _books.readingAssistant != null)
        PopupMenuItem(
          value: _openBookPromptTemplates,
          child: const Text('本书提示词'),
        ),
      if (_verifiedChapterReady && _bookModelSettingsAllowed)
        PopupMenuItem(
          value: _openBookModelSettings,
          child: const Text('本书模型用途'),
        ),
      if (_canSpeak)
        PopupMenuItem(value: _openSpeechCache, child: const Text('本书朗读缓存')),
      if (_adoptedTranslationsAvailable)
        PopupMenuItem(
          value: _openAdoptedTranslations,
          child: const Text('已采用译文'),
        ),
      PopupMenuItem(
        enabled: _text.isNotEmpty,
        value: _openTextMarks,
        child: const Text('标注与关联书签'),
      ),
      PopupMenuItem(value: _annotations, child: const Text('书签与笔记')),
      PopupMenuItem(value: _addAnnotation, child: const Text('添加书签或笔记')),
    ],
    onSelected: (action) => action(),
  );

  int get _comicPartCount => _mixedSegments?.length ?? _images.length;

  List<int> get _comicImageParts {
    final parts = _mixedSegments;
    return parts == null
        ? List.generate(_images.length, (index) => index)
        : [
            for (final (index, part) in parts.indexed)
              if (part is BookImageSegment) index,
          ];
  }

  int _comicImageAt(List<int> images, int part) =>
      (images.lastIndexWhere((index) => index <= part) + 1).clamp(
        1,
        images.length,
      );

  String _comicLabel(ReaderProgress progress) {
    final part = progress.offset ?? 0;
    if (part >= _comicPartCount) return '本章已读完';
    if (_mixedSegments?[part] is BookTextSegment) {
      return '文字 · 第 ${part + 1} / $_comicPartCount 段';
    }
    return '第 ${_comicImageAt(_comicImageParts, part)} / ${_images.length} 张图';
  }

  Widget _comicProgress(ReaderProgress progress, ReaderPalette palette) {
    final images = _comicImageParts;
    final current = _comicImageAt(images, progress.offset ?? 0);
    final target = _seeking?.round().clamp(1, images.length) ?? current;
    return Row(
      children: [
        const SizedBox(width: 16),
        Text('${_index + 1}/${_chapters.length} 章'),
        Expanded(
          child: Slider(
            min: 1,
            max: images.length.toDouble(),
            divisions: images.length > 1 ? images.length - 1 : null,
            value: target.toDouble(),
            label: '第 $target 张图',
            semanticFormatterCallback: (value) => '第 ${value.round()} 张图',
            activeColor: palette.accent,
            onChanged: images.length <= 1
                ? null
                : (value) => _update(() => _seeking = value),
            onChangeEnd: (value) {
              _update(() => _seeking = null);
              _imageViewport.currentState?.jumpToPart(
                images[value.round() - 1],
              );
            },
          ),
        ),
        TextButton(
          onPressed: () => _showImageJump(images, current),
          child: Text('$target / ${images.length} 张'),
        ),
        const SizedBox(width: 8),
      ],
    );
  }

  Future<void> _showImageJump(List<int> images, int current) async {
    final chapter = _chapter;
    final selected = await showDialog<int>(
      context: context,
      builder: (context) {
        final form = GlobalKey<FormState>();
        var input = current.toString();
        void submit() {
          if (form.currentState?.validate() == true) {
            Navigator.pop(context, int.parse(input));
          }
        }

        return AlertDialog(
          title: const Text('跳到图片'),
          content: Form(
            key: form,
            child: TextFormField(
              autofocus: true,
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.go,
              decoration: InputDecoration(
                labelText: '图片序号（1–${images.length}）',
              ),
              onChanged: (value) => input = value.trim(),
              onFieldSubmitted: (_) => submit(),
              validator: (value) {
                final index = int.tryParse(value?.trim() ?? '');
                return index != null && index >= 1 && index <= images.length
                    ? null
                    : '请输入有效的图片序号';
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(onPressed: submit, child: const Text('跳转')),
          ],
        );
      },
    );
    if (!mounted || !_ready || chapter != _chapter || selected == null) return;
    _imageViewport.currentState?.jumpToPart(images[selected - 1]);
  }

  Future<void> _showChapters() async {
    const rowHeight = 56.0;
    _chapterQuery = '';
    final currentIndex = _directoryChapters.indexWhere(
      (chapter) => chapter.id == _chapter.id,
    );
    final scroll = ScrollController(
      initialScrollOffset: currentIndex < 0 ? 0 : currentIndex * rowHeight,
    );
    void jump(double offset) {
      if (scroll.hasClients) {
        scroll.jumpTo(offset.clamp(0, scroll.position.maxScrollExtent));
      }
    }

    final navigator = Navigator.of(context);
    final route = ModalBottomSheetRoute<BookChapter>(
      capturedThemes: InheritedTheme.capture(
        from: context,
        to: navigator.context,
      ),
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AnimatedBuilder(
          animation: _markPolicy,
          builder: (context, _) {
            final visible = _directoryChapters;
            return _readerSheet(context, [
              ListTile(
                title: const Text('章节目录'),
                subtitle: Text('${visible.length} 章'),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: '目录回顶',
                      icon: const Icon(Icons.vertical_align_top),
                      onPressed: () => jump(0),
                    ),
                    IconButton(
                      tooltip: '定位当前章节',
                      icon: const Icon(Icons.my_location),
                      onPressed: () {
                        final index = visible.indexWhere(
                          (chapter) => chapter.id == _chapter.id,
                        );
                        if (index >= 0) jump(index * rowHeight);
                      },
                    ),
                    IconButton(
                      tooltip: '倒序',
                      icon: const Icon(Icons.sort),
                      isSelected: _reverse,
                      onPressed: () => update(() => _reverse = !_reverse),
                    ),
                  ],
                ),
              ),
              _directorySearch(context, (change) {
                jump(0);
                update(change);
              }),
              Expanded(
                child: ListView.builder(
                  controller: scroll,
                  itemExtent: rowHeight,
                  itemCount: visible.length,
                  itemBuilder: (context, index) {
                    final chapter = visible[index];
                    return ListTile(
                      selected: chapter == _chapter,
                      title: Text(
                        chapter.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => Navigator.pop(context, chapter),
                    );
                  },
                ),
              ),
            ]);
          },
        ),
      ),
    );
    final selected = await navigator.push(route);
    unawaited(route.completed.whenComplete(scroll.dispose));
    if (mounted && selected != null && selected != _chapter) {
      await _open(selected, resume: widget.offlineOnly && _error != null);
    }
  }

  List<BookChapter> get _directoryChapters {
    if (!_marksAllowed()) return const [];
    final ordered = _reverse ? _chapters.reversed : _chapters;
    return ordered
        .where(
          (chapter) =>
              (!widget.offlineOnly ||
                  widget.offlineChapterIds!.contains(chapter.id) ||
                  isRebuiltBookChapter(chapter)) &&
              chapter.title.contains(_chapterQuery) &&
              _books.policy.textAllowed(chapter.title),
        )
        .toList();
  }

  Widget _directorySearch(BuildContext context, StateSetter update) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12),
    child: Row(
      children: [
        Expanded(
          child: TextFormField(
            initialValue: _chapterQuery,
            decoration: const InputDecoration(
              hintText: '筛选章节',
              prefixIcon: Icon(Icons.search),
            ),
            onChanged: (value) => update(() => _chapterQuery = value.trim()),
          ),
        ),
        IconButton(
          tooltip: '上一章',
          icon: const Icon(Icons.skip_previous),
          onPressed: _canCross(-1)
              ? () => Navigator.pop(context, _chapters[_index - 1])
              : null,
        ),
        IconButton(
          tooltip: '下一章',
          icon: const Icon(Icons.skip_next),
          onPressed: _canCross(1)
              ? () => Navigator.pop(context, _chapters[_index + 1])
              : null,
        ),
      ],
    ),
  );

  Future<void> _showFind() async {
    if (!_ready || _images.isNotEmpty) return;
    _stopAutomation();
    final text = _text;
    final chapter = _chapter;
    const batchSize = 300;
    final matches = <RegExpMatch>[];
    var page = 0;
    Iterator<RegExpMatch>? results;
    void loadBatch() {
      final iterator = results;
      if (iterator == null) return;
      final limit = (page + 1) * batchSize;
      while (matches.length <= limit && iterator.moveNext()) {
        matches.add(iterator.current);
      }
    }

    void updateQuery(String value) {
      _findQuery = value.trim();
      page = 0;
      matches.clear();
      results = _findQuery.isEmpty
          ? null
          : RegExp(
              RegExp.escape(_findQuery),
              caseSensitive: false,
            ).allMatches(text).iterator;
      loadBatch();
    }

    updateQuery(_findQuery);
    final match = await showModalBottomSheet<TextRange>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AnimatedBuilder(
          animation: Listenable.merge([
            _books.policy,
            _books.sourceRiskChanges,
          ]),
          builder: (context, _) {
            final allowed =
                _ready &&
                _chapter == chapter &&
                _text == text &&
                _books.bookAllowed(widget.book);
            final count = allowed ? matches.length : 0;
            final begin = page * batchSize;
            final end = math.min(begin + batchSize, count);
            final hasMore = allowed && end < count;
            return _readerSheet(context, [
              _findHeader(
                begin,
                end,
                previous: allowed && page > 0
                    ? () => update(() => page--)
                    : null,
                next: hasMore
                    ? () => update(() {
                        page++;
                        loadBatch();
                      })
                    : null,
              ),
              _findField((value) => update(() => updateQuery(value))),
              Expanded(
                child: ListView.builder(
                  key: ValueKey((_findQuery, page)),
                  itemCount: math.max(0, end - begin),
                  itemBuilder: (context, index) {
                    final match = matches[begin + index];
                    return _findResult(
                      context,
                      text,
                      TextRange(start: match.start, end: match.end),
                    );
                  },
                ),
              ),
            ]);
          },
        ),
      ),
    );
    if (!mounted ||
        !_ready ||
        match == null ||
        _chapter != chapter ||
        _text != text) {
      return;
    }
    _showMatch(match);
  }

  Widget _findField(ValueChanged<String> onChanged) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: TextFormField(
      initialValue: _findQuery,
      autofocus: true,
      maxLength: 80,
      decoration: const InputDecoration(
        hintText: '输入正文关键词',
        counterText: '',
        prefixIcon: Icon(Icons.search),
      ),
      onChanged: onChanged,
    ),
  );

  Widget _findHeader(
    int begin,
    int end, {
    required VoidCallback? previous,
    required VoidCallback? next,
  }) => ListTile(
    title: const Text('章内查找'),
    trailing: _findQuery.isEmpty
        ? null
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: '上一批匹配',
                onPressed: previous,
                icon: const Icon(Icons.chevron_left),
              ),
              IconButton(
                tooltip: '下一批匹配',
                onPressed: next,
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
    subtitle: _findQuery.isEmpty
        ? null
        : Text(
            end == 0
                ? '没有匹配结果'
                : '${begin + 1}–$end 条${next == null ? ' · 已到章末' : ''}',
          ),
  );

  Widget _findResult(BuildContext context, String text, TextRange range) {
    final start = _textBoundary(text, math.max(0, range.start - 24));
    final end = _textBoundary(text, math.min(text.length, range.end + 42));
    return ListTile(
      title: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: text.substring(start, range.start).replaceAll('\n', ' '),
            ),
            TextSpan(
              text: text.substring(range.start, range.end),
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            TextSpan(
              text: text.substring(range.end, end).replaceAll('\n', ' '),
            ),
          ],
        ),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: () => Navigator.pop(context, range),
    );
  }

  Future<void> _addAnnotation() async {
    final chapter = _chapter;
    final active = _token;
    final position = _progress.value;
    final quote = _selection;
    final offset = quote.isEmpty
        ? position.offset
        : _viewport.currentState?.selectionOffset ?? position.offset;
    bool allowed() =>
        mounted &&
        _ready &&
        _marksAllowed() &&
        identical(active, _token) &&
        active?.isCancelled != true;
    var draft = '';
    final note = await showDialog<String>(
      context: context,
      builder: (context) => AnimatedBuilder(
        animation: _markPolicy,
        builder: (context, _) {
          if (!allowed()) {
            return AlertDialog(
              content: const Text('内容策略已变更'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('关闭'),
                ),
              ],
            );
          }
          return AlertDialog(
            title: const Text('添加书签或笔记'),
            scrollable: true,
            content: SizedBox(
              width: 440,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(chapter.title),
                  if (quote.isNotEmpty)
                    Text(quote, maxLines: 4, overflow: TextOverflow.ellipsis),
                  TextField(
                    onChanged: (value) => draft = value,
                    maxLength: 2000,
                    maxLines: 4,
                    decoration: const InputDecoration(
                      hintText: '留空保存书签；选中正文后可摘录',
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, draft.trim()),
                child: const Text('保存'),
              ),
            ],
          );
        },
      ),
    );
    if (!allowed() || note == null) return;
    try {
      _books.requireBook(widget.book, chapter);
      await _books.store.addAnnotation(
        widget.book,
        {
          'id': DateTime.now().microsecondsSinceEpoch.toString(),
          'chapter': chapter.id,
          'title': chapter.title,
          'position': position.fraction,
          'offset': ?offset,
          'quote': quote.length > 4000
              ? quote.substring(0, _textBoundary(quote, 4000))
              : quote,
          'note': note,
        },
        editionScope: widget.workReading?.scope,
        allowed: allowed,
      );
      if (mounted) {
        _readerNotice('已保存书签与笔记');
      }
    } on Exception {
      if (mounted) {
        _readerNotice('保存失败，请重试');
      }
    }
  }

  Future<void> _annotations() async {
    final scope = widget.workReading?.scope;
    try {
      var entries = await _books.store.annotations(
        widget.book,
        editionScope: scope,
      );
      if (!mounted || !_marksAllowed()) return;
      final selected = await showModalBottomSheet<Map>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, update) => AnimatedBuilder(
            animation: _markPolicy,
            builder: (context, _) => !_marksAllowed()
                ? const Center(child: Text('当前内容策略限制访问此作品'))
                : SafeArea(
                    child: Column(
                      children: [
                        const ListTile(title: Text('书签与笔记')),
                        if (entries.isEmpty)
                          const Padding(
                            padding: EdgeInsets.all(24),
                            child: Text('选中正文可摘录，使用书签按钮记录当前位置'),
                          ),
                        Expanded(
                          child: ListView.builder(
                            itemCount: entries.length,
                            itemBuilder: (context, index) {
                              final entry = entries[index];
                              if (!_books.policy.textAllowed(
                                '${entry['title']} ${entry['quote']} ${entry['note']}',
                              )) {
                                return const SizedBox.shrink();
                              }
                              return ListTile(
                                title: Text(entry['title'] as String? ?? ''),
                                subtitle: Text(
                                  [entry['quote'], entry['note']]
                                      .whereType<String>()
                                      .where((s) => s.isNotEmpty)
                                      .join('\n'),
                                  maxLines: 4,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                onTap: () => Navigator.pop(context, entry),
                                trailing: IconButton(
                                  tooltip: '删除记录',
                                  icon: const Icon(Icons.delete_outline),
                                  onPressed: () async {
                                    if (!_marksAllowed()) return;
                                    try {
                                      await _books.store.deleteAnnotation(
                                        widget.book,
                                        entry['id'] as String,
                                        editionScope: scope,
                                      );
                                      entries = await _books.store.annotations(
                                        widget.book,
                                        editionScope: scope,
                                      );
                                      if (context.mounted) update(() {});
                                    } on Exception {
                                      if (mounted) _readerNotice('删除书签失败，请重试');
                                    }
                                  },
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        ),
      );
      if (!mounted || !_marksAllowed() || selected == null) return;
      final chapter = _chapters
          .where((c) => c.id == selected['chapter'])
          .firstOrNull;
      if (chapter != null) {
        await _open(
          chapter,
          location: readerProgress(
            (selected['position'] as num? ?? 0).toDouble().clamp(0.0, 1.0),
            offset: selected['offset'] is int
                ? selected['offset'] as int
                : null,
          ),
        );
      }
    } on Exception {
      if (mounted) {
        _readerNotice('无法读取书签，请重试');
      }
    }
  }
}

Widget _readerSheet(BuildContext context, List<Widget> children) => Padding(
  padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
  child: FractionallySizedBox(
    heightFactor: .77,
    child: SafeArea(child: Column(children: children)),
  ),
);

int _textBoundary(String text, int index) {
  if (index >= text.length) return text.length;
  final code = text.codeUnitAt(index);
  return index > 0 && code >= 0xdc00 && code <= 0xdfff ? index - 1 : index;
}
