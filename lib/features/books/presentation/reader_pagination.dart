import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../domain/reading_mark.dart';
import 'reader_curl.dart';
import 'reader_input.dart';
import 'reading_mark_span.dart';
import 'reading_mark_tools.dart';
import 'reader_style.dart';

export 'reader_input.dart' show ReaderTapZones;

/// Positions from older builds contain only a fraction of the chapter.
typedef ReaderProgress = ({double fraction, int? offset, int page, int pages});

ReaderProgress readerProgress(double fraction, {int? offset}) =>
    (fraction: fraction, offset: offset, page: 0, pages: 0);

List<String> paginateReadingText(
  String text,
  TextStyle style,
  Size size,
  TextScaler scaler,
  TextDirection direction,
) {
  final layout = _ReaderLayout(text, style, size, scaler, direction);
  return [
    for (final page in layout.slices) text.substring(page.start, page.end),
  ];
}

final class _ReadingSlice {
  const _ReadingSlice(
    this.start,
    this.end,
    this.visibleEnd,
    this.top,
    this.height,
    this.linePositions,
  );
  final int start, end, visibleEnd;
  final double top, height;
  final List<({int offset, double top})> linePositions;
  int get lines => math.max(1, linePositions.length);
}

final class _ReaderLayout {
  _ReaderLayout(
    this.text,
    this.style,
    this.size,
    this.scaler,
    this.direction, {
    this.headingEnd = 0,
    this.paragraphSpacing = 0,
    this.textAlign = TextAlign.start,
  }) {
    for (final _ in _paginate()) {
      /* Fully drain for synchronous callers. */
    }
  }

  _ReaderLayout.pending(
    this.text,
    this.style,
    this.size,
    this.scaler,
    this.direction, {
    this.headingEnd = 0,
    this.paragraphSpacing = 0,
    this.textAlign = TextAlign.start,
  });

  Future<bool> complete(bool Function() current) async {
    final budget = Stopwatch()..start();
    for (final _ in _paginate(current: current)) {
      if (budget.elapsedMilliseconds >= 6) {
        // TextPainter must stay on the UI isolate, but layout need not occupy
        // the entire event loop. Release it for input, painting and cancellation.
        await Future<void>.delayed(Duration.zero);
        budget.reset();
      }
    }
    return current();
  }

  Iterable<void> _paginate({bool Function()? current}) sync* {
    final fontSize = scaler.scale(style.fontSize ?? 21).clamp(1, 160);
    final capacity =
        (size.width /
        (fontSize * .52) *
        size.height /
        (fontSize * (style.height ?? 1.5)));
    final window = (capacity * 2.2).ceil().clamp(512, 6500);
    final painter = _painter();
    var start = 0;
    var top = 0.0;
    try {
      // Drain cancellation through the generator itself so its finally block
      // runs. Abandoning a sync* iterator at a yield would skip disposal.
      while (start < text.length && (current?.call() ?? true)) {
        var end = math.min(start + window, text.length);
        if (end < text.length && _lowSurrogate(text.codeUnitAt(end))) end--;
        painter.text = span(start, end);
        painter.layout(maxWidth: size.width);
        if (painter.height > size.height) {
          end = _lastVisibleOffset(painter, start, end);
        }
        if (end <= start) {
          end =
              start +
              text
                  .substring(start, math.min(start + window, text.length))
                  .characters
                  .first
                  .length;
        }
        final visibleEnd = text.codeUnitAt(end - 1) == 10 && end - 1 > start
            ? end - 1
            : end;
        painter.text = span(start, visibleEnd);
        painter.layout(maxWidth: size.width);
        slices.add(
          _ReadingSlice(start, end, visibleEnd, top, painter.height, [
            for (final line in painter.computeLineMetrics())
              (
                offset:
                    start +
                    painter
                        .getLineBoundary(
                          painter.getPositionForOffset(
                            Offset(
                              line.left + line.width / 2,
                              line.baseline - line.ascent / 2,
                            ),
                          ),
                        )
                        .start,
                top: math.max(0.0, line.baseline - line.ascent),
              ),
          ]),
        );
        top += painter.height;
        start = end;
        yield null;
      }
    } finally {
      painter.dispose();
    }
    if (slices.isEmpty) slices.add(const _ReadingSlice(0, 0, 0, 0, 0, []));
    totalHeight = top;
  }

