import '../../../core/platform/foreground_workload.dart';
import 'dart:async';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/network/cancellation_token.dart';
import '../../../core/network/network_target_policy.dart';
import '../../../core/platform/platform_services.dart';
import '../../settings/data/model_scene_bindings.dart';
import '../application/book_model_authorization.dart';
import '../application/book_question_search.dart';
import '../application/book_reading_assistant.dart';
import '../data/local_book.dart';
import '../data/local_book_library.dart';
import '../data/local_pdf_document.dart';
import '../data/books_repository.dart';
import '../data/pdf_text_permissions.dart';
import '../data/rich_book.dart';
import '../data/reading_marks_store.dart';
import '../data/book_creative_drafts.dart';
import '../data/book_site_check.dart';
import '../domain/book.dart';
import '../domain/book_question_answer.dart';
import '../domain/book_text_version.dart';
import '../domain/pdf_reading_anchor.dart';
import '../domain/reading_mark.dart';
import '../domain/rich_document_access.dart';
import 'pdf_reader_search.dart';
import 'pdf_reading_marks.dart';
import 'rich_document_notes.dart';
import 'reading_mark_tools.dart';
import 'book_creative_dialog.dart';
import 'book_configured_request_dialog.dart';
import 'book_configured_translation_flow.dart' show canDispatchBookModelWork;
import 'book_model_preflight_dialog.dart';
import 'book_question_search_page.dart';
import 'reader_style.dart';
import 'reader_automation.dart';
import 'reader_input.dart';
import 'reader_system_ui.dart';
import 'reader_safe_area.dart';
import 'vertical_book_text.dart';
import 'epub_contents_sheet.dart';
import 'epub_html_viewport.dart';
import '../data/epub_source.dart';

part 'rich_reader_actions.dart';
part 'rich_reader_epub_search.dart';
part 'rich_reader_controls.dart';
part 'rich_reader_creative.dart';
part 'rich_reader_question.dart';
part 'rich_reader_question_search.dart';
part 'rich_reader_pdf_question.dart';

typedef RichCreativeAdoption =
    Future<bool> Function(
      BuildContext context,
      RichTextEdit edit,
      void Function() check,
    );

class RichReaderPage extends StatefulWidget {
  const RichReaderPage({
    super.key,
    required this.repository,
    required this.book,
    required this.file,
    this.initial,
    this.platform,
    this.document,
    this.documentChanges,
    this.preparedSections,
    this.pdfEdition,
    this.adoptDraft,
    this.editionLabel,
  });
  final BooksRepository repository;
  final Book book;
  final File file;
  final BookChapter? initial;
  final PlatformServices? platform;
  final RichDocumentAccess? document;
  final Listenable? documentChanges;
  final List<RichSection>? preparedSections;
  final ({String id, Uint8List bytes})? pdfEdition;
  final RichCreativeAdoption? adoptDraft;
  final String? editionLabel;
  @override
  State<RichReaderPage> createState() => _RichReaderState();
}

