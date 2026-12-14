part of 'rich_reader_page.dart';

class _EpubSeekBar extends StatefulWidget {
  const _EpubSeekBar({
    required this.label,
    required this.fraction,
    required this.pages,
    required this.color,
    required this.onSeek,
  });

  final String label;
  final double fraction;
  final int pages;
  final Color color;
  final ValueChanged<double> onSeek;

  @override
  State<_EpubSeekBar> createState() => _EpubSeekBarState();
}

class _EpubSeekBarState extends State<_EpubSeekBar> {
  double? _draft;

  @override
  Widget build(BuildContext context) {
    final value = _draft ?? widget.fraction;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text('本章 ${(value * 100).round()}%'),
            ],
          ),
          Slider(
            value: value,
            divisions: widget.pages > 1 ? widget.pages - 1 : null,
            activeColor: widget.color,
            semanticFormatterCallback: (value) =>
                '本章 ${(value * 100).round()}%',
            onChangeStart: (value) => setState(() => _draft = value),
            onChanged: (value) {
              if (_draft == null) {
                widget.onSeek(value);
              } else {
                setState(() => _draft = value);
              }
            },
            onChangeEnd: (value) {
              setState(() => _draft = null);
              if (value != widget.fraction) widget.onSeek(value);
            },
          ),
        ],
      ),
    );
  }
}

enum _PdfPaper {
  original(ColorFilter.mode(Colors.transparent, BlendMode.dst)),
  night(ColorFilter.mode(Colors.transparent, BlendMode.dst)),
  warm(ColorFilter.mode(Color(0xFFFFE7C2), BlendMode.multiply)),
  dark(
    ColorFilter.matrix([
      -1,
      0,
      0,
      0,
      240,
      0,
      -1,
      0,
      0,
      240,
      0,
      0,
      -1,
      0,
      240,
      0,
      0,
      0,
      1,
      0,
    ]),
  );

  const _PdfPaper(this.filter);
  final ColorFilter filter;
}

enum _PdfDisplay {
  width('适合宽度'),
  page('适合整页'),
  actual('100%'),
  zoomIn('放大'),
  zoomOut('缩小'),
  thumbnails('页面缩略图'),
  rotation('旋转预览'),
  original('原色'),
  night('原色 · 深色背景'),
  warm('暖色'),
  dark('全页反色（含插图与选区）');

  const _PdfDisplay(this.label);
  final String label;
}

extension _RichReaderActions on _RichReaderState {
  bool get _canAccessReader =>
      _ready &&
      _bookAllowed &&
      widget.document?.isAllowed() != false &&
      (!widget.repository.store.vault.isPrivate(widget.book.id) ||
          widget.repository.store.vault.unlocked);