  final String text;
  final TextStyle style;
  final Size size;
  final TextScaler scaler;
  final TextDirection direction;
  final int headingEnd;
  final double paragraphSpacing;
  final TextAlign textAlign;
  final slices = <_ReadingSlice>[];
  late final double totalHeight;
  double get maxScroll => math.max(0, totalHeight - size.height);

  static bool _lowSurrogate(int value) => value >= 0xdc00 && value <= 0xdfff;

  TextPainter _painter() => TextPainter(
    textDirection: direction,
    textScaler: scaler,
    textAlign: textAlign,
  );

  int _lastVisibleOffset(TextPainter painter, int start, int end) {
    final metrics = painter.computeLineMetrics();
    final last =
        metrics
            .where((line) => line.baseline + line.descent <= size.height)
            .lastOrNull ??
        metrics.firstOrNull;
    if (last == null) return end;
    final cursor = painter.getPositionForOffset(
      Offset(last.left + last.width / 2, last.baseline - last.ascent / 2),
    );
    var boundary = start + painter.getLineBoundary(cursor).end;
    if (boundary < end && text.codeUnitAt(boundary) == 10) boundary++;
    return boundary;
  }

  int indexForOffset(int offset) =>
      _indexWhere((slice) => slice.start <= offset);
  int indexForPixels(double pixels) =>
      _indexWhere((slice) => slice.top <= pixels);

  int _indexWhere(bool Function(_ReadingSlice) before) {
    var first = 0, last = slices.length;
    while (first + 1 < last) {
      final center = (first + last) ~/ 2;
      if (before(slices[center])) {
        first = center;
      } else {
        last = center;
      }
    }
    return first;
  }

  double pixelsForOffset(int offset, {bool center = false}) {
    final page = slices[indexForOffset(offset)];
    var lineTop = 0.0;
    for (final line in page.linePositions) {
      if (line.offset > offset) break;
      lineTop = line.top;
    }
    return (page.top + lineTop - (center ? size.height * .32 : 0)).clamp(
      0.0,
      maxScroll,
    );
  }

  int offsetForPixels(double pixels) {
    final page = slices[indexForPixels(pixels)];
    var offset = page.start;
    for (final line in page.linePositions) {
      if (page.top + line.top > pixels) break;
      offset = line.offset;
    }
    return offset;
  }

  TextSpan span(
    int start,
    int end, {
    TextRange? highlight,
    Color? highlightColor,
  }) {
    // Only the first line after a hard break gets extra leading. Styling
    // its first grapheme keeps selection, search and speech in source offsets.
    final starts = <int, int>{};
    if (paragraphSpacing > 0) {
      final part = text.substring(start, end);
      for (final match in RegExp(
        r'\n+([^\r\n])',
        unicode: true,
      ).allMatches(part)) {
        final offset = match.end - match[1]!.length;
        final length = part
            .substring(offset, math.min(offset + 64, part.length))
            .characters
            .first
            .length;
        starts[start + offset] = start + offset + length;
      }
    }
    final boundaries = <int>{
      ...starts.keys,
      ...starts.values,
      start,
      end,
      if (headingEnd > start && headingEnd < end) headingEnd,
      if (highlight != null && highlight.start > start && highlight.start < end)
        highlight.start,
      if (highlight != null && highlight.end > start && highlight.end < end)
        highlight.end,
    }.toList()..sort();
    return TextSpan(
      style: style,
      children: [
        for (var i = 1; i < boundaries.length; i++)
          TextSpan(
            text: text.substring(boundaries[i - 1], boundaries[i]),
            style: TextStyle(
              height: starts.containsKey(boundaries[i - 1])
                  ? (style.height ?? 1.5) +
                        paragraphSpacing /
                            math.max(1, scaler.scale(style.fontSize ?? 21))
                  : null,
              fontSize: boundaries[i - 1] < headingEnd
                  ? (style.fontSize ?? 21) + 5
                  : null,
              fontWeight: boundaries[i - 1] < headingEnd
                  ? FontWeight.w700
                  : null,
              backgroundColor:
                  highlight != null &&
                      boundaries[i - 1] >= highlight.start &&
                      boundaries[i] <= highlight.end
                  ? highlightColor
                  : null,
            ),
          ),
      ],
    );
  }
}

