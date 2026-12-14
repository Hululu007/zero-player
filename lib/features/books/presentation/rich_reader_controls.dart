part of 'rich_reader_page.dart';

extension _RichReaderControls on _RichReaderState {
  AppBar _readerAppBar(bool compact) {
    final title = _error == null
        ? widget.editionLabel ?? widget.book.title
        : '电子书阅读';
    final writable = widget.document?.readOnly != true;
    final pdfSelection = _currentPdfQuestionSelection();
    final actions = <({String label, IconData icon, VoidCallback? invoke})>[
      if (_ready && (!_isPdf || _pdfCanMark))
        (
          label: _selecting ? '完成选择' : '选择文本',
          icon: Icons.select_all,
          invoke: () => _setSelecting(!_selecting),
        ),
      if (_ready && writable && (!_isPdf || _pdfCanMark))
        (
          label: '标注与关联书签',
          icon: Icons.border_color_outlined,
          invoke: _showMarks,
        ),
      if (_ready && writable)
        (label: '书签与笔记', icon: Icons.bookmarks_outlined, invoke: _notes),
      if (_publicationQuestionEntry)
        (
          label: 'AI 问答',
          icon: Icons.question_answer_outlined,
          invoke: () => unawaited(_openPublicationQuestionMenu()),
        ),
      if (_publicationQuestionEntry)
        (
          label: '检索正文问答',
          icon: Icons.manage_search,
          invoke: () => unawaited(_searchPublicationQuestions()),
        ),
      if (pdfSelection != null)
        (
          label: '选区问答',
          icon: Icons.format_quote_outlined,
          invoke: () => _openPdfSelectionQuestion(pdfSelection),
        ),
      if (_ready && _verticalLayoutAvailable)
        (label: '切换横排／竖排', icon: Icons.screen_rotation, invoke: _switchLayout),
      if (_isPdf) ...[
        (label: '目录', icon: Icons.list, invoke: _ready ? _contents : null),
        (
          label: '阅读样式',
          icon: Icons.text_fields,
          invoke: _ready ? _settings : null,
        ),
      ],
    ];
    return AppBar(
      title: Tooltip(
        message: title,
        excludeFromSemantics: true,
        child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      actions: [
        if (_isPdf) _pdfDisplayMenu(),
        if (compact && actions.isNotEmpty)
          PopupMenuButton<VoidCallback>(
            tooltip: '更多阅读操作',
            onSelected: (action) => action(),
            itemBuilder: (_) => [
              for (final action in actions)
                PopupMenuItem(
                  value: action.invoke,
                  enabled: action.invoke != null,
                  child: Text(action.label),
                ),
            ],
          )
        else
          for (final action in actions)
            IconButton(
              tooltip: action.label,
              icon: Icon(action.icon),
              onPressed: action.invoke,
            ),
      ],
    );
  }

  Widget _searchBar() {
    if (_isPdf && widget.document?.searchable == false) {
      return const Text('本文件没有可搜索文字');
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: _searchInput,
          focusNode: _searchFocus,
          decoration: InputDecoration(
            labelText: '全文搜索',
            suffixIcon: _query.isNotEmpty
                ? IconButton(
                    tooltip: '退出检索',
                    onPressed: () {
                      _searchInput.clear();
                      _updateSearch('');
                      _readingFocus.requestFocus();
                    },
                    icon: const Icon(Icons.close),
                  )
                : null,
          ),
          onChanged: _updateSearch,
          onSubmitted: (_) {
            final search = _searcher;
            if (search != null &&
                (search.currentIndex ?? -1) + 1 < search.matchCount) {
              search.goToNextMatch();
            }
          },
        ),
        if (_query.isNotEmpty && _searcher != null)
          _pdfSearchNavigation(_searcher!),
      ],
    );
  }

  Widget _pdfSearchNavigation(PdfReaderSearch search) => ListenableBuilder(
    listenable: search,
    builder: (_, _) {
      final count = search.matchCount;
      final index = search.currentIndex;
      final publication = search is PublicationPdfSearch ? search : null;
      final paused = publication?.isPaused == true;
      final progress = '$count 项';
      return Row(
        children: [
          Expanded(
            child: Text(
              paused
                  ? '已暂停 · $count'
                  : search.isSearching
                  ? '检索中 · $count'
                  : count == 0
                  ? '没有匹配结果'
                  : progress,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (index != null)
            Text(
              '第 ${index + 1} 条',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          if (publication != null && (search.isSearching || paused))
            IconButton(
              tooltip: paused ? '继续检索' : '暂停检索',
              onPressed: publication.togglePause,
              icon: Icon(paused ? Icons.play_arrow : Icons.pause),
            ),
          IconButton(
            tooltip: '上一个结果',
            onPressed: (index ?? 0) > 0 ? search.goToPrevMatch : null,
            icon: const Icon(Icons.keyboard_arrow_up),
          ),
          IconButton(
            tooltip: '下个结果',
            onPressed: (index ?? -1) + 1 < count ? search.goToNextMatch : null,
            icon: const Icon(Icons.keyboard_arrow_down),
          ),
        ],
      );
    },
  );
}