  void _readerNotice(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _clearSelection() {
    if (_isPdf && _pdf.isReady) {
      unawaited(_pdf.textSelectionDelegate.clearTextSelection());
    } else {
      _html.currentState?.clearSelection();
      _vertical.currentState?.clearSelection();
    }
    _selection = '';
  }

  bool? _pdfPermissionKey(LogicalKeyboardKey key, bool isRealKeyPress) {
    final keyboard = HardwareKeyboard.instance;
    if (!keyboard.isControlPressed && !keyboard.isMetaPressed) return null;
    if (key == LogicalKeyboardKey.keyA && (!_pdfCanMark || !_canAccessReader)) {
      return true;
    }
    if (key != LogicalKeyboardKey.keyC) return null;
    if (isRealKeyPress && _pdf.isReady) {
      unawaited(_copyPdfSelection(_pdf.textSelectionDelegate));
    }
    return true;
  }

  Future<void> _copyPdfSelection(PdfTextSelectionDelegate selection) async {
    if (!_pdfCanMark ||
        !_canAccessReader ||
        !_pdf.isReady ||
        !selection.hasSelectedText) {
      return;
    }
    final document = _pdf.document;
    final text = await selection.getSelectedText();
    if (mounted &&
        _pdfCanMark &&
        _canAccessReader &&
        _pdf.isReady &&
        identical(_pdf.document, document) &&
        text.isNotEmpty) {
      await Clipboard.setData(ClipboardData(text: text));
    }
  }

  void _setSelecting(bool value, {bool preserveFocus = false}) {
    if (!_canAccessReader || value == _selecting) return;
    _stop();
    if (!value) _clearSelection();
    _hideControls();
    _update(() => _selecting = value);
    if (!preserveFocus) _readingFocus.requestFocus();
  }

  void _epubSelectionChanged(String value) {
    _selection = value;
    _trackTouchSelection(value.isNotEmpty);
  }

  Widget _epubSelectionMenu(
    BuildContext context,
    SelectableRegionState region,
  ) {
    final mark = _selectedMark();
    final questionRange = _publicationQuestionEntry ? _selectedEpubRange : null;
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: region.contextMenuAnchors,
      buttonItems: [
        ...region.contextMenuButtonItems.where(
          (item) => item.type == ContextMenuButtonType.copy,
        ),
        if (mark != null)
          ...readingMarkMenuItems((style) {
            region.hideToolbar();
            unawaited(_editMark(mark, style));
          }),
        if (mark != null)
          ContextMenuButtonItem(
            label: '创意改写',
            onPressed: () {
              region.hideToolbar();
              unawaited(_openCreativeSelection(mark));
            },
          ),
        if (questionRange != null)
          ContextMenuButtonItem(
            label: '选区问答',
            onPressed: () {
              region.hideToolbar();
              unawaited(_preparePublicationQuestion(questionRange));
            },
          ),
        if (_selection.isNotEmpty && _canAccessReader)
          ContextMenuButtonItem(
            label: '添加摘录',
            onPressed: () {
              final excerpt = _selection;
              final start = _selectedEpubRange?.start;
              region.clearSelection();
              region.hideToolbar();
              if (excerpt.isNotEmpty) {
                unawaited(_notes(excerpt: excerpt, selectionStart: start));
              }
            },
          ),
        ...region.contextMenuButtonItems.where(
          (item) => item.type != ContextMenuButtonType.copy,
        ),
      ],
    );
  }

  void _trackTouchSelection(bool selected) {
    if (!_canAccessReader || !_touchSelection || _selecting || !selected) {
      return;
    }
    unawaited(HapticFeedback.selectionClick());
    _setSelecting(true, preserveFocus: true);
  }

  ContextMenuButtonItem? _verticalPdfSelectionItem(
    PdfViewerContextMenuBuilderParams params,
  ) {
    const vertical = PdfTextDirection.vrtl;
    if (!_touchSelection ||
        params.a?.direction != vertical ||
        params.b?.direction != vertical) {
      return null;
    }
    final selection = params.textSelectionDelegate;
    final range = selection.textSelectionPointRange;
    if (range == null || range.start.text != range.end.text) return null;
    final page = range.end.text;
    final fragments = page.fragments;
    final index = fragments.indexWhere(
      (fragment) =>
          range.end.index >= fragment.index && range.end.index < fragment.end,
    );
    if (index < 0) return null;
    final current = fragments[index];
    final next = fragments
        .skip(index + 1)
        .where((fragment) => fragment.text.trim().isNotEmpty)
        .firstOrNull;
    if (next == null ||
        next.direction != vertical ||
        (next.bounds.left <= current.bounds.right &&
            next.bounds.right >= current.bounds.left)) {
      return null;
    }
    final text = page.fullText;
    final separator = text.substring(
      current.index + current.text.trimRight().length,
      next.index,
    );
    final end = next.index + next.text.trimRight().length;
    if (!separator.contains('\n') ||
        separator.trim().isNotEmpty ||
        end - range.start.index > 1200 ||
        !versionTextBoundary(text, range.start.index) ||
        !versionTextBoundary(text, end)) {
      return null;
    }
    return ContextMenuButtonItem(
      label: '扩选一列',
      onPressed: () async {
        final current = selection.textSelectionPointRange;
        if (!_markAllowed() ||
            current?.start != range.start ||
            current?.end != range.end) {
          return;
        }
        params.dismissContextMenu();
        await selection.setTextSelectionPointRange(
          PdfTextSelectionRange.fromPoints(
            range.start,
            PdfTextSelectionPoint(page, end - 1),
          ),
        );
      },
    );
  }