class _RichReaderState extends State<RichReaderPage>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  GlobalKey<VerticalBookTextState> _vertical = GlobalKey();
  GlobalKey<EpubHtmlViewportState> _html = GlobalKey();
  EpubSource? _epubSource;
  ReadingRange? _publicationQuestionHighlight;
  int? _sourceOffset, _restoreSourceOffset;
  double _restoreFraction = 0;
  int _initialVerticalPage = 0;
  int _epubLinkRevision = 0;
  int _pageCount = 0, _pageNumber = 1;
  bool _selecting = false;
  bool _touchSelection = false;
  final _readingFocus = FocusNode(debugLabel: '电子书');
  final _searchFocus = FocusNode(debugLabel: '电子书搜索');

  bool get _verticalLayout =>
      !_isPdf && !_horizontal && _sections?[_index].vertical == true;
  late final _markStore = ReadingMarksStore(
    widget.repository.store,
    widget.book,
    _markAllowed,
  );
  List<ReadingMark> _marks = const [];
  bool _horizontal = false;
  late String _policySnapshot;
  bool _validated = false;
  final _pdf = PdfViewerController();
  PdfReadingAnchor? _pdfAnchor;
  bool _restoringPdf = false;
  int _pdfRevision = 0;
  _PdfPaper _pdfPaper = _PdfPaper.original;
  bool _retryAllowed = true, _openingLink = false;
  bool _pdfCanMark = false;
  late final _pdfMarks = PdfReadingMarks(_pdf, () => mounted && _markAllowed());
  late final _systemUi = ReaderSystemUi(widget.platform);
  PdfReaderSearch? _searcher;
  final _searchInput = TextEditingController();
  List<RichSection>? _sections;
  List<BookChapter> _chapters = [];
  List<PdfOutlineNode> _outline = [];
  ReaderPreferences _style = const ReaderPreferences();
  int _index = 0;
  String? _error;
  String _query = '';
  final _epubIndex = <int, EpubSearchText>{};
  List<_EpubMatch> _epubMatches = [];
  int _epubSearchRevision = 0;
  int? _activeMatch;
  Timer? _searchDebounce;
  bool _findingEpub = false;
  String _selection = '';
  bool _controls = false, _auto = false;
  bool _configuring = false;
  Timer? _saveTimer;
  late final _releaseReading = ForegroundWorkload.instance.beginReading();
  late final _automation = ReaderAutomation(this, _advanceAutomatically);
  double? _resumeOffset;
  double _lastScrollOffset = 0, _scrollFraction = 0;
  int _verticalPage = 0;
  bool get _isPdf => widget.file.path.toLowerCase().endsWith('.pdf');
  bool get _ready =>
      _validated && _error == null && (!_isPdf || _searcher != null);
  String get _positionKey => 'rich_position_${widget.book.id}';
  bool get _bookAllowed => widget.document == null
      ? widget.repository.bookAllowed(widget.book)
      : widget.repository.localBookPolicyAllowed(widget.book);

  void _update(VoidCallback change) => setState(change);

  @override
  void initState() {
    super.initState();
    widget.repository.onReaderOpened?.call(null);
    _releaseReading;
    WidgetsBinding.instance.addObserver(this);
    _policySnapshot = bookSitePolicySnapshot(widget.repository.policy);
    widget.repository.policy.addListener(_onPolicyChanged);
    if (widget.document != null) {
      widget.repository.store.vault.addListener(_onPolicyChanged);
    } else {
      widget.repository.moduleChanges.addListener(_onPolicyChanged);
    }
    _load();
  }

  bool get _continuous =>
      !_isPdf && !_verticalLayout && _style.mode == ReaderTurnMode.scroll;

  void _advanceAutomatically(double? seconds) {
    if (!_ready ||
        _controls ||
        _configuring ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    if (seconds == null || !_continuous) {
      if (seconds == null) {
        if (_isPdf) {
          _advancePdf();
        } else {
          _next(1);
        }
      }
      return;
    }
    _html.currentState?.advance(_style.scrollSpeed * seconds);
  }

  void _startAutomation() {
    if (!_ready || !_style.autoEnabled) return;
    _hideControls();
    if (!_auto) setState(() => _auto = true);
    _automation.start(scroll: _continuous, interval: _style.autoSeconds);
  }

  void _onPolicyChanged() {
    final next = bookSitePolicySnapshot(widget.repository.policy);
    if (next == _policySnapshot &&
        _bookAllowed &&
        widget.document?.isAllowed() != false) {
      return;
    }
    final moduleDisabled =
        widget.document == null &&
        !_bookAllowed &&
        widget.repository.localBookPolicyAllowed(widget.book);
    if (moduleDisabled) _save();
    _policySnapshot = next;
    _stop();
    _saveTimer?.cancel();
    _searcher?.resetTextSearch();
    _searchInput.clear();
    _clearEpubSearch();
    _epubIndex.clear();
    setState(() {
      _retryAllowed = false;
      _auto = false;
      _controls = false;
      _query = '';
      _error = moduleDisabled ? '阅读模块已停用' : '内容策略已变更，请退出后重新打开';
    });
  }

  Future<void> _load() async {
    try {
      final repository = widget.repository;
      final document = widget.document;
      final data = await repository.store.read(readerPreferencesKey);
      final position = await document?.loadPosition();
      final stored = document == null
          ? await repository.store.readBookValue(widget.book, _positionKey)
          : position == null
          ? null
          : {
              'index': position.index,
              'horizontal': position.horizontal,
              'verticalPage': position.verticalPage,
              'sourceOffset': position.sourceOffset,
              'offset': position.offset,
              'pdfAnchor': position.pdfAnchor?.toJson(),
            };
      final saved = document == null
          ? await repository.store.entry(widget.book)
          : null;
      final chapters =
          document?.chapters ?? saved?.chapters ?? const <BookChapter>[];
      if (chapters.isEmpty) throw const FormatException('电子书目录为空');
      final sections = await _sectionsForReading();
      if (!mounted || _error != null) return;
      if (sections != null && sections.length != chapters.length) {
        throw const FormatException('电子书文件与已导入目录不一致');
      }
      if (!await _contentAllowed(chapters, sections)) {
        if (mounted && _error == null) {
          setState(() {
            _retryAllowed = false;
            _error = '当前内容策略限制访问此书';
          });
        }
        return;
      }
      if (!mounted || _error != null) return;
      final storedIndex = stored is Map ? stored['index'] : stored;
      final selected = chapters.indexWhere(
        (chapter) => chapter.id == widget.initial?.id,
      );
      final index =
          (selected >= 0
                  ? selected
                  : storedIndex is int
                  ? storedIndex
                  : chapters.indexWhere((chapter) => chapter.id == saved?.last))
              .clamp(0, chapters.length - 1);
      var style = data is Map ? ReaderPreferences.fromJson(data) : _style;
      if (!await repository.readerFonts.ensure(style.family)) {
        style = style.copyWith(family: 'system');
      }
      if (!mounted || _error != null) return;
      setState(() {
        _validated = true;
        _chapters = chapters;
        _style = style;
        _sections = sections;
        if (sections != null) _epubSource = EpubSource(sections[index].html);
        _index = index;
        if (stored is Map) {
          final fraction =
              position?.fraction ??
              (saved?.last == chapters[index].id ? saved!.position : null);
          _restoreStoredPosition(stored, fraction);
        }
      });
      if (!_isPdf) unawaited(_refreshMarks());
      _systemUi.apply(_style.immersive);
      if (!_isPdf && _style.autoEnabled) _startAutomation();
    } on Exception {
      if (mounted && _error == null) {
        setState(() => _error = '无法打开电子书，文件可能损坏或格式不受支持');
      }
    }
  }

  void _restoreStoredPosition(Map stored, double? fraction) {
    _horizontal = stored['horizontal'] == true;
    if (stored['index'] != _index) return;
    _pdfAnchor = PdfReadingAnchor.decode(stored['pdfAnchor']);
    final anchor = decodeRichSourceOffset(stored['sourceOffset']);
    final source = _epubSource;
    if (anchor != null && source != null) {
      _restoreSourceOffset = _sourceOffset = anchor.clamp(
        0,
        source.text.length,
      );
    }
    if (stored['verticalPage'] case final int page) {
      _initialVerticalPage = _verticalPage = page.clamp(0, 100000);
    }
    if (stored['offset'] case final num offset) {
      _lastScrollOffset = _resumeOffset = offset.toDouble().clamp(0, 10000000);
    }
    if (fraction != null) _scrollFraction = fraction.clamp(0.0, 1.0);
  }

  Future<List<RichSection>?> _sectionsForReading() async {
    if (_isPdf) return null;
    return widget.preparedSections ??
        await readRichEpubOffThread(
          await readLocalBookBytes(widget.file),
          internalLinks: true,
          expectedDigest: widget.document?.questionSource?.digest,
        );
  }

  Future<bool> _contentAllowed(
    List<BookChapter> chapters,
    List<RichSection>? sections,
  ) async {
    final repository = widget.repository;
    // EPUB/PDF documents are local imports; remote content uses the guarded
    // online reader and must not be paired with an unrelated local file.
    if (widget.book.sourceId != 'local') return false;
    if (!_bookAllowed) return false;
    if (widget.document case final document?) {
      return document.isAllowed() &&
          (sections == null ||
              sections.every(
                (section) =>
                    repository.policy.textAllowed(section.title) &&
                    repository.policy.textAllowed(section.text),
              ));
    }
    for (final (index, chapter) in chapters.indexed) {
      if (!mounted || _error != null) return false;
      final cached = (await repository.offlineText(
        widget.book,
        chapter,
        CancellationToken(),
      )).body;
      if (cached == null ||
          !repository.policy.textAllowed(chapter.title) ||
          !repository.policy.textAllowed(cached)) {
        return false;
      }
      if (sections != null &&
          (!repository.policy.textAllowed(sections[index].title) ||
              !repository.policy.textAllowed(sections[index].text))) {
        return false;
      }
    }
    return _bookAllowed;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (_validated && ModalRoute.of(context)?.isCurrent == true) {
        _systemUi.apply(_style.immersive);
      }
    } else {
      _stop();
      _save();
    }
  }

  void _stop() {
    _automation.stop();
    if (_auto) setState(() => _auto = false);
  }

  void _epubProgress(int? offset, double pixels, double fraction) {
    if (!_ready) return;
    _sourceOffset = offset;
    _lastScrollOffset = pixels;
    _scrollFraction = fraction;
    final count =
        _vertical.currentState?.pageCount ?? _html.currentState?.pageCount ?? 0;
    final page = _vertical.currentState != null
        ? _verticalPage + 1
        : _html.currentState?.pageNumber ?? 1;
    if (_pageCount != count || _pageNumber != page || _controls) {
      setState(() {
        _pageCount = count;
        _pageNumber = page;
      });
    }
    _scheduleSave();
  }

  void _scheduleSave() {
    if (widget.document?.readOnly == true) return;
    _saveTimer ??= Timer(const Duration(seconds: 3), () {
      _saveTimer = null;
      _save();
    });
  }

  void _save() {
    if (!_ready ||
        _restoringPdf ||
        _index >= _chapters.length ||
        widget.document?.readOnly == true) {
      return;
    }
    final index = _isPdf && _pdf.isReady
        ? (_pdf.pageNumber ?? _index + 1) - 1
        : _index;
    final pdfAnchor = _isPdf ? _capturePdfAnchor(index) ?? _pdfAnchor : null;
    if (widget.document case final document?) {
      if (document.isAllowed()) {
        unawaited(
          document
              .savePosition((
                index: index,
                pdfAnchor: pdfAnchor,
                horizontal: _horizontal,
                verticalPage: _verticalPage,
                sourceOffset: _sourceOffset,
                offset: _lastScrollOffset,
                fraction: _scrollFraction,
              ))
              .onError((_, _) {}),
        );
      }
      return;
    }
    unawaited(
      widget.repository.store
          .saveRichPosition(
            widget.book,
            _chapters[index],
            index: index,
            pdfAnchor: pdfAnchor,
            horizontal: _horizontal,
            verticalPage: _verticalPage,
            sourceOffset: _sourceOffset,
            offset: _lastScrollOffset,
            fraction: _scrollFraction,
          )
          .onError((_, _) {}),
    );
  }

  void _hideControls() {
    if (!_controls) return;
    if (_searchFocus.hasFocus) _readingFocus.requestFocus();
    setState(() => _controls = false);
  }

  void _toggleControls() {
    _stop();
    if (_controls) {
      _hideControls();
    } else {
      if (_selection.isEmpty) ContextMenuController.removeAny();
      setState(() => _controls = true);
    }
  }

  void _next(int direction, {bool immediate = false}) {
    if (!_ready) return;
    final wasShowingResults = !_isPdf && _controls && _query.isNotEmpty;
    _hideControls();
    if (wasShowingResults) return;
    if (_isPdf) {
      final page = (_pdf.pageNumber ?? 1) + direction;
      if (page < 1 || page > _chapters.length) {
        _stop();
        return;
      }
      _clearSelection();
      _pdf.goToPage(pageNumber: page);
    } else if (_vertical.currentState case final viewport?) {
      viewport.turn(direction, immediate: immediate);
    } else {
      _html.currentState?.turn(direction, immediate: immediate);
    }
  }

  void _crossSection(int direction) {
    final next = _index + direction;
    if (next < 0 || next >= _sections!.length) {
      _stop();
      _readerNotice(direction < 0 ? '已到全书开头' : '已到全书结尾');
    } else {
      final hadSelection = _selection.isNotEmpty;
      _openSection(next, fraction: direction < 0 ? 1 : 0);
      if (hadSelection) _readerNotice('已离开选区所在章节');
    }
  }

  void _openSection(int index, {int? offset, double fraction = 0}) {
    if (!_ready) return;
    _hideControls();
    if (_index == index) {
      _seekEpub(fraction, offset: offset);
      return;
    }
    if (_selecting) _setSelecting(false);
    final continuous = _continuous;
    _saveTimer?.cancel();
    _saveTimer = null;
    setState(() {
      _index = index;
      _epubSource = EpubSource(_sections![index].html);
      _vertical = GlobalKey();
      _html = GlobalKey();
      _pageCount = 0;
      _pageNumber = 1;
      _initialVerticalPage = _verticalPage = 0;
      _lastScrollOffset = 0;
      _restoreFraction = _scrollFraction = fraction;
      _restoreSourceOffset = _sourceOffset = offset;
      _resumeOffset = null;
      _selection = '';
      _publicationQuestionHighlight = null;
    });
    if (_auto && continuous != _continuous) _startAutomation();
    _save();
  }

  void _seekEpub(double fraction, {int? offset}) {
    _stop();
    if (_vertical.currentState case final viewport?) {
      viewport.seek(fraction, offset: offset);
    } else if (_html.currentState case final viewport?) {
      viewport.seek(fraction, offset: offset);
    } else {
      setState(() {
        _resumeOffset = null;
        _restoreFraction = fraction;
        _restoreSourceOffset = offset;
      });
    }
  }

  void _switchLayout() {
    if (!_ready || _sections?[_index].vertical != true) return;
    _stop();
    _hideControls();
    setState(() {
      _horizontal = !_horizontal;
      _restoreSourceOffset = _sourceOffset;
      _restoreFraction = _scrollFraction;
      _resumeOffset = null;
      _selection = '';
    });
    _save();
  }

  Future<void> _contents() async {
    if (!_ready) return;
    _stop();
    final destination = await showModalBottomSheet<Object>(
      context: context,
      isScrollControlled: true,
      showDragHandle: !_isPdf,
      builder: (context) => AnimatedBuilder(
        animation: Listenable.merge([
          widget.repository.policy,
          widget.repository.store.vault,
        ]),
        builder: (context, _) {
          if (!_ready || widget.document?.isAllowed() == false) {
            return const Center(child: Text('内容策略已变更'));
          }
          if (!_isPdf) {
            return EpubContentsSheet(
              titles: [for (final section in _sections!) section.title],
              current: _index,
            );
          }
          return SizedBox(
            height: MediaQuery.sizeOf(context).height * .7,
            child: ListView(
              children: [
                if (_outline.isEmpty)
                  const ListTile(title: Text('此 PDF 没有目录，可按页浏览')),
                ..._outlineTiles(context, _outline),
              ],
            ),
          );
        },
      ),
    );
    if (!mounted || !_ready) return;
    if (destination is int) {
      if (destination != _index) {
        _openSection(destination);
      } else {
        _hideControls();
      }
    } else if (destination is PdfDest) {
      _hideControls();
      await _pdf.goToDest(destination);
    }
  }

  @override
  void dispose() {
    _releaseReading();
    _automation.dispose();
    _saveTimer?.cancel();
    _save();
    _pdf.removeListener(_pdfMoved);
    _searcher?.dispose();
    _searchInput.dispose();
    _searchFocus.dispose();
    _readingFocus.dispose();
    _searchDebounce?.cancel();
    widget.repository.policy.removeListener(_onPolicyChanged);
    widget.repository.moduleChanges.removeListener(_onPolicyChanged);
    if (widget.document != null) {
      widget.repository.store.vault.removeListener(_onPolicyChanged);
    }
    WidgetsBinding.instance.removeObserver(this);
    _systemUi.restore();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = _style.paper.palette(Theme.of(context).colorScheme);
    final toolbar = _controls || !_ready;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            _focusSearch,
        const SingleActivator(LogicalKeyboardKey.escape): _escapeReading,
        const SingleActivator(
          LogicalKeyboardKey.keyA,
          control: true,
          shift: true,
          includeRepeats: false,
        ): () =>
            _setSelecting(!_selecting),
      },
      child: ReaderWakeScope(
        active: _ready,
        child: Focus(
          focusNode: _readingFocus,
          autofocus: true,
          onKeyEvent: _readingKey,
          child: Scaffold(
            backgroundColor: _isPdf ? null : palette.paper,
            body: ReaderSafeArea(
              preferences: _style,
              forceTop: !_ready,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (!_isPdf)
                    Positioned.fill(
                      child: ReaderPaperSurface(
                        palette: palette,
                        texture: _style.texture,
                      ),
                    ),
                  Builder(
                    builder: (context) => _readerContent(context, palette),
                  ),
                  if (toolbar)
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: _readerToolbar(),
                    ),
                  if (_selecting && !toolbar)
                    Positioned(
                      top: 0,
                      right: 12,
                      child: FilledButton.tonal(
                        onPressed: () => _setSelecting(false),
                        child: const Text('完成选择'),
                      ),
                    ),
                  if (_ready && (!_isPdf || _controls || !_style.immersive))
                    Positioned(
                      bottom: 0,
                      left: 0,
                      right: 0,
                      child: Material(
                        elevation: 2,
                        child: SafeArea(
                          top: false,
                          child: _isPdf ? _footerBar() : _epubMenu(palette),
                        ),
                      ),
                    ),
                  if (_isPdf && _ready && _style.immersive && !_controls)
                    _readingStatus(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _readerToolbar() => Material(
    elevation: 2,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        LayoutBuilder(
          builder: (_, constraints) =>
              _readerAppBar(constraints.maxWidth < 480),
        ),
        if (_controls && _ready)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 12, 8),
            child: _searchBar(),
          ),
      ],
    ),
  );

  Widget _readerContent(BuildContext context, ReaderPalette palette) {
    if (_error case final message?) return _openError(message);
    if (!_validated) return const Center(child: CircularProgressIndicator());
    final viewport = Listener(
      onPointerDown: (event) {
        _touchSelection = event.kind == PointerDeviceKind.touch;
        _stop();
      },
      onPointerSignal: (_) => _stop(),
      child: _isPdf
          ? ColorFiltered(colorFilter: _pdfPaper.filter, child: _pdfView())
          : ReaderTapZones(
              horizontal: _style.mode.horizontal,
              reverse: _verticalLayout && _style.mode.horizontal,
              selecting: _selecting,
              mouseBodyInset: (width) => _verticalLayout
                  ? _style.margin
                  : readerBodyInset(width, _style.margin),
              mouseTopGutter: 8,
              mouseBottomGutter: 48,
              handleTrackpad: !_verticalLayout && !_continuous,
              turnOnWheel: (direction) => _verticalLayout
                  ? _style.mode != ReaderTurnMode.scroll
                  : _html.currentState?.turnOnWheel(direction) == true,
              prioritizeWheel: _verticalLayout && _style.mode.horizontal,
              tapRevision: () => _epubLinkRevision,
              selectionActive: () => _selection.isNotEmpty,
              onEndSelection: _endEpubSelectionForTurn,
              onTurn: _manualTurn,
              onWheelTurn: (direction) =>
                  _manualTurn(direction, immediate: true),
              onMenu: _toggleControls,
              child: Padding(
                padding: EdgeInsets.only(
                  top: 8,
                  bottom:
                      MediaQuery.paddingOf(context).bottom +
                      (_activeMatch != null && !_controls ? 96 : 48),
                ),
                child: _epub(palette),
              ),
            ),
    );
    if (_isPdf || !_controls || _query.isEmpty) {
      return Stack(fit: StackFit.expand, children: [viewport]);
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        viewport,
        Material(
          color: palette.paper,
          child: Padding(
            padding: EdgeInsets.only(
              top: MediaQuery.paddingOf(context).top + kToolbarHeight + 64,
              bottom: MediaQuery.paddingOf(context).bottom + 100,
            ),
            child: _searchResults(),
          ),
        ),
      ],
    );
  }

  void _endEpubSelectionForTurn() {
    if (_selecting) {
      _setSelecting(false);
    } else if (_selection.isNotEmpty) {
      _clearSelection();
    }
  }

  void _manualTurn(int direction, {bool immediate = false}) {
    _stop();
    if (!_isPdf) _endEpubSelectionForTurn();
    _next(direction, immediate: immediate);
  }

  Widget _navigationButton(int direction, {bool tonal = false}) {
    final label = _isPdf
        ? (direction < 0 ? '上一页' : '下一页')
        : (direction < 0 ? '上一章' : '下一章');
    final icon = Icon(
      _isPdf
          ? (direction < 0 ? Icons.chevron_left : Icons.chevron_right)
          : (direction < 0
                ? Icons.skip_previous_outlined
                : Icons.skip_next_outlined),
    );
    final target = _index + direction;
    final action = !_ready || target < 0 || target >= _chapters.length
        ? null
        : () {
            if (_isPdf) {
              _manualTurn(direction);
            } else {
              _stop();
              _openSection(target);
            }
          };
    return tonal
        ? IconButton.filledTonal(tooltip: label, icon: icon, onPressed: action)
        : IconButton(tooltip: label, icon: icon, onPressed: action);
  }

  Widget _readingStatus() => Positioned(
    bottom: 0,
    left: 0,
    right: 0,
    child: SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _navigationButton(-1, tonal: true),
            _pageLabel(),
            IconButton.filledTonal(
              tooltip: _auto ? '停止自动阅读' : '阅读菜单',
              icon: Icon(_auto ? Icons.pause : Icons.more_horiz),
              onPressed: _auto ? _stop : _toggleControls,
            ),
            _navigationButton(1, tonal: true),
          ],
        ),
      ),
    ),
  );

  Widget _pageLabel() => Material(
    color: Theme.of(
      context,
    ).colorScheme.surfaceContainer.withValues(alpha: .86),
    borderRadius: BorderRadius.circular(12),
    child: InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: _jumpToPdfPage,
      child: Tooltip(
        message: '跳转页码',
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Text('${_index + 1} / ${_chapters.length}'),
        ),
      ),
    ),
  );

  Future<void> _settings() async {
    final wasRunning = _auto;
    final wasEnabled = _style.autoEnabled;
    _configuring = true;
    _stop();
    if (_isPdf ||
        await showReaderQuickStyle(context, _style, _applyStyle) == true) {
      if (mounted && _ready) {
        await showReaderSettings(
          context,
          _style,
          _applyStyle,
          fontStore: widget.repository.readerFonts,
          rich: true,
          pdf: _isPdf,
          verticalEpub: _verticalLayout,
        );
      }
    }
    _configuring = false;
    if (mounted && _ready) {
      if (_style.autoEnabled && (wasRunning || !wasEnabled)) _startAutomation();
      try {
        await widget.repository.store.write(
          readerPreferencesKey,
          _style.toJson(),
        );
      } on Exception {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('阅读设置保存失败，请重试')));
        }
      }
    }
  }

  PdfDocumentRef _pdfEditionRef(String revision, Uint8List bytes) {
    final source = '${widget.book.uri.path}#版-$revision';
    return PdfDocumentRefByLoader(
      (_) => openLocalPdfBytes(
        bytes,
        sourceName: source,
        useProgressiveLoading: true,
      ),
      key: PdfDocumentRefKey(source),
    );
  }

  Widget _pdfView() => PdfViewer(
    switch (widget.pdfEdition) {
      null => PdfDocumentRefFile(
        widget.file.path,
        passwordProvider: widget.document?.password == null
            ? null
            : _pdfPassword,
      ),
      final edition => _pdfEditionRef(edition.id, edition.bytes),
    },
    key: ValueKey(_pdfRevision),
    controller: _pdf,
    initialPageNumber: _index + 1,
    params: PdfViewerParams(
      backgroundColor: _pdfPaper == _PdfPaper.night
          ? const Color(0xFF18191B)
          : Colors.grey,
      onDocumentLoadFinished: (_, succeeded) {
        if (mounted && !succeeded && _error == null) {
          setState(
            () => _error = _passwordTried
                ? '无法打开 PDF，请核对密码或文件完整性'
                : '无法打开 PDF，文件可能已损坏、加密或无法读取',
          );
        }
      },
      onViewerReady: _pdfReady,
      onGeneralTap: (context, controller, details) {
        if (!_ready ||
            _selecting ||
            details.type != PdfViewerGeneralTapType.tap ||
            _pdf.textSelectionDelegate.hasSelectedText) {
          return false;
        }
        _toggleControls();
        return false;
      },
      onPageChanged: (page) {
        if (mounted && _ready && page != null) {
          setState(() {
            _index = page - 1;
            _pdfAnchor = _capturePdfAnchor(_index);
          });
          _save();
        }
      },
      pagePaintCallbacks: [
        if (_searcher != null) _searcher!.pageTextMatchPaintCallback,
        if (_pdfCanMark) _pdfMarks.paint,
      ],
      customizeContextMenuItems: _pdfSelectionMenu,
      onKey: (_, key, isRealKeyPress) => _pdfPermissionKey(key, isRealKeyPress),
      textSelectionParams: PdfTextSelectionParams(
        enabled: _pdfCanMark,
        onTextSelectionChange: (selection) =>
            _trackTouchSelection(selection.hasSelectedText),
      ),
      linkHandlerParams: PdfLinkHandlerParams(onLinkTap: _pdfLink),
    ),
  );

  bool _passwordTried = false;
  String? _pdfPassword() {
    if (_passwordTried || widget.document?.isAllowed() != true) return null;
    _passwordTried = true;
    return widget.document?.password;
  }

  Future<void> _pdfReady(
    PdfDocument document,
    PdfViewerController controller,
  ) async {
    if (!mounted || _error != null) return;
    if (document.pages.length != _chapters.length) {
      setState(() => _error = 'PDF 页数与已导入目录不一致');
      return;
    }
    final anchor = _pdfAnchor;
    if (anchor != null) {
      _restoringPdf = true;
      await _jumpPdf(_index, anchor);
      _restoringPdf = false;
      if (!mounted || _error != null) return;
    }
    _pdf.addListener(_pdfMoved);
    setState(() {
      final access = widget.document;
      _searcher ??= access == null
          ? LegacyPdfReaderSearch(controller)
          : PublicationPdfSearch(controller, access.isAllowed);
      _index = (controller.pageNumber ?? _index + 1) - 1;
      _pdfCanMark = pdfAllowsTextCopy(document.permissions);
    });
    _pdfMoved();
    if (_style.autoEnabled && !_auto) _startAutomation();
    if (_pdfCanMark) unawaited(_refreshMarks());
    try {
      final outline = await document.loadOutline();
      if (mounted && _ready) setState(() => _outline = outline);
    } on Exception {
      // Page navigation and search are available without an outline.
    }
  }

  Widget _footerBar() => Row(
    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
    children: [
      _navigationButton(-1),
      _pageLabel(),
      IconButton(
        tooltip: '阅读菜单',
        onPressed: _toggleControls,
        icon: const Icon(Icons.more_horiz),
      ),
      _navigationButton(1),
    ],
  );

  void _applyStyle(ReaderPreferences settings) {
    if (!mounted || !_ready) return;
    if (settings.immersive != _style.immersive) {
      _systemUi.apply(settings.immersive);
    }
    setState(() {
      _style = settings;
      if (!_isPdf) {
        _restoreSourceOffset = _sourceOffset;
        _restoreFraction = _scrollFraction;
        _resumeOffset = null;
      }
    });
  }

  Widget _epubMenu(ReaderPalette palette) {
    return Material(
      color: palette.paper,
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 800),
          child: _controls
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _EpubSeekBar(
                      label: _epubProgressLabel,
                      fraction: _scrollFraction,
                      pages: _pageCount,
                      color: palette.accent,
                      onSeek: _seekEpub,
                    ),
                    Wrap(
                      alignment: WrapAlignment.center,
                      children: [
                        _navigationButton(-1),
                        _epubPageButton(-1),
                        IconButton(
                          tooltip: '章节目录',
                          icon: const Icon(Icons.list_alt_outlined),
                          onPressed: _contents,
                        ),
                        IconButton(
                          tooltip: '阅读样式',
                          icon: const Icon(Icons.format_size_outlined),
                          onPressed: _settings,
                        ),
                        IconButton(
                          tooltip: '收起阅读菜单',
                          icon: const Icon(Icons.expand_more),
                          onPressed: _hideControls,
                        ),
                        _navigationButton(1),
                        _epubPageButton(1),
                      ],
                    ),
                  ],
                )
              : _activeMatch != null
              ? _matchNavigation(palette)
              : _epubFooter(palette),
        ),
      ),
    );
  }

  Widget _epubFooter(ReaderPalette palette) => Row(
    children: [
      Expanded(
        child: Padding(
          padding: const EdgeInsets.only(left: 15),
          child: Text(
            _style.status ? _epubProgressLabel : '',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: palette.ink),
          ),
        ),
      ),
      _epubPageButton(-1),
      IconButton(
        tooltip: _auto ? '停止自动阅读' : '阅读菜单',
        icon: Icon(_auto ? Icons.pause_circle_outline : Icons.more_horiz),
        color: palette.ink,
        onPressed: _auto ? _stop : _toggleControls,
      ),
      _epubPageButton(1),
      const Spacer(),
    ],
  );

  Widget _epubPageButton(int direction) => IconButton(
    tooltip: direction < 0 ? '上一页' : '下一页',
    visualDensity: VisualDensity.compact,
    onPressed: () => _manualTurn(direction),
    icon: Icon(direction < 0 ? Icons.chevron_left : Icons.chevron_right),
  );

  String get _epubProgressLabel =>
      '${_index + 1}/${_chapters.length} 章'
      '${_pageCount == 0 ? '' : ' · $_pageNumber/$_pageCount 页'}';

  int _textBoundary(String text, int offset) {
    if (offset > 0 &&
        offset < text.length &&
        text.codeUnitAt(offset) >= 0xDC00 &&
        text.codeUnitAt(offset) <= 0xDFFF &&
        text.codeUnitAt(offset - 1) >= 0xD800 &&
        text.codeUnitAt(offset - 1) <= 0xDBFF) {
      return offset - 1;
    }
    return offset;
  }

  bool get _verticalLayoutAvailable => _sections?[_index].vertical == true;

  Widget _epub(ReaderPalette palette) {
    final source = _epubSource;
    if (source == null) return const Center(child: CircularProgressIndicator());
    if (_verticalLayout) {
      return Padding(
        padding: EdgeInsets.fromLTRB(_style.margin, 8, _style.margin, 22),
        child: VerticalBookText(
          key: _vertical,
          text: source.text,
          html: source.htmlContent,
          source: source,
          highlight: _activeEpubRange ?? _publicationQuestionHighlight,
          highlightParts: _activeEpubParts,
          selecting: _selecting,
          initialPage: _initialVerticalPage,
          sourceOffset: _restoreSourceOffset,
          marks: _visibleMarks(source),
          selectionMenu: _epubSelectionMenu,
          onSelectionChanged: _epubSelectionChanged,
          initialFraction: _restoreFraction,
          mode: _style.mode,
          animate: _style.animate,
          palette: palette,
          onProgress: (page, offset, fraction) {
            _verticalPage = page;
            _epubProgress(offset, 0, fraction);
          },
          style: _style.bodyStyle.copyWith(color: palette.ink),
          onBoundary: _crossSection,
          onTapUrl: _epubLink,
        ),
      );
    }
    return EpubHtmlViewport(
      key: _html,
      source: source,
      marks: _visibleMarks(source),
      highlight: _activeEpubRange ?? _publicationQuestionHighlight,
      highlightParts: _activeEpubParts,
      selecting: _selecting,
      preferences: _style,
      palette: palette,
      sourceOffset: _restoreSourceOffset,
      legacyPixels: _resumeOffset,
      initialFraction: _restoreFraction,
      onProgress: _epubProgress,
      onBoundary: _crossSection,
      onSelectionChanged: _epubSelectionChanged,
      selectionMenu: _epubSelectionMenu,
      onLink: _epubLink,
    );
  }

  bool _epubLink(String url) {
    if (!_canAccessReader || _selecting) return true;
    final link = Uri.tryParse(url);
    if (link == null) return true;
    _epubLinkRevision++;
    if (link.scheme == 'https' || link.scheme == 'http') {
      unawaited(_openExternalLink(link));
      return true;
    }
    final index = url.startsWith('#')
        ? _index
        : link.scheme == 'epub-section'
        ? int.tryParse(link.path)
        : null;
    if (index == null || index < 0 || index >= _chapters.length) return true;
    final source = index == _index
        ? _epubSource!
        : EpubSource(_sections![index].html);
    final target = link.hasFragment ? source.destinations[link.fragment] : 0;
    if (target != null) {
      _openSection(index, offset: target);
    } else {
      _readerNotice('找不到链接目标');
    }
    return true;
  }

  bool _markAllowed() =>
      _ready &&
      widget.document?.readOnly != true &&
      (!_isPdf || _pdfCanMark) &&
      _bookAllowed &&
      widget.document?.isAllowed() != false &&
      (!widget.repository.store.vault.isPrivate(widget.book.id) ||
          widget.repository.store.vault.unlocked);

  List<ReadingMark> _visibleMarks(EpubSource source) => [
    for (final mark in _marks)
      if (mark.section == _index && mark.matches(source.text)) mark,
  ];

  Future<void> _refreshMarks() async {
    if (!_markAllowed()) return;
    try {
      final marks = await _markStore.load(digest: widget.book.uri.path);
      if (mounted && _markAllowed()) {
        setState(
          () => _marks = [
            for (final mark in marks)
              if (widget.repository.policy.textAllowed(mark.quote)) mark,
          ],
        );
      }
      if (mounted && _markAllowed() && _isPdf) {
        _pdfMarks.marks = _marks;
        _pdf.invalidate();
      }
    } on Exception {
      if (mounted) _markError();
    }
  }

  void _markError() => ScaffoldMessenger.of(
    context,
  ).showSnackBar(const SnackBar(content: Text('无法读取或保存标注')));

  ReadingRange? get _selectedEpubRange =>
      _html.currentState?.selectedRange ??
      _vertical.currentState?.selectedRange;

  ReadingMark? _selectedMark() {
    if (!_markAllowed()) return null;
    final range = _selectedEpubRange;
    final source = _epubSource?.text;
    if (source == null ||
        range == null ||
        range.start < 0 ||
        range.end <= range.start ||
        range.end > source.length ||
        range.end - range.start > 1200) {
      return null;
    }
    final quote = source.substring(range.start, range.end);
    if (!widget.repository.policy.textAllowed(quote)) return null;
    final draft = ReadingMark(
      digest: widget.book.uri.path,
      section: _index,
      range: range,
      quote: quote,
    );
    return _marks
            .where((item) => item.identity == draft.identity)
            .firstOrNull ??
        draft;
  }

  Listenable get _markPolicy => Listenable.merge([
    widget.repository.policy,
    widget.repository.store.vault,
  ]);

  Future<void> _editMark(ReadingMark initial, [ReadingMarkStyle? style]) async {
    bool allowed() =>
        _markAllowed() &&
        initial.digest == widget.book.uri.path &&
        widget.repository.policy.textAllowed(initial.quote);
    if (!allowed()) return;
    try {
      _stop();
      final mark = style == null
          ? await editReadingMark(
              context,
              initial,
              policy: _markPolicy,
              allowed: allowed,
            )
          : initial.copyWith(style: style);
      if (!mounted || mark == null || !allowed()) return;
      await _markStore.save(mark);
      if (mounted) await _refreshMarks();
    } on Exception {
      if (mounted) _markError();
    }
  }

  Future<void> _showMarks() async {
    if (!_markAllowed()) return;
    _stop();
    final mark = await showReadingMarks(
      context,
      initial: _marks,
      save: _markStore.save,
      delete: _markStore.delete,
      location: (mark) => mark.section < _chapters.length
          ? _chapters[mark.section].title
          : '章节不可用',
      policy: _markPolicy,
      allowed: _markAllowed,
    );
    if (!mounted || !_markAllowed()) return;
    await _refreshMarks();
    if (!mounted ||
        !_markAllowed() ||
        mark == null ||
        mark.section >= _chapters.length) {
      return;
    }
    if (_isPdf) {
      await _pdfMarks.jump(mark);
      return;
    }
    final source = mark.section == _index
        ? _epubSource!
        : EpubSource(_sections![mark.section].html);
    if (mark.matches(source.text)) {
      _openSection(mark.section, offset: mark.range.start);
    }
  }

  void _pdfSelectionMenu(
    PdfViewerContextMenuBuilderParams params,
    List<ContextMenuButtonItem> items,
  ) {
    final selection = params.textSelectionDelegate;
    if (!_pdfCanMark || !_canAccessReader) {
      items.removeWhere(
        (item) =>
            item.type == ContextMenuButtonType.copy ||
            item.type == ContextMenuButtonType.selectAll,
      );
      return;
    }
    var copy = items.indexWhere(
      (item) => item.type == ContextMenuButtonType.copy,
    );
    if (selection.hasSelectedText) {
      final action = ContextMenuButtonItem(
        type: ContextMenuButtonType.copy,
        onPressed: () {
          params.dismissContextMenu();
          unawaited(_copyPdfSelection(selection));
        },
      );
      if (copy < 0) {
        items.insert(0, action);
        copy = 0;
      } else {
        items[copy] = action;
      }
    }
    if (!_markAllowed() ||
        !selection.hasSelectedText ||
        selection.isSelectingAllText) {
      return;
    }
    var insertion = copy < 0 ? 0 : copy + 1;
    if (_pdfQuestionItem(params) case final question?) {
      items.insert(insertion++, question);
    }
    final a = params.a;
    final b = params.b;
    if (a != null && b != null && a.page.pageNumber == b.page.pageNumber) {
      if (_verticalPdfSelectionItem(params) case final extensionItem?) {
        items.insert(insertion++, extensionItem);
      }
      final range = a.page.getRangeFromAB(a.index, b.index);
      if (range.text.isNotEmpty && range.text.length <= 1200) {
        final draft = ReadingMark(
          digest: widget.book.uri.path,
          section: range.pageNumber - 1,
          range: (start: range.start, end: range.end),
          quote: range.text,
        );
        final mark =
            _marks
                .where((item) => item.identity == draft.identity)
                .firstOrNull ??
            draft;
        items.insert(
          insertion++,
          ContextMenuButtonItem(
            label: '创意改写',
            onPressed: () {
              params.dismissContextMenu();
              unawaited(_openCreativeSelection(draft));
            },
          ),
        );
        final marks = readingMarkMenuItems((style) {
          params.dismissContextMenu();
          unawaited(_editMark(mark, style));
        });
        items.insertAll(insertion, marks);
        insertion += marks.length;
      }
    }
    final index = (params.a?.page.pageNumber ?? _index + 1) - 1;
    items.insert(
      insertion,
      ContextMenuButtonItem(
        label: '添加摘录',
        onPressed: () async {
          if (!_canAccessReader) return;
          final excerpt = await selection.getSelectedText();
          if (!mounted || !_ready || excerpt.isEmpty) return;
          await selection.clearTextSelection();
          if (mounted) await _notes(excerpt: excerpt, selectionIndex: index);
        },
      ),
    );
  }
}