typedef ReaderNeighbor = ({String text, int titleLength});

class ReaderViewport extends StatefulWidget {
  const ReaderViewport({
    super.key,
    required this.text,
    required this.titleLength,
    required this.style,
    required this.palette,
    required this.mode,
    required this.animate,
    required this.texture,
    required this.margin,
    required this.initial,
    required this.onProgress,
    required this.canCross,
    required this.onBoundary,
    this.previous,
    this.next,
    this.onJoin,
    required this.onSelection,
    this.onReadSelection,
    this.onCreativeSelection,
    this.onStorySelection,
    this.readingSelectionLabel = '阅读选区',
    this.onSpeakSelection,
    required this.onAnnotate,
    this.onCleanup,
    this.onMark,
    this.marks = const [],
    this.highlight,
    this.align = TextAlign.start,
    this.selecting = false,
    this.paragraphSpacing = 0,
  });

  final String text;
  final int titleLength;
  final TextStyle style;
  final ReaderPalette palette;
  final ReaderTurnMode mode;
  final bool animate;
  final bool texture;
  final double margin, paragraphSpacing;
  final ReaderProgress initial;
  final TextRange? highlight;
  final TextAlign align;
  final ValueChanged<ReaderProgress> onProgress;
  final bool Function(int direction) canCross;
  final ValueChanged<int> onBoundary;
  final ReaderNeighbor? previous, next;
  final bool Function(int, ReaderProgress)? onJoin;
  final ValueChanged<String> onSelection;
  final ValueChanged<ReadingRange>? onReadSelection;
  final ValueChanged<ReadingRange>? onCreativeSelection;
  final ValueChanged<ReadingRange>? onStorySelection;
  final String readingSelectionLabel;
  final ValueChanged<ReadingRange>? onSpeakSelection;
  final VoidCallback? onAnnotate;
  final VoidCallback? onCleanup;
  final void Function(ReadingRange, ReadingMarkStyle?)? onMark;
  final List<ReadingMark> marks;
  final bool selecting;

  @override
  State<ReaderViewport> createState() => ReaderViewportState();
}

class ReaderViewportState extends State<ReaderViewport> {
  final _markSpans = ReadingMarkSpans();
  final _curl = GlobalKey<ReaderCurlState>();
  final _paperKey = GlobalKey();
  final _selectionArea = GlobalKey<SelectionAreaState>();
  PageController? _pager;
  ScrollController? _scroller;
  _ReaderLayout? _layout;
  _ReaderLayout? _before, _after;
  double? _joinedPixels;
  final _pendingNeighbors = <int, _ReaderLayout>{};

  void _syncNeighbor(int direction, ReaderNeighbor? chapter) {
    final base = _layout!;
    final existing = direction < 0 ? _before : _after;
    bool matches(_ReaderLayout? item) =>
        item != null &&
        chapter != null &&
        item.text == chapter.text &&
        item.headingEnd == chapter.titleLength &&
        item.style == base.style &&
        item.size == base.size &&
        item.scaler == base.scaler &&
        item.direction == base.direction &&
        item.paragraphSpacing == base.paragraphSpacing &&
        item.textAlign == base.textAlign;
    if (matches(existing)) return;
    if (direction < 0) {
      _before = null;
    } else {
      _after = null;
    }
    if (chapter == null) {
      _pendingNeighbors.remove(direction);
      return;
    }
    if (matches(_pendingNeighbors[direction])) return;
    final layout = _ReaderLayout.pending(
      chapter.text,
      base.style,
      base.size,
      base.scaler,
      base.direction,
      headingEnd: chapter.titleLength,
      paragraphSpacing: base.paragraphSpacing,
      textAlign: base.textAlign,
    );
    _pendingNeighbors[direction] = layout;
    unawaited(
      Future<void>(() async {
        bool current() => mounted && _pendingNeighbors[direction] == layout;
        if (!current() || !await layout.complete(current) || !current()) return;
        setState(() {
          _pendingNeighbors.remove(direction);
          if (direction < 0) {
            _before = layout;
          } else {
            _after = layout;
          }
        });
      }),
    );
  }

