import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'package:fwfh_svg/fwfh_svg.dart';

import '../domain/reading_mark.dart';
import 'epub_page_layout.dart';
import '../data/epub_source.dart';
import 'reader_input.dart';
import 'reading_mark_span.dart';
import 'reader_curl.dart';
import 'reader_style.dart';

class EpubHtmlViewport extends StatefulWidget {
  const EpubHtmlViewport({
    super.key,
    required this.source,
    required this.preferences,
    required this.palette,
    required this.sourceOffset,
    this.marks = const [],
    this.highlight,
    this.highlightParts,
    this.selecting = false,
    required this.legacyPixels,
    required this.initialFraction,
    required this.onProgress,
    required this.onBoundary,
    required this.onLink,
    required this.onSelectionChanged,
    required this.selectionMenu,
  });

  final EpubSource source;
  final ReaderPreferences preferences;
  final ReaderPalette palette;
  final int? sourceOffset;
  final List<ReadingMark> marks;
  final ReadingRange? highlight;
  final List<ReadingRange>? highlightParts;
  final bool selecting;
  final double? legacyPixels;
  final double initialFraction;
  final void Function(int? sourceOffset, double pixels, double fraction)
  onProgress;
  final ValueChanged<int> onBoundary;
  final bool Function(String) onLink;
  final ValueChanged<String> onSelectionChanged;
  final Widget Function(BuildContext, SelectableRegionState) selectionMenu;

  @override
  State<EpubHtmlViewport> createState() => EpubHtmlViewportState();
}

