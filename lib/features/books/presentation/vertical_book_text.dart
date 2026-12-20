import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'package:fwfh_svg/fwfh_svg.dart';
import '../domain/reading_mark.dart';
import 'epub_html_viewport.dart' show EpubHtmlFactory;
import '../data/epub_source.dart';
import 'reader_curl.dart';
import 'reader_input.dart';
import 'reading_mark_span.dart';
import 'reader_style.dart';
import 'vertical_epub_flow.dart';

/// Upright CJK columns flowing right to left, with intact mixed-content pages.
class VerticalBookText extends StatefulWidget {
  const VerticalBookText({
    super.key,
    required this.text,
    this.html,
    required this.style,
    required this.onBoundary,
    this.initialPage = 0,
    this.onPageChanged,
    this.onProgress,
    this.sourceOffset,
    this.initialFraction = 0,
    this.onTapUrl,
    this.mode = ReaderTurnMode.slide,
    this.palette,
    this.animate = true,
    this.marks = const [],
    this.selectionMenu,
    this.onSelectionChanged,
    this.source,
    this.highlight,
    this.highlightParts,
    this.selecting = false,
  });
  final String text;
  final String? html;
  final EpubSource? source;
  final TextStyle style;
  final ValueChanged<int> onBoundary;
  final int initialPage;
  final ValueChanged<int>? onPageChanged;
  final int? sourceOffset;
  final double initialFraction;
  final void Function(int page, int sourceOffset, double fraction)? onProgress;
  final bool Function(String)? onTapUrl;
  final ReaderTurnMode mode;
  final ReaderPalette? palette;
  final bool animate;
  final List<ReadingMark> marks;
  final ReadingRange? highlight;
  final List<ReadingRange>? highlightParts;
  final bool selecting;
  final Widget Function(BuildContext, SelectableRegionState)? selectionMenu;
  final ValueChanged<String>? onSelectionChanged;
  @override
  State<VerticalBookText> createState() => VerticalBookTextState();
}

class VerticalBookTextState extends State<VerticalBookText> {
  late final _pages = PageController(
    initialPage: widget.initialPage,
    keepPage: false,
  );
  late int _index = widget.initialPage;
  List<VerticalPage>? _layout;
  Size? _size;
  final _curl = GlobalKey<ReaderCurlState>();
  final _spans = ReadingMarkSpans();
  final _selectionArea = GlobalKey<SelectionAreaState>();
  var _layoutGeneration = 0;
  TextScaler? _scaler;
  bool _layoutPending = false;
  bool _hasSelection = false;

  ReadingRange? get selectedRange => _spans.selectedRange();
  int get pageCount => _layout?.length ?? 0;
  void clearSelection() =>
      _selectionArea.currentState?.selectableRegion.clearSelection();

  @override
  void initState() {
    super.initState();
    _spans.marks.value = widget.marks;
    _spans.highlights.value = widget.highlightParts ?? [?widget.highlight];
  }

  double _edgeDrag = 0;
  int? _stableOffset;
  bool _restoring = true;
  bool _useRequestedPosition = true;
  ({double fraction, int? offset})? _pendingSeek;
  int? _blockAnchor;
  BuildContext? _blockContext;

  bool _canTurn(int direction) {
    final next = _index + direction;
    return next >= 0 && next < (_layout?.length ?? 1);
  }

  void turn(int direction, {bool immediate = false}) {
    if (_restoring) return;
    if (!_canTurn(direction)) {
      widget.onBoundary(direction);
      return;
    }
    if (_curl.currentState case final curl?) {
      curl.turn(-direction, immediate: immediate);
    } else if (_pages.hasClients && widget.animate && !immediate) {
      _pages.animateToPage(
        _index + direction,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOutCubic,
      );
    } else if (_pages.hasClients) {
      _pages.jumpToPage(_index + direction);
    }
  }

  void seek(double fraction, {int? offset}) {
    final layout = _layout;
    if (_restoring || layout == null) {
      _pendingSeek = (fraction: fraction, offset: offset);
      return;
    }
    _showPage(_pageFor(layout, fraction, offset), anchor: offset);
  }

  int _pageFor(List<VerticalPage> layout, double fraction, int? anchor) =>
      anchor == null
      ? (fraction * (layout.length - 1)).round()
      : layout
            .lastIndexWhere((page) => page.offset <= anchor)
            .clamp(0, layout.length - 1);

  void _showPage(int page, {int? anchor}) {
    setState(() => _index = page);
    final wasRestoring = _restoring;
    _restoring = true;
    if (_pages.hasClients) _pages.jumpToPage(page);
    _restoring = wasRestoring;
    _report(page, preserve: anchor);
  }