  void _escapeReading() {
    if (_selecting) {
      _setSelecting(false);
    } else if (_controls) {
      _hideControls();
    } else {
      _clearSelection();
    }
  }

  void _focusSearch() {
    if (!_canAccessReader || (_isPdf && widget.document?.searchable == false)) {
      return;
    }
    _stop();
    if (!_controls) _update(() => _controls = true);
    _searchFocus.requestFocus();
  }

  KeyEventResult _readingKey(FocusNode node, KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    if (event is KeyUpEvent ||
        !_ready ||
        _searchFocus.hasFocus ||
        keyboard.isAltPressed ||
        keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if ((key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.select) &&
        _readingFocus.hasPrimaryFocus) {
      if (event is KeyDownEvent) _toggleControls();
      return KeyEventResult.handled;
    }
    if (readerKeyDirection(
          key,
          reverse: _verticalLayout && _style.mode.horizontal,
        )
        case final direction?) {
      _manualTurn(direction);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.home || key == LogicalKeyboardKey.end) {
      final end = key == LogicalKeyboardKey.end;
      _stop();
      if (_isPdf) {
        unawaited(_pdf.goToPage(pageNumber: end ? _chapters.length : 1));
      } else {
        _openSection(_index, fraction: end ? 1 : 0);
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Widget _openError(String message) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.error_outline, size: 36),
          const SizedBox(height: 12),
          Text(message, textAlign: TextAlign.center),
          const SizedBox(height: 12),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 12,
            children: [
              if (_retryAllowed)
                FilledButton(onPressed: _retryReader, child: const Text('重试')),
              TextButton(
                onPressed: () => Navigator.maybePop(context),
                child: const Text('返回'),
              ),
            ],
          ),
        ],
      ),
    ),
  );

  void _retryReader() {
    if (!_retryAllowed ||
        _error == null ||
        !widget.repository.bookAllowed(widget.book) ||
        widget.document?.isAllowed() == false) {
      return;
    }
    _pdf.removeListener(_pdfMoved);
    _pdfAnchor = null;
    _restoringPdf = false;
    _searcher?.dispose();
    _searcher = null;
    _update(() {
      _error = null;
      _validated = false;
      _passwordTried = false;
      _pdfCanMark = false;
      _pdfRevision++;
    });
    unawaited(_load());
  }

  void _pdfLink(PdfLink link) {
    if (!_canAccessReader || _selecting) return;
    _stop();
    if (link.dest case final destination?) {
      unawaited(_pdf.goToDest(destination));
    } else if (link.url case final url?) {
      unawaited(_openExternalLink(url));
    }
  }

  Future<void> _openExternalLink(Uri url) async {
    bool allowed() => _canAccessReader && !widget.repository.policy.active;
    if (_openingLink || !_canAccessReader) return;
    if (!allowed()) {
      _readerNotice('当前内容策略限制打开文档外部链接');
      return;
    }
    try {
      const NetworkTargetPolicy().validateAccess(url, originalOrigin: false);
      final host = url.host.toLowerCase().replaceFirst(RegExp(r'\.$'), '');
      if (!host.contains('.') ||
          host.endsWith('.local') ||
          host.endsWith('.localhost')) {
        throw const FormatException('外部链接必须指向公开网站');
      }
    } on FormatException {
      _readerNotice('此链接地址不受支持');
      return;
    }
    _openingLink = true;
    _stop();
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('在系统浏览器打开链接？'),
          content: SingleChildScrollView(child: Text(url.toString())),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('打开'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true || !allowed()) return;
      if (!await launchUrl(url, mode: LaunchMode.externalApplication)) {
        _readerNotice('无法打开系统浏览器');
      }
    } on Exception {
      _readerNotice('无法打开系统浏览器');
    } finally {
      _openingLink = false;
    }
  }

  Future<void> _jumpToPdfPage() async {
    if (!_canAccessReader) return;
    _stop();
    final page = await showDialog<int>(
      context: context,
      builder: (context) {
        final form = GlobalKey<FormState>();
        int? target;
        void submit() {
          if (form.currentState?.validate() == true) {
            Navigator.pop(context, target);
          }
        }

        return AlertDialog(
          title: const Text('跳转页码'),
          content: Form(
            key: form,
            child: TextFormField(
              autofocus: true,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: InputDecoration(
                labelText: '页码',
                hintText: '1–${_chapters.length}',
              ),
              validator: (value) {
                target = int.tryParse(value ?? '');
                return target == null ||
                        target! < 1 ||
                        target! > _chapters.length
                    ? '请输入 1 到 ${_chapters.length} 之间的页码'
                    : null;
              },
              onFieldSubmitted: (_) => submit(),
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
    if (!mounted || page == null || !_canAccessReader) return;
    _hideControls();
    _readingFocus.requestFocus();
    await _pdf.goToPage(pageNumber: page);
  }

  Widget _pdfDisplayMenu() => PopupMenuButton<_PdfDisplay>(
    tooltip: 'PDF 显示',
    icon: const Icon(Icons.fit_screen_outlined),
    enabled: _ready,
    itemBuilder: (_) => [
      for (final item in _PdfDisplay.values)
        if (item.index < _PdfDisplay.original.index)
          PopupMenuItem(value: item, child: Text(item.label))
        else
          CheckedPopupMenuItem(
            value: item,
            checked: item.name == _pdfPaper.name,
            child: Text(item.label),
          ),
    ],
    onSelected: (item) {
      if (!_canAccessReader) return;
      _stop();
      final page = _pdf.pageNumber ?? _index + 1;
      switch (item) {
        case _PdfDisplay.width:
          unawaited(
            _pdf.goTo(_pdf.calcMatrixFitWidthForPage(pageNumber: page)),
          );
        case _PdfDisplay.page:
          unawaited(_pdf.goTo(_pdf.calcMatrixForFit(pageNumber: page)));
        case _PdfDisplay.actual:
          unawaited(_pdf.setZoom(_pdf.centerPosition, 1));
        case _PdfDisplay.zoomIn:
          unawaited(_pdf.zoomUp());
        case _PdfDisplay.zoomOut:
          unawaited(_pdf.zoomDown());
        case _PdfDisplay.thumbnails:
          unawaited(_showPdfThumbnails(page));
        case _PdfDisplay.rotation:
          unawaited(_showRotatedPdfPage(page));
        case _PdfDisplay.original:
        case _PdfDisplay.night:
        case _PdfDisplay.warm:
        case _PdfDisplay.dark:
          _update(() => _pdfPaper = _PdfPaper.values.byName(item.name));
      }
    },
  );

  Future<void> _showPdfThumbnails(int page) async {
    final selected = await _pdf.useDocument(
      (document) => showModalBottomSheet<int>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => FractionallySizedBox(
          heightFactor: .78,
          child: ListenableBuilder(
            listenable: _markPolicy,
            builder: (context, _) {
              if (!_canAccessReader) return const Center(child: Text('文档已锁定'));
              return GridView.builder(
                padding: const EdgeInsets.all(16),
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 170,
                  mainAxisExtent: 176,
                  crossAxisSpacing: 10,
                  mainAxisSpacing: 10,
                ),
                itemCount: _chapters.length,
                itemBuilder: (context, index) {
                  final number = index + 1;
                  return Card(
                    color: page == number
                        ? Theme.of(context).colorScheme.primaryContainer
                        : null,
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => Navigator.pop(context, number),
                      child: Column(
                        children: [
                          Expanded(
                            child: ColorFiltered(
                              colorFilter: _pdfPaper.filter,
                              child: PdfPageView(
                                document: document,
                                pageNumber: number,
                                maximumDpi: 80,
                              ),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.all(4),
                            child: Text('第 $number 页'),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ),
    );
    if (mounted && _canAccessReader && selected != null) {
      await _pdf.goToPage(pageNumber: selected);
    }
  }

  Future<void> _showRotatedPdfPage(int page) async {
    await _pdf.useDocument((document) {
      final original = document.pages[page - 1].rotation.index;
      var turns = 1;
      return showDialog<void>(
        context: context,
        builder: (_) => ListenableBuilder(
          listenable: _markPolicy,
          builder: (context, _) {
            if (!_canAccessReader) {
              return const AlertDialog(content: Text('文档已锁定'));
            }
            return StatefulBuilder(
              builder: (context, update) => Dialog.fullscreen(
                child: Scaffold(
                  appBar: AppBar(
                    leading: const CloseButton(),
                    title: Text('第 $page 页'),
                    actions: [
                      IconButton(
                        tooltip: '顺时针旋转 90°',
                        onPressed: () => update(() => turns = (turns + 1) % 4),
                        icon: const Icon(Icons.rotate_right),
                      ),
                    ],
                  ),
                  body: Center(
                    child: InteractiveViewer(
                      maxScale: 5,
                      child: ColorFiltered(
                        colorFilter: _pdfPaper.filter,
                        child: PdfPageView(
                          document: document,
                          pageNumber: page,
                          rotationOverride:
                              PdfPageRotation.values[(original + turns) % 4],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      );
    });
  }

  PdfReadingAnchor? _capturePdfAnchor(int index) {
    if (!_pdf.isReady || index < 0 || index >= _pdf.layout.pageLayouts.length) {
      return null;
    }
    final bounds = _pdf.layout.pageLayouts[index];
    if (bounds.isEmpty) return null;
    final center = _pdf.centerPosition;
    return PdfReadingAnchor(
      ((center.dx - bounds.left) / bounds.width).clamp(0, 1),
      ((center.dy - bounds.top) / bounds.height).clamp(0, 1),
      _pdf.currentZoom,
    );
  }

  void _pdfMoved() {
    if (!_ready || _restoringPdf || !_pdf.isReady) return;
    _pdfAnchor = _capturePdfAnchor((_pdf.pageNumber ?? _index + 1) - 1);
    _scheduleSave();
  }

  Future<void> _jumpPdf(int index, PdfReadingAnchor? anchor) async {
    if (!_pdf.isReady) return;
    final bounds = _pdf.layout.pageLayouts[index];
    if (anchor == null || bounds.isEmpty) {
      await _pdf.goToPage(pageNumber: index + 1);
      return;
    }
    final zoom = anchor.zoom.clamp(_pdf.minScale, _pdf.params.maxScale);
    final center = bounds.topLeft.translate(
      bounds.width * anchor.x,
      bounds.height * anchor.y,
    );
    await _pdf.goTo(
      _pdf.calcMatrixFor(center, zoom: zoom),
      duration: Duration.zero,
    );
  }

  void _advancePdf() {
    final visible = _pdf.visibleRect;
    final remaining = _pdf.documentSize.height - visible.bottom;
    if (remaining <= 1) {
      _stop();
      return;
    }
    final distance = (visible.height * .85).clamp(0.0, remaining);
    unawaited(
      _pdf.goTo(
        _pdf.calcMatrixFor(_pdf.centerPosition.translate(0, distance)),
        duration: const Duration(milliseconds: 420),
      ),
    );
  }

  RichDocumentAccess get _localNotes => RichDocumentAccess(
    chapters: _chapters,
    isAllowed: () => mounted && _canAccessReader,
    loadPosition: () async => null,
    savePosition: (_) async {},
    loadNotes: _loadLocalNotes,
    addNote: _addLocalNote,
    deleteNote: (id) => _changeLocalNotes(
      () => widget.repository.store.deleteAnnotation(widget.book, id),
    ),
  );

  Future<List<RichDocumentNote>> _loadLocalNotes() async {
    if (!mounted || !_canAccessReader) return [];
    final entries = await widget.repository.store.annotations(widget.book);
    if (!mounted || !_canAccessReader) return [];
    final indices = {
      for (final (i, chapter) in _chapters.indexed) chapter.id: i,
    };
    return [
      for (final entry in entries)
        if (entry['id'] case final String id)
          if (indices[entry['chapter']] case final int index)
            (
              id: id,
              index: index,
              fraction: switch (entry['position']) {
                final num value when value.isFinite => value.toDouble().clamp(
                  0,
                  1,
                ),
                _ => 0.0,
              },
              sourceOffset: decodeRichSourceOffset(entry['offset']),
              pdfAnchor: PdfReadingAnchor.decode(entry['pdfAnchor']),
              excerpt: entry['quote'] is String ? entry['quote'] as String : '',
              text: entry['note'] is String ? entry['note'] as String : '',
            ),
    ];
  }

  Future<void> _addLocalNote(
    RichDocumentNoteLocation location,
    String excerpt,
    String note,
  ) {
    final (:index, :fraction, :sourceOffset, :pdfAnchor) = location;
    final chapter = _chapters[index];
    final truncated = excerpt.substring(
      0,
      _textBoundary(excerpt, excerpt.length.clamp(0, 1200)),
    );
    return _changeLocalNotes(
      () => widget.repository.store.addAnnotation(widget.book, {
        'id': DateTime.now().microsecondsSinceEpoch.toString(),
        'chapter': chapter.id,
        'title': chapter.title,
        'position': fraction,
        'offset': ?sourceOffset,
        'pdfAnchor': ?pdfAnchor?.toJson(),
        'quote': truncated,
        'note': note,
      }),
    );
  }

  Future<void> _changeLocalNotes(Future<void> Function() change) {
    void requireAccess() {
      if (!mounted || !_canAccessReader) {
        throw const FormatException('文档已失去访问权限');
      }
    }

    final db = widget.repository.store.db;
    return db.atomic(() async {
      requireAccess();
      db.beforeCommit(requireAccess);
      await change();
    });
  }

  List<Widget> _outlineTiles(
    BuildContext context,
    List<PdfOutlineNode> nodes,
  ) => [
    for (final node in nodes)
      if (node.children.isEmpty)
        _outlineLink(context, node)
      else
        ExpansionTile(
          title: Text(node.title),
          initiallyExpanded: _outlineContainsPage(node, _index + 1),
          childrenPadding: const EdgeInsets.only(left: 16),
          children: [
            if (node.dest != null) _outlineLink(context, node, label: '跳到此节'),
            ..._outlineTiles(context, node.children),
          ],
        ),
  ];

  bool _outlineContainsPage(PdfOutlineNode node, int page) =>
      node.dest?.pageNumber == page ||
      node.children.any((child) => _outlineContainsPage(child, page));

  Widget _outlineLink(
    BuildContext context,
    PdfOutlineNode node, {
    String? label,
  }) => ListTile(
    title: Text(label ?? node.title),
    selected: node.dest?.pageNumber == _index + 1,
    onTap: node.dest == null ? null : () => Navigator.pop(context, node.dest),
  );

  Future<void> _notes({
    String excerpt = '',
    int? selectionIndex,
    int? selectionStart,
  }) async {
    final document = widget.document ?? _localNotes;
    if (!_ready ||
        !document.isAllowed() ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _stop();
    final index =
        selectionIndex ??
        (_isPdf ? (_pdf.pageNumber ?? _index + 1) - 1 : _index);
    final note = await showRichDocumentNotes(
      context,
      document,
      (
        index: index,
        fraction: _scrollFraction,
        sourceOffset: _isPdf
            ? null
            : excerpt.isEmpty
            ? _sourceOffset
            : selectionStart,
        pdfAnchor: _isPdf ? _capturePdfAnchor(index) : null,
      ),
      excerpt,
      pdf: _isPdf,
      policy: Listenable.merge([
        widget.repository.policy,
        widget.repository.store.vault,
      ]),
    );
    if (!mounted ||
        note == null ||
        !_ready ||
        !document.isAllowed() ||
        note.index < 0 ||
        note.index >= _chapters.length) {
      return;
    }
    if (_isPdf) {
      _hideControls();
      await _jumpPdf(note.index, note.pdfAnchor);
      return;
    }
    _openSection(
      note.index,
      offset: note.sourceOffset,
      fraction: note.fraction,
    );
  }
}