class EpubHtmlViewportState extends State<EpubHtmlViewport>
    with SingleTickerProviderStateMixin {
  final _scroll = ScrollController(keepScrollOffset: false);
  final _curl = GlobalKey<ReaderCurlState>();
  final _contentKey = GlobalKey();
  static const _bottomPadding = 22.0;
  final _paperKey = GlobalKey();
  final _selectionArea = GlobalKey<SelectionAreaState>();
  final _spans = ReadingMarkSpans();

  ReadingRange? get selectedRange => _spans.selectedRange();
  int get pageCount => _pages.length;
  int get pageNumber => _page + 1;
  void clearSelection() =>
      _selectionArea.currentState?.selectableRegion.clearSelection();

  bool turnOnWheel(int direction) =>
      !_scrolling || readerAtScrollBoundary(_scroll, direction);

  late final _slide = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 150),
  );
  var _pages = const <EpubPageSlice>[];
  int _page = 0, _direction = 0;
  bool _settling = false;
  double _drag = 0, _edgeDrag = 0;
  bool _atStart = false, _atEnd = false;
  bool _restoring = true, _scheduled = false, _contentPending = false;
  int? _stableOffset;
  bool _useRequestedPosition = true;
  Size? _size;
  String _selection = '';

  bool get _scrolling => widget.preferences.mode == ReaderTurnMode.scroll;
  bool get _hasLayout =>
      _scroll.hasClients && _scroll.position.hasContentDimensions;
  bool get _canDrag => !widget.selecting && _selection.isEmpty;
  double? _measuredExtent;
  EpubPageLayout? _pagination;
  ({double fraction, int? offset})? _pendingSeek;

  @override
  void didUpdateWidget(covariant EpubHtmlViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    _spans.marks.value = widget.marks;
    _spans.highlights.value = widget.highlightParts ?? [?widget.highlight];
    final previous = oldWidget.preferences;
    final next = widget.preferences;
    final geometryChanged =
        oldWidget.source != widget.source ||
        previous.bodyStyle != next.bodyStyle ||
        previous.justify != next.justify ||
        previous.margin != next.margin ||
        (_scrolling != (previous.mode == ReaderTurnMode.scroll));
    if (geometryChanged) {
      _invalidatePagination();
    }
    if (geometryChanged ||
        previous.mode != next.mode ||
        oldWidget.sourceOffset != widget.sourceOffset ||
        oldWidget.initialFraction != widget.initialFraction) {
      // The parent only changes these fields for an explicit relayout or jump.
      _restoring = true;
      _useRequestedPosition = true;
      _direction = 0;
      _slide.value = 0;
    }
  }

  void _invalidatePagination() {
    _measuredExtent = null;
    _pagination = null;
    _restoring = true;
  }

  void seek(double fraction, {int? offset}) {
    if (_restoring || !_hasLayout) {
      _pendingSeek = (fraction: fraction, offset: offset);
      _scheduleRestore();
      return;
    }
    _direction = 0;
    _slide.value = 0;
    _seek(fraction, offset: offset);
  }

  void _seek(double fraction, {int? offset, double? legacyPixels}) {
    _restoring = true;
    final position = _scroll.position;
    final requested =
        (offset == null ? null : _pixelsFor(offset)) ?? legacyPixels;
    if (_scrolling) {
      final pixels = requested ?? (position.maxScrollExtent * fraction);
      _scroll.jumpTo(pixels.clamp(0.0, position.maxScrollExtent));
    } else {
      final page = requested == null
          ? ((pageCount - 1) * fraction).round()
          : epubPageForPixels(_pages, requested);
      setState(() => _page = page);
      _scroll.jumpTo(_pages[_page].start);
    }
    _restoring = false;
    _publish(preserve: offset);
  }

  void _scheduleRestore() {
    if (!_restoring || _scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted || !_restoring || !_hasLayout || _contentPending) return;
      final position = _scroll.position;
      final extent = position.maxScrollExtent;
      if (!_scrolling &&
          (_measuredExtent != extent ||
              _pagination != null ||
              _pages.isEmpty)) {
        final pagination = _pagination ??= EpubPageLayout(
          boxes: _spans.boxes,
          topOf: _top,
          extent: math.max(0.0, extent - _bottomPadding),
          viewport: math.max(1.0, position.viewportDimension),
        );
        _measuredExtent = extent;
        if (!pagination.completeFrame()) {
          _scheduleRestore();
          SchedulerBinding.instance.ensureVisualUpdate();
          return;
        }
        _pages = pagination.pages;
      } else if (_scrolling) {
        _pages = const [];
        _measuredExtent = null;
      }
      _pagination = null;
      final seek = _pendingSeek;
      final anchor = _useRequestedPosition
          ? widget.sourceOffset
          : _stableOffset;
      _useRequestedPosition = false;
      _pendingSeek = null;
      _seek(
        seek?.fraction ?? widget.initialFraction,
        offset: seek == null ? anchor : seek.offset,
        legacyPixels: seek == null ? widget.legacyPixels : null,
      );
    });
  }

  void _publish({int? preserve}) {
    if (_restoring || !_hasLayout) return;
    final position = _scroll.position;
    _stableOffset =
        preserve ??
        (_scrolling ? _sourceAt(position.pixels) : _pages[_page].sourceOffset);
    widget.onProgress(
      _stableOffset,
      position.pixels,
      !_scrolling
          ? (pageCount <= 1 ? 0 : _page / (pageCount - 1))
          : (position.maxScrollExtent == 0
                ? 0
                : position.pixels / position.maxScrollExtent),
    );
  }

  double _top(ReadingMarkBox box) {
    // Code and tables can have their own horizontal viewport. Always measure
    // relative to the chapter viewport.
    final viewport = _contentKey.currentContext?.findRenderObject();
    return box.localToGlobal(Offset.zero, ancestor: viewport).dy +
        _scroll.offset;
  }

  int? _sourceAt(double pixels) {
    ReadingMarkBox? nearest;
    var nearestTop = double.infinity;
    var nearestDistance = double.infinity;
    for (final box in _spans.boxes) {
      if (!box.hasSize || box.size.isEmpty) continue;
      final top = _top(box);
      final distance = pixels < top
          ? top - pixels
          : math.max(0.0, pixels - top - box.size.height);
      if (distance > nearestDistance ||
          (distance == nearestDistance && top >= nearestTop)) {
        continue;
      }
      nearest = box;
      nearestTop = top;
      nearestDistance = distance;
    }
    if (nearest == null) return null;
    final paragraph = nearest.paragraph;
    if (paragraph == null) return nearest.start;
    // Use a point inside the first visible line, then locate that line's start.
    final paragraphTop =
        nearestTop + paragraph.localToGlobal(Offset.zero, ancestor: nearest).dy;
    final y = (pixels - paragraphTop + 2).clamp(0.0, paragraph.size.height);
    final position = paragraph.getPositionForOffset(Offset(0, y));
    return nearest.sourceOffset(position.offset);
  }

  double? _pixelsFor(int sourceOffset) {
    ReadingMarkBox? nearest;
    var distance = double.infinity;
    for (final box in _spans.boxes) {
      if (!box.hasSize || box.size.isEmpty) continue;
      final gap = sourceOffset < box.start
          ? box.start - sourceOffset
          : math.max(0, sourceOffset - box.end + 1);
      if (gap < distance ||
          (gap == distance &&
              nearest != null &&
              box.end - box.start < nearest.end - nearest.start)) {
        nearest = box;
        distance = gap.toDouble();
      }
    }
    if (nearest == null) return null;
    final top = _top(nearest);
    final paragraph = nearest.paragraph;
    if (paragraph == null) return top;
    final offset = nearest.renderedOffset(sourceOffset);
    final paragraphTop =
        top + paragraph.localToGlobal(Offset.zero, ancestor: nearest).dy;
    if (!_scrolling) {
      final line = nearest.glyphBounds(sourceOffset);
      if (line != null) return paragraphTop + line.center.dy;
    }
    final caret = paragraph.getOffsetForCaret(
      TextPosition(offset: offset),
      Rect.zero,
    );
    return paragraphTop + caret.dy;
  }

  bool _canMove(int direction) {
    if (!_hasLayout || _restoring) return false;
    if (_scrolling) return !readerAtScrollBoundary(_scroll, direction);
    return _page + direction >= 0 && _page + direction < pageCount;
  }

  void turn(int direction, {bool immediate = false}) {
    if (!_hasLayout || _restoring || _settling) return;
    final curl = _curl.currentState;
    if (_canMove(direction) && curl != null) {
      curl.turn(direction, immediate: immediate);
      return;
    }
    if (!_scrolling &&
        _canMove(direction) &&
        _animate &&
        !immediate &&
        curl == null) {
      setState(() => _direction = direction);
      _settleSlide(true);
    } else {
      _commitTurn(direction, immediate: immediate);
    }
  }

  bool get _animate =>
      widget.preferences.animate && !MediaQuery.disableAnimationsOf(context);

  void _commitTurn(int direction, {bool immediate = false}) {
    if (!_canMove(direction)) {
      widget.onBoundary(direction);
      return;
    }
    if (!_scrolling) {
      setState(() => _page += direction);
      _scroll.jumpTo(_pages[_page].start);
      return;
    }
    final position = _scroll.position;
    final target =
        (position.pixels + position.viewportDimension * .9 * direction).clamp(
          0.0,
          position.maxScrollExtent,
        );
    if (_animate && !immediate) {
      _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    } else {
      _scroll.jumpTo(target);
    }
  }

  void advance(double delta) {
    if (!_hasLayout || _restoring) return;
    if (!_canMove(1)) {
      widget.onBoundary(1);
      return;
    }
    final position = _scroll.position;
    position.jumpTo(
      math.min(position.maxScrollExtent, position.pixels + delta),
    );
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0 || _restoring || !_scrolling) return false;
    final metrics = notification.metrics;
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _atStart = metrics.pixels <= metrics.minScrollExtent + 1;
      _atEnd = metrics.pixels >= metrics.maxScrollExtent - 1;
      _edgeDrag = 0;
    } else if (notification is OverscrollNotification &&
        notification.dragDetails != null) {
      if ((notification.overscroll < 0 && _atStart) ||
          (notification.overscroll > 0 && _atEnd)) {
        _edgeDrag += notification.overscroll;
      }
    } else if (notification is ScrollEndNotification) {
      final distance = _edgeDrag;
      _edgeDrag = 0;
      if (distance.abs() >= 42) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _scrolling) widget.onBoundary(distance > 0 ? 1 : -1);
        });
      }
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    _slide;
    _spans.marks.value = widget.marks;
    _spans.highlights.value = widget.highlightParts ?? [?widget.highlight];
    _scroll.addListener(_publish);
  }

  @override
  void dispose() {
    _slide.dispose();
    _spans.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => readerSelectionSurface(
    context,
    _paperKey,
    ClipRect(child: _viewport()),
    selecting: widget.selecting,
    wrap: (child) => SelectionArea(
      key: _selectionArea,
      onSelectionChanged: (selection) {
        _selection = selection?.plainText ?? '';
        widget.onSelectionChanged(_selection);
      },
      contextMenuBuilder: widget.selectionMenu,
      child: child,
    ),
  );

  Widget _viewport() => LayoutBuilder(
    builder: (context, constraints) {
      final size = constraints.biggest;
      final scaler = MediaQuery.textScalerOf(context);
      if (_size != size || _scaler != scaler) {
        _invalidatePagination();
        _size = size;
        _scaler = scaler;
      }
      _scheduleRestore();
      final content = NotificationListener<ScrollMetricsNotification>(
        key: _contentKey,
        onNotification: (event) {
          if (!_scrolling &&
              event.depth == 0 &&
              event.metrics.maxScrollExtent != _measuredExtent) {
            _invalidatePagination();
          }
          _scheduleRestore();
          return false;
        },
        child: NotificationListener<ScrollNotification>(
          onNotification: _onScroll,
          child: _scrolling
              ? Scrollbar(controller: _scroll, child: _content())
              : ClipRect(
                  clipper: _page < pageCount
                      ? EpubPageClip(_pages[_page].end - _pages[_page].start)
                      : null,
                  child: _content(),
                ),
        ),
      );
      final prefs = widget.preferences;
      if (_scrolling) return content;
      if (prefs.mode == ReaderTurnMode.curl) {
        return ReaderCurl(
          key: _curl,
          paper: widget.palette.paper,
          background: ReaderPaperSurface(
            palette: widget.palette,
            texture: prefs.texture,
          ),
          animate: _animate,
          allowDrag: _canDrag,
          trackpadDrag: false,
          page: 0,
          canTurn: _canMove,
          onTurn: _commitTurn,
          onBoundary: (direction) {
            if (_canDrag && !_restoring) widget.onBoundary(direction);
          },
          pageBuilder: (page, selectable) => selectable
              ? content
              : _content(previewPage: _pages[_page + page]),
        );
      }
      final horizontal = prefs.mode.horizontal;
      final enabled = _canDrag;
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        supportedDevices: const {
          PointerDeviceKind.touch,
          PointerDeviceKind.stylus,
        },
        onHorizontalDragStart: enabled && horizontal ? _startDrag : null,
        onHorizontalDragUpdate: enabled && horizontal ? _updateDrag : null,
        onHorizontalDragEnd: enabled && horizontal ? _finishDrag : null,
        onHorizontalDragCancel: enabled && horizontal ? _cancelDrag : null,
        onVerticalDragStart: enabled && !horizontal ? _startDrag : null,
        onVerticalDragUpdate: enabled && !horizontal ? _updateDrag : null,
        onVerticalDragEnd: enabled && !horizontal ? _finishDrag : null,
        onVerticalDragCancel: enabled && !horizontal ? _cancelDrag : null,
        child: _slideViewport(content, horizontal),
      );
    },
  );

  TextScaler? _scaler;

  Widget _slideViewport(Widget content, bool horizontal) {
    if (_direction == 0 || !_canMove(_direction)) return content;
    final direction = _direction;
    final preview = _content(previewPage: _pages[_page + direction]);
    Offset translate(double amount) =>
        horizontal ? Offset(amount, 0) : Offset(0, amount);
    return AnimatedBuilder(
      animation: _slide,
      child: content,
      builder: (_, child) => Stack(
        fit: StackFit.expand,
        children: [
          FractionalTranslation(
            translation: translate(-direction * _slide.value),
            child: child!,
          ),
          IgnorePointer(
            child: FractionalTranslation(
              translation: translate(direction * (1 - _slide.value)),
              child: preview,
            ),
          ),
        ],
      ),
    );
  }

  void _startDrag(DragStartDetails _) => _drag = 0;

  void _updateDrag(DragUpdateDetails details) {
    if (_settling || !_canDrag) return;
    _drag += details.primaryDelta ?? 0;
    final direction = _drag <= 0 ? 1 : -1;
    final next = _canMove(direction) ? direction : 0;
    if (_direction != next) setState(() => _direction = next);
    final extent = widget.preferences.mode.horizontal
        ? _size!.width
        : _size!.height;
    _slide.value = next == 0
        ? 0
        : (_drag.abs() / math.max(1, extent)).clamp(0, 1);
  }

  void _finishDrag(DragEndDetails details) {
    if (_settling) return;
    final velocity = details.primaryVelocity ?? 0;
    final delta = _drag.abs() >= 42
        ? _drag
        : velocity.abs() >= 420
        ? velocity
        : 0.0;
    if (_direction != 0) {
      _settleSlide(_canDrag && -delta * _direction > 0);
    } else if (_canDrag && delta != 0 && !_restoring) {
      turn(delta < 0 ? 1 : -1);
    }
  }

  void _cancelDrag() {
    if (!_settling && _direction != 0) _settleSlide(false);
  }

  Future<void> _settleSlide(bool commit) async {
    final direction = _direction;
    _settling = true;
    try {
      if (_animate) {
        await _slide
            .animateTo(commit ? 1 : 0, curve: Curves.easeOutCubic)
            .orCancel;
      }
      if (mounted && _direction == direction && commit && !_restoring) {
        _commitTurn(direction);
      }
    } on TickerCanceled {
      // A relayout or section change canceled this gesture.
    } finally {
      _settling = false;
      if (mounted) {
        setState(() => _direction = 0);
        _slide.value = 0;
      }
    }
  }

  Widget _content({EpubPageSlice? previewPage}) {
    final preview = previewPage != null;
    final prefs = widget.preferences;
    final html = HtmlWidget(
      widget.source.htmlContent,
      factoryBuilder: () => EpubHtmlFactory(
        widget.source,
        preview ? null : _spans,
        preview
            ? null
            : () {
                _contentPending = false;
                _scheduleRestore();
              },
      ),
      onLoadingBuilder: (_, element, _) {
        if (element.localName != 'root') return null;
        if (!preview) _contentPending = true;
        return const SizedBox(
          height: 80,
          child: Center(child: CircularProgressIndicator()),
        );
      },
      onErrorBuilder: (_, element, _) {
        if (element.localName != 'root') return null;
        if (!preview) {
          _contentPending = false;
          _scheduleRestore();
        }
        return const Text('无法显示此节内容');
      },
      rebuildTriggers: [prefs.justify],
      textStyle: prefs.bodyStyle.copyWith(color: widget.palette.ink),
      onTapUrl: widget.onLink,
      customStylesBuilder: (element) => switch (element.localName) {
        'pre' => {
          'white-space': 'pre',
          'overflow': 'auto',
          'font-family': 'monospace',
        },
        'img' => {'vertical-align': 'bottom'},
        'div'
            when element.text.trim().isEmpty &&
                element.querySelector('img') != null =>
          {'vertical-align': 'bottom'},
        'div' when element.parent?.localName == 'body' && prefs.justify => {
          'text-align': 'justify',
        },
        _ => null,
      },
    );
    final inset = readerBodyInset(_size!.width, prefs.margin);
    final padding = EdgeInsets.fromLTRB(inset, 8, inset, _bottomPadding);
    if (preview) {
      return ClipRect(
        clipper: EpubPageClip(previewPage.end - previewPage.start),
        child: OverflowBox(
          alignment: Alignment.topCenter,
          maxHeight: double.infinity,
          child: Transform.translate(
            offset: Offset(0, -previewPage.start),
            child: Padding(
              padding: padding,
              child: SelectionContainer.disabled(child: html),
            ),
          ),
        ),
      );
    }
    return SingleChildScrollView(
      controller: _scroll,
      physics: _scrolling
          ? const ClampingScrollPhysics(parent: AlwaysScrollableScrollPhysics())
          : const NeverScrollableScrollPhysics(),
      padding: _scrolling
          ? padding
          : padding.copyWith(bottom: padding.bottom + _size!.height),
      child: MouseRegion(cursor: SystemMouseCursors.text, child: html),
    );
  }
}