  // Keep the scroll origin at chapter zero. Prepending a chapter therefore
  // never changes the pixels under a finger. Rebase only once motion stops.
  void _joinAtRest(ScrollMetrics metrics) {
    final origin = _layout!;
    final controller = _scroller;
    final pixels = metrics.pixels;
    final direction = pixels < -.5 ? -1 : 1;
    final target = direction < 0 ? _before : _after;
    if (target == null || widget.onJoin == null) return;
    if (direction > 0 &&
        pixels < origin.totalHeight &&
        (pixels < metrics.maxScrollExtent - .5 || pixels <= origin.maxScroll)) {
      return;
    }
    final local = direction < 0
        ? pixels + target.totalHeight
        : pixels - origin.totalHeight;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          controller != _scroller ||
          controller == null ||
          !controller.hasClients ||
          controller.position.isScrollingNotifier.value ||
          controller.offset != pixels ||
          widget.selecting ||
          _hasSelection ||
          target != (direction < 0 ? _before : _after)) {
        return;
      }
      final progress = _scrollProgress(
        target,
        math.max(0, local),
        target.maxScroll,
      );
      if (widget.onJoin?.call(direction, progress) != true) return;
      _progress = progress;
      _joinedPixels = local;
      _layout = target;
      _before = direction > 0 ? origin : null;
      _after = direction < 0 ? origin : null;
      _pendingNeighbors.clear();
    });
  }

  Object? _layoutKey;
  Object? _pendingLayoutKey;
  int _layoutGeneration = 0;
  late ReaderProgress _progress = widget.initial;
  int _index = 0;
  double _overscroll = 0;
  bool _hasSelection = false;
  bool _startEdge = false, _endEdge = false;
  bool get _scrolling => widget.mode == ReaderTurnMode.scroll;
  bool get _animate =>
      widget.animate && !MediaQuery.disableAnimationsOf(context);

  int? get selectionOffset => _markSpans.selectedRange()?.start;

  void clearSelection() =>
      _selectionArea.currentState?.selectableRegion.clearSelection();

  bool turnOnWheel(int direction) =>
      !_scrolling || readerAtScrollBoundary(_scroller, direction);

  void jump(double fraction) {
    final layout = _layout;
    if (layout == null) return;
    if (_scrolling) {
      _jumpScroll(layout.maxScroll * fraction);
    } else {
      _jumpPage(((layout.slices.length - 1) * fraction).round());
    }
  }

  void jumpToOffset(int offset) {
    final layout = _layout;
    if (layout == null || _pendingLayoutKey != null) {
      _progress = readerProgress(_progress.fraction, offset: offset);
      return;
    }
    if (_scrolling) {
      _jumpScroll(layout.pixelsForOffset(offset, center: true));
    } else {
      _jumpPage(layout.indexForOffset(offset));
    }
  }

  void _jumpScroll(double pixels) {
    final controller = _scroller;
    if (controller == null || !controller.hasClients) return;
    controller.jumpTo(pixels.clamp(0.0, controller.position.maxScrollExtent));
  }

  void _jumpPage(int index) {
    if (_pager?.hasClients == true) {
      _pager!.jumpToPage(index);
    } else if (widget.mode == ReaderTurnMode.curl) {
      _pageChanged(index);
    }
  }

  bool autoScroll(double pixels) {
    final controller = _scroller;
    if (controller == null || !controller.hasClients) return true;
    final position = controller.position;
    if (!position.hasContentDimensions) return true;
    if (position.pixels >= position.maxScrollExtent - .01) return false;
    controller.jumpTo(
      (position.pixels + pixels).clamp(0.0, position.maxScrollExtent),
    );
    return true;
  }

  void turn(int direction, {bool immediate = false}) {
    final layout = _layout;
    if (layout == null) return;
    if (_scrolling) {
      _scrollPage(direction, immediate: immediate);
      return;
    }
    if (widget.mode == ReaderTurnMode.curl) {
      _curl.currentState?.turn(direction, immediate: immediate);
      return;
    }
    final next = _index + direction;
    if (next < 0 || next >= layout.slices.length) {
      widget.onBoundary(direction);
      return;
    }
    final pager = _pager;
    if (pager == null || !pager.hasClients) return;
    if (_animate && !immediate) {
      pager.animateToPage(
        next,
        duration: const Duration(milliseconds: 225),
        curve: Curves.easeOutCubic,
      );
    } else {
      pager.jumpToPage(next);
    }
  }

  void _scrollPage(int direction, {required bool immediate}) {
    final controller = _scroller;
    if (controller == null || !controller.hasClients) return;
    final position = controller.position;
    final atEdge = direction > 0
        ? position.pixels >= position.maxScrollExtent - 1
        : position.pixels <= position.minScrollExtent + 1;
    if (atEdge) {
      widget.onBoundary(direction);
      return;
    }
    final target =
        (position.pixels + direction * position.viewportDimension * .88).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
    if (_animate && !immediate) {
      controller.animateTo(
        target,
        duration: const Duration(milliseconds: 190),
        curve: Curves.easeOutCubic,
      );
    } else {
      controller.jumpTo(target);
    }
  }

  @override
  void initState() {
    super.initState();
    _markSpans.marks.value = widget.marks;
  }

  @override
  void didUpdateWidget(ReaderViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    _markSpans.marks.value = widget.marks;
  }

  @override
  void dispose() {
    _markSpans.dispose();
    _pager?.dispose();
    _scroller?.dispose();
    super.dispose();
  }

  void _pageChanged(int index) {
    final layout = _layout!;
    if (index == _index) return;
    setState(() => _index = index);
    _publish(_pageProgress(layout));
  }

  ReaderProgress _pageProgress(_ReaderLayout layout) => (
    fraction: layout.slices.length <= 1
        ? 0
        : _index / (layout.slices.length - 1),
    offset: layout.slices[_index].start,
    page: _index + 1,
    pages: layout.slices.length,
  );

  ReaderProgress _scrollProgress(
    _ReaderLayout layout,
    double pixels,
    double max,
  ) => (
    fraction: max <= 0 ? 0 : (pixels / max).clamp(0.0, 1.0),
    offset: layout.offsetForPixels(pixels),
    page: layout.indexForPixels(pixels) + 1,
    pages: layout.slices.length,
  );

  void _publish(ReaderProgress progress) {
    if (progress == _progress) return;
    _progress = progress;
    widget.onProgress(progress);
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    final metrics = notification.metrics;
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _startEdge = metrics.pixels <= metrics.minScrollExtent + 1;
      _endEdge = metrics.pixels >= metrics.maxScrollExtent - 1;
      _overscroll = 0;
    } else if (notification is OverscrollNotification &&
        notification.dragDetails != null) {
      if ((notification.overscroll < 0 && _startEdge) ||
          (notification.overscroll > 0 && _endEdge)) {
        _overscroll += notification.overscroll;
      }
    } else if (notification is ScrollEndNotification) {
      if (_scrolling && widget.onJoin != null) _joinAtRest(metrics);
      final distance = _overscroll;
      _overscroll = 0;
      _startEdge = _endEdge = false;
      if (!widget.selecting && !_hasSelection && distance.abs() >= 42) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !widget.selecting && !_hasSelection) {
            widget.onBoundary(distance > 0 ? 1 : -1);
          }
        });
      }
    }
    final layout = _layout;
    if (_scrolling &&
        layout != null &&
        notification is ScrollUpdateNotification) {
      _publish(
        _scrollProgress(layout, math.max(0, metrics.pixels), layout.maxScroll),
      );
    }
    return false;
  }

  bool _relayout(Size size, TextScaler scaler, TextDirection direction) {
    final key = (
      widget.text,
      widget.titleLength,
      widget.paragraphSpacing,
      widget.style,
      size,
      scaler,
      direction,
      widget.align,
    );
    if (_layoutKey != key && widget.text.length > 12000) {
      _prepareLongLayout(key, size, scaler, direction);
      return false;
    }
    if (_layoutKey != key) {
      _layoutGeneration++;
      _pendingLayoutKey = null;
      _layout = _ReaderLayout(
        widget.text,
        widget.style,
        size,
        scaler,
        direction,
        headingEnd: widget.titleLength,
        paragraphSpacing: widget.paragraphSpacing,
        textAlign: widget.align,
      );
      _layoutKey = key;
    }
    final layout = _layout!;
    final offset = _progress.offset;
    _index = offset == null
        ? ((_progress.fraction * (layout.slices.length - 1)).round()).clamp(
            0,
            layout.slices.length - 1,
          )
        : layout.indexForOffset(offset);
    final previousPager = _pager;
    final previousScroller = _scroller;
    final initialScroll =
        _joinedPixels ??
        (_scrolling
            ? offset == null
                  ? _progress.fraction * layout.maxScroll
                  : layout.pixelsForOffset(offset)
            : 0.0);
    _joinedPixels = null;
    _pager = widget.mode == ReaderTurnMode.curl || _scrolling
        ? null
        : PageController(initialPage: _index, keepPage: false);
    _scroller = _scrolling
        ? ScrollController(
            initialScrollOffset: initialScroll,
            keepScrollOffset: false,
          )
        : null;
    _overscroll = 0;
    _startEdge = _endEdge = false;
    final mode = widget.mode;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      previousPager?.dispose();
      previousScroller?.dispose();
      if (!mounted || _layout != layout || widget.mode != mode) return;
      final progress = _scrolling
          ? _scrollProgress(layout, initialScroll, layout.maxScroll)
          : _pageProgress(layout);
      _publish((
        fraction: progress.fraction,
        offset: offset ?? progress.offset,
        page: progress.page,
        pages: progress.pages,
      ));
    });
    return true;
  }

  void _prepareLongLayout(
    Object key,
    Size size,
    TextScaler scaler,
    TextDirection direction,
  ) {
    if (_pendingLayoutKey == key) return;
    _pendingLayoutKey = key;
    final generation = ++_layoutGeneration;
    final layout = _ReaderLayout.pending(
      widget.text,
      widget.style,
      size,
      scaler,
      direction,
      headingEnd: widget.titleLength,
      paragraphSpacing: widget.paragraphSpacing,
      textAlign: widget.align,
    );
    bool current() => mounted && _layoutGeneration == generation;
    unawaited(
      layout.complete(current).then((completed) {
        if (!completed || !current()) return;
        setState(() {
          _layout = layout;
          _layoutKey = key;
          _pendingLayoutKey = null;
          _laidOutMode = null;
        });
      }),
    );
  }

  Widget _text(int index, [_ReaderLayout? adjacent]) {
    final layout = adjacent ?? _layout!;
    final page = layout.slices[index];
    // Keep paragraph continuation in the paragraph layout, then clip at the
    // page's line count. Otherwise Flutter treats every page as a paragraph end
    // and leaves its last soft-wrapped line unjustified.
    final continues =
        widget.align == TextAlign.justify &&
        page.end < layout.text.length &&
        page.visibleEnd == page.end;
    final end = continues
        ? layout.slices[index + 1].visibleEnd
        : page.visibleEnd;
    final text = Text.rich(
      layout.span(
        page.start,
        end,
        highlight: adjacent == null ? widget.highlight : null,
        highlightColor: widget.palette.accent.withValues(alpha: .28),
      ),
      // Match the TextPainter without inheriting the surrounding UI font.
      style: const TextStyle(inherit: false),
      textAlign: widget.align,
      maxLines: page.lines,
      overflow: TextOverflow.clip,
    );
    if (adjacent != null) return SelectionContainer.disabled(child: text);
    return MouseRegion(
      cursor: SystemMouseCursors.text,
      child:
          widget.onMark == null &&
              widget.onSpeakSelection == null &&
              widget.onReadSelection == null &&
              widget.onCreativeSelection == null &&
              widget.onStorySelection == null
          ? text
          : ReadingMarkSpan(_markSpans, page.start, page.visibleEnd, text),
    );
  }

  Widget _pageText(int index, EdgeInsets padding) => Padding(
    padding: padding,
    child: Align(alignment: Alignment.topLeft, child: _text(index)),
  );

  Widget _selectable(Widget child) => SelectionArea(
    key: _selectionArea,
    onSelectionChanged: (selection) {
      final text = selection?.plainText ?? '';
      _hasSelection = text.isNotEmpty;
      widget.onSelection(text);
    },
    contextMenuBuilder: (context, region) {
      final range = _markSpans.selectedRange();
      return AdaptiveTextSelectionToolbar.buttonItems(
        anchors: region.contextMenuAnchors,
        buttonItems: [
          ...region.contextMenuButtonItems.where(
            (item) => item.type == ContextMenuButtonType.copy,
          ),
          if (widget.onSpeakSelection != null && range != null)
            ContextMenuButtonItem(
              label: '朗读选区',
              onPressed: () {
                region.hideToolbar();
                widget.onSpeakSelection!(range);
              },
            ),
          if (widget.onAnnotate case final annotate?)
            ContextMenuButtonItem(
              label: '摘录或写笔记',
              onPressed: () {
                annotate();
                ContextMenuController.removeAny();
              },
            ),
          if (widget.onReadSelection != null && range != null)
            ContextMenuButtonItem(
              label: widget.readingSelectionLabel,
              onPressed: () {
                region.hideToolbar();
                widget.onReadSelection!(range);
              },
            ),
          if (widget.onCreativeSelection != null && range != null)
            ContextMenuButtonItem(
              label: '创意改写',
              onPressed: () {
                region.hideToolbar();
                widget.onCreativeSelection!(range);
              },
            ),
          if (widget.onStorySelection != null && range != null)
            ContextMenuButtonItem(
              label: '记录设定依据',
              onPressed: () {
                region.hideToolbar();
                widget.onStorySelection!(range);
              },
            ),
          if (widget.onMark != null &&
              range != null &&
              range.end - range.start <= 1200)
            ...readingMarkMenuItems((style) {
              region.hideToolbar();
              widget.onMark!(range, style);
            }),
          if (widget.onCleanup != null)
            ContextMenuButtonItem(
              label: '隐藏或替换',
              onPressed: () {
                widget.onCleanup!();
                ContextMenuController.removeAny();
              },
            ),
          ...region.contextMenuButtonItems.where(
            (item) => item.type != ContextMenuButtonType.copy,
          ),
        ],
      );
    },
    child: child,
  );

  ReaderTurnMode? _laidOutMode;
  static const _physics = ClampingScrollPhysics(
    parent: AlwaysScrollableScrollPhysics(),
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final scaler = MediaQuery.textScalerOf(context);
      final direction = Directionality.of(context);
      final side = readerBodyInset(constraints.maxWidth, widget.margin);
      final pagePadding = EdgeInsets.fromLTRB(side, 8, side, 30);
      final size = Size(
        math.max(1, constraints.maxWidth - pagePadding.horizontal),
        math.max(1, constraints.maxHeight - pagePadding.vertical),
      );
      final key = (
        widget.text,
        widget.titleLength,
        widget.paragraphSpacing,
        widget.style,
        size,
        scaler,
        direction,
        widget.align,
      );
      if (_joinedPixels != null) {
        _layoutKey = key;
        _laidOutMode = null;
      }
      if (_pendingLayoutKey != null && _pendingLayoutKey != key) {
        _pendingLayoutKey = null;
        _layoutGeneration++;
      }
      if (_layoutKey != key || _laidOutMode != widget.mode) {
        if (!_relayout(size, scaler, direction)) {
          return const Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircularProgressIndicator(),
                SizedBox(height: 12),
                Text('正在排版长章节…'),
              ],
            ),
          );
        }
        _laidOutMode = widget.mode;
      }
      _syncNeighbor(-1, _scrolling ? widget.previous : null);
      _syncNeighbor(1, _scrolling ? widget.next : null);
      return _renderViewport(_layout!, pagePadding);
    },
  );

  Widget _chapterSliver(_ReaderLayout layout, int direction) {
    int page(int index) =>
        direction < 0 ? layout.slices.length - 1 - index : index;
    return SliverVariedExtentList.builder(
      key: ValueKey(direction),
      itemCount: layout.slices.length,
      itemExtentBuilder: (index, _) => index < layout.slices.length
          ? layout.slices[page(index)].height
          : null,
      itemBuilder: (_, index) => Align(
        alignment: Alignment.topLeft,
        child: _text(page(index), direction == 0 ? null : layout),
      ),
    );
  }

  Widget _renderViewport(_ReaderLayout layout, EdgeInsets pagePadding) {
    // The scroll or curl recognizer receives a horizontal drag before the
    // selection area. Long presses and mouse selection still reach the text.
    return ClipRect(
      child: readerSelectionSurface(
        context,
        _paperKey,
        switch (widget.mode) {
          ReaderTurnMode.curl => ReaderCurl(
            key: _curl,
            paper: widget.palette.paper,
            background: ReaderPaperSurface(
              palette: widget.palette,
              texture: widget.texture,
            ),
            animate: _animate,
            allowDrag: !widget.selecting,
            page: _index,
            canTurn: (delta) {
              if (_hasSelection) return false;
              final target = _index + delta;
              return target >= 0 && target < layout.slices.length ||
                  widget.canCross(delta);
            },
            onTurn: (delta) {
              final target = _index + delta;
              if (target >= 0 && target < layout.slices.length) {
                _pageChanged(target);
              } else {
                widget.onBoundary(delta);
              }
            },
            pageBuilder: (index, selectable) {
              if (index < 0 || index >= layout.slices.length) {
                return const SizedBox.expand();
              }
              final page = _pageText(index, pagePadding);
              return selectable
                  ? page
                  : SelectionContainer.disabled(child: page);
            },
          ),
          ReaderTurnMode.scroll => Padding(
            padding: pagePadding,
            child: NotificationListener<ScrollNotification>(
              onNotification: _onScroll,
              child: Scrollbar(
                controller: _scroller,
                child: widget.onJoin != null
                    ? CustomScrollView(
                        key: ValueKey(_scroller),
                        controller: _scroller,
                        physics: _physics,
                        center: const ValueKey(0),
                        slivers: [
                          if (_before case final previous?)
                            _chapterSliver(previous, -1),
                          _chapterSliver(layout, 0),
                          if (_after case final next?) _chapterSliver(next, 1),
                        ],
                      )
                    : ListView.builder(
                        key: ValueKey(_scroller),
                        controller: _scroller,
                        physics: _physics,
                        padding: EdgeInsets.zero,
                        itemCount: layout.slices.length,
                        itemExtentBuilder: (index, _) =>
                            index < layout.slices.length
                            ? layout.slices[index].height
                            : null,
                        itemBuilder: (_, index) => Align(
                          alignment: Alignment.topLeft,
                          child: _text(index),
                        ),
                      ),
              ),
            ),
          ),
          _ => NotificationListener<ScrollNotification>(
            onNotification: _onScroll,
            child: PageView.builder(
              key: ValueKey(_pager),
              controller: _pager,
              physics: widget.selecting
                  ? const NeverScrollableScrollPhysics()
                  : _physics,
              scrollDirection: widget.mode.horizontal
                  ? Axis.horizontal
                  : Axis.vertical,
              itemCount: layout.slices.length,
              onPageChanged: _pageChanged,
              itemBuilder: (_, index) =>
                  ReaderSelectionPage(child: _pageText(index, pagePadding)),
            ),
          ),
        },
        selecting: widget.selecting,
        wrap: _selectable,
      ),
    );
  }
}