  void _report(int page, {int? preserve}) {
    _index = page;
    final layout = _layout!;
    _stableOffset = preserve ?? layout[page].offset;
    _blockAnchor = layout[page].html == null ? null : preserve;
    if (_blockAnchor != null) _scheduleBlockReveal();
    widget.onPageChanged?.call(page);
    widget.onProgress?.call(
      page,
      _stableOffset!,
      layout.length < 2 ? 0 : page / (layout.length - 1),
    );
  }

  @override
  void didUpdateWidget(covariant VerticalBookText oldWidget) {
    super.didUpdateWidget(oldWidget);
    _spans.marks.value = widget.marks;
    _spans.highlights.value = widget.highlightParts ?? [?widget.highlight];
    if (oldWidget.text != widget.text ||
        oldWidget.html != widget.html ||
        oldWidget.style != widget.style) {
      _layout = null;
      _layoutPending = false;
      _layoutGeneration++;
    }
    if (_layout == null ||
        oldWidget.mode != widget.mode ||
        oldWidget.sourceOffset != widget.sourceOffset ||
        oldWidget.initialFraction != widget.initialFraction) {
      _restoring = true;
      _useRequestedPosition =
          widget.sourceOffset != null ||
          oldWidget.initialFraction != widget.initialFraction;
    }
  }

  @override
  void dispose() {
    _spans.dispose();
    _pages.dispose();
    super.dispose();
  }

