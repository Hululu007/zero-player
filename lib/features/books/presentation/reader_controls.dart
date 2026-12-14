part of 'book_reader_page.dart';

extension _ReaderControls on _BookReaderPageState {
  Widget _topBar(ReaderPalette palette) => Material(
    color: palette.paper,
    elevation: 2,
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: Row(
          children: [
            BackButton(color: palette.ink),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _showChapterTitle ? _chapter.title : '阅读',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: palette.ink,
                      ),
                    ),
                    if (_sourceStatus.isNotEmpty)
                      Text(
                        _sourceStatus,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: palette.accent),
                      ),
                  ],
                ),
              ),
            ),
            if (_ready) ...[
              IconButton(
                tooltip: _selecting ? '完成选择' : '选择文本',
                color: palette.ink,
                icon: const Icon(Icons.select_all),
                onPressed: () => _setSelecting(!_selecting),
              ),
              IconButton(
                tooltip: '字号与排版',
                color: palette.ink,
                icon: const Icon(Icons.format_size),
                onPressed: _quickStyle,
              ),
              _readingToolsMenu(palette),
            ],
          ],
        ),
      ),
    ),
  );

  Widget _footer(ReaderPalette palette) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 800),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 15),
        child: ValueListenableBuilder<ReaderProgress>(
          valueListenable: _progress,
          builder: (context, progress, _) {
            final label = !_style.status || !_ready
                ? ''
                : _images.isNotEmpty
                ? _comicLabel(progress)
                : _style.mode == ReaderTurnMode.scroll
                ? '本章 ${(progress.fraction * 100).round()}%'
                : '${progress.page} / ${progress.pages} 页';
            return Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: palette.ink.withValues(alpha: .76),
                    ),
                  ),
                ),
                if (_aiWorkbenchAvailable)
                  Tooltip(
                    message: 'AI 工作台',
                    child: TextButton(
                      onPressed: _openAiWorkbench,
                      style: TextButton.styleFrom(foregroundColor: palette.ink),
                      child: const Text('AI'),
                    ),
                  ),
                IconButton(
                  tooltip: _autoRunning ? '停止自动阅读' : '阅读菜单',
                  iconSize: 20,
                  color: palette.ink,
                  onPressed: !_ready
                      ? null
                      : _autoRunning
                      ? _stopAutomation
                      : _toggleControls,
                  icon: Icon(
                    _autoRunning
                        ? Icons.pause_circle_outline
                        : Icons.more_horiz,
                  ),
                ),
                Expanded(child: _readerFooterRight(palette)),
              ],
            );
          },
        ),
      ),
    ),
  );

  Widget _menu(ReaderPalette palette) => Material(
    color: palette.paper,
    elevation: 4,
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 800),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ValueListenableBuilder<ReaderProgress>(
              valueListenable: _progress,
              builder: (context, progress, _) {
                if (_ready && _images.isNotEmpty) {
                  return _comicProgress(progress, palette);
                }
                final value = _seeking ?? progress.fraction;
                return Row(
                  children: [
                    const SizedBox(width: 16),
                    Text(
                      '${_index + 1}/${_chapters.length} 章',
                      style: TextStyle(color: palette.ink, fontSize: 12),
                    ),
                    Expanded(
                      child: Slider(
                        value: value,
                        label: '${(value * 100).round()}%',
                        activeColor: palette.accent,
                        onChanged: (value) => _update(() => _seeking = value),
                        onChangeEnd: (value) {
                          _update(() => _seeking = null);
                          _viewport.currentState?.jump(value);
                        },
                      ),
                    ),
                    Text(
                      '${(value * 100).round()}%',
                      style: TextStyle(color: palette.ink, fontSize: 12),
                    ),
                    const SizedBox(width: 16),
                  ],
                );
              },
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                IconButton(
                  tooltip: '上一章',
                  icon: const Icon(Icons.skip_previous_outlined),
                  onPressed: _canCross(-1)
                      ? () => _cross(-1, lastPage: false)
                      : null,
                ),
                IconButton(
                  focusNode: _contentsFocus,
                  tooltip: '章节目录',
                  icon: const Icon(Icons.list_alt_outlined),
                  onPressed: _showChapters,
                ),
                if (_ready && _images.isEmpty && _text.isNotEmpty)
                  IconButton(
                    tooltip: '章内查找',
                    icon: const Icon(Icons.search),
                    onPressed: _showFind,
                  ),
                if (_canSpeak)
                  IconButton(
                    tooltip: '从当前位置朗读',
                    icon: const Icon(Icons.record_voice_over_outlined),
                    onPressed: () => _startSpeech(_progress.value.offset ?? 0),
                    onLongPress: _quickSpeech,
                  ),
                IconButton(
                  tooltip: '阅读样式',
                  icon: const Icon(Icons.format_size_outlined),
                  onPressed: _settings,
                ),
                IconButton(
                  tooltip: _canCheckEnd ? '检测更新' : '下一章',
                  icon: Icon(
                    _canCheckEnd ? Icons.refresh : Icons.skip_next_outlined,
                  ),
                  onPressed: _canCross(1) || _canCheckEnd
                      ? () => _cross(1, lastPage: false)
                      : null,
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}