final class EpubHtmlFactory extends WidgetFactory with SvgFactory {
  EpubHtmlFactory(this.source, this.anchors, this.onContent);
  final EpubSource source;
  final ReadingMarkSpans? anchors;
  final VoidCallback? onContent;

  @override
  Widget buildBodyWidget(BuildContext context, Widget child) {
    onContent?.call();
    return super.buildBodyWidget(context, child);
  }

  @override
  Widget? buildImage(BuildTree tree, ImageMetadata data) {
    final child = super.buildImage(tree, data);
    final start = epubElementStart(tree.element);
    if (child == null || anchors == null || start == null) return child;
    return ReadingMarkSpan(anchors!, start, start + 1, child);
  }

  @override
  Widget? buildText(
    BuildTree tree,
    InheritedProperties resolved,
    InlineSpan text,
  ) {
    final child = super.buildText(tree, resolved, text);
    final plain = text.toPlainText(includeSemanticsLabels: false);
    final start = source.textStart(tree.element, plain);
    if (child == null || anchors == null || start == null) return child;
    final offsets = source.renderedOffsets(start, plain);
    return ReadingMarkSpan(
      anchors!,
      start,
      offsets?.last ?? math.min(start + plain.length, source.text.length),
      child,
      offsets: offsets,
    );
  }
}