  void _restore(List<VerticalPage> layout) {
    final anchor = _useRequestedPosition ? widget.sourceOffset : _stableOffset;
    final page = anchor != null || widget.initialFraction > 0
        ? _pageFor(layout, widget.initialFraction, anchor)
        : _index.clamp(0, layout.length - 1);
    _index = page;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _layout != layout || !_restoring) return;
      final seek = _pendingSeek;
      _pendingSeek = null;
      _useRequestedPosition = false;
      if (seek == null) {
        if (_pages.hasClients) _pages.jumpToPage(page);
        _restoring = false;
        _report(page, preserve: anchor);
      } else {
        _restoring = false;
        _showPage(
          _pageFor(layout, seek.fraction, seek.offset),
          anchor: seek.offset,
        );
      }
    });
  }

  bool _scrollNotification(ScrollNotification notification) {
    if (notification.depth != 0 || _restoring) return false;
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _edgeDrag = 0;
    } else if (notification is OverscrollNotification &&
        notification.dragDetails != null) {
      _edgeDrag += notification.overscroll;
    } else if (notification is ScrollEndNotification && _edgeDrag.abs() >= 42) {
      final direction = _edgeDrag > 0 ? 1 : -1;
      _edgeDrag = 0;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_canTurn(direction)) widget.onBoundary(direction);
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final layout = _view();
    final onSelectionChanged = widget.onSelectionChanged;
    return onSelectionChanged == null
        ? layout
        : SelectionArea(
            key: _selectionArea,
            onSelectionChanged: (selection) {
              final text = selection?.plainText ?? '';
              _hasSelection = text.isNotEmpty;
              onSelectionChanged(text);
            },
            contextMenuBuilder: widget.selectionMenu,
            child: layout,
          );
  }

  Widget _view() => LayoutBuilder(
    builder: (context, c) {
      final size = Size(c.maxWidth, c.maxHeight);
      final scaler = MediaQuery.textScalerOf(context);
      if (_size != size || _scaler != scaler) {
        _size = size;
        _scaler = scaler;
        _restoring = true;
        _layout = null;
        _layoutPending = false;
      }
      if (_layout == null && !_layoutPending) {
        _prepareLayout(size, scaler);
      }
      if (_layout == null) {
        return const Center(child: Text('正在排版长章节…'));
      }
      final layout = _layout!;
      if (_restoring) _restore(layout);
      final palette = widget.palette;
      if (widget.mode == ReaderTurnMode.curl && palette != null) {
        return ReaderCurl(
          key: _curl,
          paper: palette.paper,
          background: ColoredBox(color: palette.paper),
          animate: widget.animate,
          allowDrag: !widget.selecting,
          page: -_index,
          canTurn: (direction) => !_hasSelection && _canTurn(-direction),
          onTurn: (direction) => setState(() => _report(_index - direction)),
          onBoundary: (direction) {
            if (!_hasSelection) widget.onBoundary(-direction);
          },
          pageBuilder: (page, interactive) {
            final content = _page(layout[-page]);
            return interactive
                ? content
                : SelectionContainer.disabled(child: content);
          },
        );
      }
      return NotificationListener<ScrollNotification>(
        onNotification: _scrollNotification,
        child: PageView.builder(
          controller: _pages,
          reverse: widget.mode.horizontal,
          scrollDirection: widget.mode.horizontal
              ? Axis.horizontal
              : Axis.vertical,
          pageSnapping: widget.mode != ReaderTurnMode.scroll,
          physics: widget.selecting && widget.mode != ReaderTurnMode.scroll
              ? const NeverScrollableScrollPhysics()
              : const ClampingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
          itemCount: layout.length,
          onPageChanged: (i) {
            if (!_restoring) _report(i);
          },
          itemBuilder: (_, page) => widget.onSelectionChanged == null
              ? _page(layout[page])
              : ReaderSelectionPage(child: _page(layout[page])),
        ),
      );
    },
  );

  void _prepareLayout(Size size, TextScaler scaler) {
    final request = (
      html:
          widget.html ??
          '<p>${htmlEscape.convert(widget.text).replaceAll('\n', '<br>')}</p>',
      style: widget.style,
      size: size,
      scale:
          scaler.scale(widget.style.fontSize ?? 21) /
          (widget.style.fontSize ?? 21),
    );
    final generation = ++_layoutGeneration;
    if (widget.text.length < 10000 && request.html.length < 20000) {
      _layout = _paginateVertical(request);
      return;
    }
    _layoutPending = true;
    compute(_paginateVertical, request).then(
      (layout) {
        if (!mounted || generation != _layoutGeneration) return;
        setState(() {
          _layout = layout;
          _layoutPending = false;
        });
      },
      onError: (Object error, StackTrace stack) {
        if (!mounted || generation != _layoutGeneration) return;
        setState(() {
          _layout = _paginateVertical(request);
          _layoutPending = false;
        });
      },
    );
  }

  void _scheduleBlockReveal() {
    if (_blockAnchor == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final anchor = _blockAnchor;
      final block = _blockContext;
      if (!mounted || anchor == null || block == null || !block.mounted) return;
      if (_spans.reveal(anchor, block)) _blockAnchor = null;
    });
  }

  Widget _page(VerticalPage page) {
    if (page.html != null) {
      final source = widget.source;
      return Builder(
        builder: (context) {
          if (_layout?[_index] == page) {
            _blockContext = context;
            _scheduleBlockReveal();
          }
          return ReaderPageScroll(
            onTurn: !widget.selecting && !widget.mode.horizontal ? turn : null,
            child: HtmlWidget(
              page.html!,
              factoryBuilder: source == null
                  ? () => _VerticalFactory()
                  : () => EpubHtmlFactory(source, _spans, () {
                      if (_layout?[_index] == page && context.mounted) {
                        _blockContext = context;
                        _scheduleBlockReveal();
                      }
                    }),
              textStyle: widget.style,
              onTapUrl: widget.onTapUrl ?? ((_) => true),
              customStylesBuilder: (e) => e.localName == 'pre'
                  ? {
                      'white-space': 'pre',
                      'overflow': 'auto',
                      'font-family': 'monospace',
                    }
                  : null,
            ),
          );
        },
      );
    }
    return Row(
      textDirection: TextDirection.rtl,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final col in page.columns)
          SizedBox(
            width: col.width,
            child: Column(
              children: [for (final item in col.items) _glyph(item)],
            ),
          ),
      ],
    );
  }

  Widget _glyph(VerticalItem item) {
    const punctuation = {
      '，': '︐',
      '。': '︒',
      '、': '︑',
      '：': '︓',
      '；': '︔',
      '（': '︵',
      '）': '︶',
      '「': '﹁',
      '」': '﹂',
      '『': '﹃',
      '』': '﹄',
    };
    final glyph = SizedBox(
      width: double.infinity,
      height: item.extent,
      child: Stack(
        alignment: Alignment.centerLeft,
        children: [
          SizedBox(
            width: (item.style.fontSize ?? 21) * 1.25,
            child: Center(
              child: ReadingMarkSpan(
                _spans,
                item.offset,
                item.offset + item.text.length,
                Text(
                  punctuation[item.text] ?? item.text,
                  style: item.style.copyWith(height: 1),
                  textScaler: TextScaler.noScaling,
                  semanticsLabel: punctuation.containsKey(item.text)
                      ? item.text
                      : null,
                ),
                vertical: true,
              ),
            ),
          ),
          if (item.ruby.isNotEmpty)
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              child: SizedBox(
                width: (item.style.fontSize ?? 21) * .45,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: SelectionContainer.disabled(
                    child: Text(
                      item.ruby.characters.join('\n'),
                      textAlign: TextAlign.center,
                      textScaler: TextScaler.noScaling,
                      style: item.style.copyWith(
                        fontSize: (item.style.fontSize ?? 21) * .45,
                        height: 1,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
    final url = item.url;
    return url == null || widget.onTapUrl == null
        ? glyph
        : GestureDetector(
            onTap: () => widget.onTapUrl!(url),
            child: Semantics(link: true, child: glyph),
          );
  }
}

class _VerticalFactory extends WidgetFactory with SvgFactory {}

typedef _VerticalLayoutRequest = ({
  String html,
  TextStyle style,
  Size size,
  double scale,
});

List<VerticalPage> _paginateVertical(_VerticalLayoutRequest request) {
  final items = verticalEpubItems(
    request.html,
    request.style,
    scale: request.scale,
  );
  return paginateVertical(items, request.size);
}
