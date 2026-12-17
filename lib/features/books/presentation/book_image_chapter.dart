import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';

import '../../../core/network/cancellation_token.dart';
import '../data/book_mixed_content.dart';
import 'reader_style.dart';
import 'reader_input.dart';

typedef ChapterImageLoader =
    Future<List<int>> Function(Uri address, CancellationToken token);

// Fold only the adjoining paragraph into a text-sized illustration. Keep
// one part per picture so bookmarks and image seeking share the same order.
final class _InlinePicture extends BookImageSegment {
  _InlinePicture(BookImageSegment part, this.before, this.after)
    : super(part.address, style: part.style, digest: part.digest);
  final String before, after;
}

List<BookChapterSegment> layoutBookIllustrations(
  List<BookChapterSegment> parts,
) {
  if (!parts.any((part) => part is BookImageSegment && part.style == 'TEXT')) {
    return parts;
  }
  final result = <BookChapterSegment>[];
  for (var i = 0; i < parts.length; i++) {
    final part = parts[i];
    if (part is! BookImageSegment || part.style != 'TEXT') {
      result.add(part);
      continue;
    }
    var before = '', after = '';
    if (result.lastOrNull case BookTextSegment previous) {
      result.removeLast();
      final split = previous.text.lastIndexOf('\n');
      if (split >= 0) {
        result.add(
          BookTextSegment(previous.text.substring(0, split).trimRight()),
        );
      }
      before = previous.text.substring(split + 1);
    }
    result.add(_InlinePicture(part, before, after));
    if (parts.elementAtOrNull(i + 1) case BookTextSegment next) {
      i++;
      final split = next.text.indexOf('\n');
      after = split < 0 ? next.text : next.text.substring(0, split);
      result.last = _InlinePicture(part, before, after);
      if (split >= 0) {
        result.add(BookTextSegment(next.text.substring(split + 1).trimLeft()));
      }
    }
  }
  return result;
}

bool _hasText(BookChapterSegment? part) =>
    part is BookTextSegment || part is _InlinePicture;

/// Lazily loads an image chapter through the book source's media policy.
class BookImageChapter extends StatefulWidget {
  const BookImageChapter({
    super.key,
    required this.loadImage,
    required this.images,
    this.segments,
    required this.onNext,
    this.onPrevious,
    this.initialFraction = 0,
    this.initialPart,
    this.onProgress,
    this.onPartChanged,
    this.nextLabel = '下一章',
    this.onContents,
    this.mode = ReaderTurnMode.scroll,
    this.animate = true,
    this.textStyle,
    this.textAlign = TextAlign.start,
    this.margin = 22,
    this.onMenu,
    this.selecting = false,
    this.onSelectionChanged,
    this.onTurn,
    this.onEndSelection,
    this.onWheelTurn,
  });

  final ChapterImageLoader loadImage;
  final List<Uri> images;
  final List<BookChapterSegment>? segments;
  final VoidCallback? onNext;
  final VoidCallback? onPrevious;
  final String nextLabel;
  final VoidCallback? onContents;
  final double initialFraction;
  final int? initialPart;
  final ValueChanged<int>? onPartChanged;
  final ValueChanged<double>? onProgress;
  final ReaderTurnMode mode;
  final bool animate;
  final TextStyle? textStyle;
  final TextAlign textAlign;
  final double margin;
  final VoidCallback? onMenu;
  final bool selecting;
  final ValueChanged<String>? onSelectionChanged;
  final ValueChanged<int>? onTurn, onWheelTurn;
  final VoidCallback? onEndSelection;

  @override
  BookImageChapterState createState() => BookImageChapterState();
}

class BookImageChapterState extends State<BookImageChapter> {
  late ScrollController _scroll = _newScroll();
  final _forwardSliver = GlobalKey();
  final _backwardSliver = GlobalKey();
  late int _scrollAnchor = widget.initialPart == null ? 0 : _initialPage;
  bool _reportScheduled = false;
  final _paperKey = GlobalKey();
  final _selection = GlobalKey<SelectionAreaState>();
  final _textScroll = <int, GlobalKey<ReaderPageScrollState>>{};
  String _selectedText = '';
  int _actionRevision = 0;
  late PageController _pager = PageController(initialPage: _initialPage);
  late int _page = _initialPage;
  late List<BookChapterSegment> _parts = _makeParts();
  late List<int> _imageNumbers = _numberImages();
  DialogRoute<void>? _preview;

  List<int> _numberImages() {
    var image = 0;
    return [for (final part in _parts) part is BookImageSegment ? ++image : 0];
  }

  List<BookChapterSegment> _makeParts() =>
      widget.segments ??
      [for (final image in widget.images) BookImageSegment(image)];
  int get _initialPage =>
      (widget.initialPart ??
              (widget.initialFraction.clamp(0, 1) * _parts.length).round())
          .clamp(0, _parts.length);
  bool get _scrolling => widget.mode == ReaderTurnMode.scroll;
  bool get _animate =>
      widget.animate && !MediaQuery.disableAnimationsOf(context);
  bool _restoring = true;
  bool _userMoved = false;
  bool _restoreScheduled = false;
  int _restoreCorrections = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _restore();
      if (!_scrolling) widget.onPartChanged?.call(_page);
    });
  }

  ScrollController _newScroll() =>
      ScrollController(keepScrollOffset: false)..addListener(_reportProgress);

  void _restore() {
    _restoreScheduled = false;
    if (!mounted || !_scrolling || !_scroll.hasClients) return;
    if (_userMoved) return;
    if (widget.initialPart != null) {
      _restoring = false;
      _reportProgress();
      return;
    }
    final max = _scroll.position.maxScrollExtent;
    if (max > 0 && widget.initialFraction > 0 && _restoreCorrections < 6) {
      final target = max * widget.initialFraction.clamp(0.0, 1.0);
      if ((_scroll.offset - target).abs() > 1) {
        _restoreCorrections++;
        _restoring = true;
        _scroll.jumpTo(target);
      }
    }
    _restoring = false;
    _reportProgress();
  }

  void _scheduleRestore() {
    if (_userMoved ||
        _restoreScheduled ||
        widget.initialPart != null ||
        widget.initialFraction <= 0 ||
        _restoreCorrections >= 6) {
      return;
    }
    _restoreScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => _restore());
  }

  void _reportProgress() {
    if (_restoring || !_scroll.hasClients) return;
    if (_reportScheduled) return;
    _reportScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _reportScheduled = false;
      if (!mounted || !_scrolling || _restoring || !_scroll.hasClients) return;
      final position = _scroll.position;
      final part = _visiblePart();
      if (part != null) widget.onPartChanged?.call(part);
      final extent = position.maxScrollExtent - position.minScrollExtent;
      widget.onProgress?.call(
        extent <= 0
            ? 0
            : ((position.pixels - position.minScrollExtent) / extent).clamp(
                0,
                1,
              ),
      );
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  int? _visiblePart() {
    final viewport = context.findRenderObject();
    if (viewport is! RenderBox || !viewport.hasSize) return null;
    final line = viewport.localToGlobal(const Offset(0, 4)).dy;
    int? nearest;
    var nearestDistance = double.infinity;
    for (final (key, backwards) in [
      (_backwardSliver, true),
      (_forwardSliver, false),
    ]) {
      final sliver = key.currentContext?.findRenderObject();
      if (sliver is! RenderSliverMultiBoxAdaptor) continue;
      for (
        var child = sliver.firstChild;
        child != null;
        child = sliver.childAfter(child)
      ) {
        final top = child.localToGlobal(Offset.zero).dy;
        final bottom = top + child.size.height;
        final distance = line < top
            ? top - line
            : (line - bottom).clamp(0.0, double.infinity);
        if (distance >= nearestDistance) continue;
        nearestDistance = distance;
        final index = sliver.indexOf(child);
        nearest = backwards ? _scrollAnchor - index - 1 : _scrollAnchor + index;
      }
    }
    return nearest;
  }

  void jumpToPart(int part) {
    final index = part.clamp(0, _parts.length);
    clearSelection();
    if (!_scrolling) {
      if (_pager.hasClients) _pager.jumpToPage(index);
      return;
    }
    final old = _scroll;
    setState(() {
      _scroll = _newScroll();
      _scrollAnchor = index;
      _userMoved = true;
      _restoring = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      old.dispose();
      if (!mounted || !_scrolling) return;
      widget.onPartChanged?.call(index);
      _reportProgress();
    });
  }

  @override
  void didUpdateWidget(covariant BookImageChapter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.images != widget.images ||
        oldWidget.segments != widget.segments) {
      _parts = _makeParts();
      _imageNumbers = _numberImages();
      _textScroll.clear();
    }
    if (oldWidget.mode == widget.mode) return;
    if (!_scrolling) {
      _page = _initialPage;
      final previous = _pager;
      _pager = PageController(initialPage: _page);
      WidgetsBinding.instance.addPostFrameCallback((_) => previous.dispose());
    } else {
      final old = _scroll;
      _scroll = _newScroll();
      _scrollAnchor = _initialPage;
      _userMoved = false;
      _restoring = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
      WidgetsBinding.instance.addPostFrameCallback((_) => _restore());
    }
  }

  void _boundary(int direction) {
    if (direction > 0) {
      widget.onNext?.call();
    } else {
      widget.onPrevious?.call();
    }
  }

  void turn(int direction, {bool immediate = false}) {
    if (!_scrolling) {
      final target = _page + direction;
      if (target < 0 || target > _parts.length) {
        _boundary(direction);
      } else if (_pager.hasClients) {
        if (_animate && !immediate) {
          _pager.animateToPage(
            target,
            duration: const Duration(milliseconds: 225),
            curve: Curves.easeOutCubic,
          );
        } else {
          _pager.jumpToPage(target);
        }
      }
      return;
    }
    if (!_scroll.hasClients || direction == 0) return;
    _userMoved = true;
    final position = _scroll.position;
    final target =
        (position.pixels + direction * position.viewportDimension * .85)
            .clamp(position.minScrollExtent, position.maxScrollExtent)
            .toDouble();
    if ((target - position.pixels).abs() < 1) {
      _boundary(direction);
      return;
    }
    if (_animate && !immediate) {
      _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
      );
    } else {
      _scroll.jumpTo(target);
    }
  }

  void clearSelection() =>
      _selection.currentState?.selectableRegion.clearSelection();

  void jump(bool end) {
    clearSelection();
    if (_scrolling && _scroll.hasClients) {
      jumpToPart(end ? _parts.length : 0);
    } else if (_pager.hasClients) {
      _pager.jumpToPage(end ? _parts.length : 0);
    }
  }

  @override
  void dispose() {
    final preview = _preview;
    if (preview != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (preview.isActive) preview.navigator?.removeRoute(preview);
      });
    }
    _scroll.dispose();
    _pager.dispose();
    super.dispose();
  }

  Widget _part(BuildContext context, int index) {
    final parts = _parts;
    if (index == parts.length) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: widget.onNext == null
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('本章已读完'),
                    if (widget.onContents != null)
                      TextButton(
                        onPressed: widget.onContents,
                        child: const Text('章节目录'),
                      ),
                  ],
                )
              : FilledButton.icon(
                  onPressed: () {
                    _actionRevision++;
                    widget.onNext!();
                  },
                  icon: const Icon(Icons.navigate_next),
                  label: Text(widget.nextLabel),
                ),
        ),
      );
    }
    final part = parts[index];
    if (_hasText(part)) {
      final textStyle =
          widget.textStyle ?? Theme.of(context).textTheme.bodyLarge;
      final text = Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: LayoutBuilder(
          builder: (context, constraints) => Padding(
            padding: EdgeInsets.symmetric(
              horizontal: readerBodyInset(constraints.maxWidth, widget.margin),
            ),
            child: MouseRegion(
              cursor: SystemMouseCursors.text,
              child: part is _InlinePicture
                  ? Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(text: part.before),
                          WidgetSpan(
                            alignment: PlaceholderAlignment.middle,
                            child: SizedBox.square(
                              dimension: (textStyle?.fontSize ?? 18) * 1.35,
                              child: _picture(part, index),
                            ),
                          ),
                          TextSpan(text: part.after),
                        ],
                      ),
                      style: textStyle,
                      textAlign: widget.textAlign,
                    )
                  : Text(
                      (part as BookTextSegment).text,
                      style: textStyle,
                      textAlign: widget.textAlign,
                    ),
            ),
          ),
        ),
      );
      return ReaderSelectionPage(
        child: _scrolling
            ? text
            : ReaderPageScroll(
                key: _textScroll.putIfAbsent(index, GlobalKey.new),
                handoffTrackpad: false,
                onTurn: !widget.selecting && !widget.mode.horizontal
                    ? turn
                    : null,
                child: text,
              ),
      );
    }
    return _picture(part as BookImageSegment, index);
  }

  Widget _picture(BookImageSegment part, int index) {
    final address = part.address;
    return _ChapterImage(
      key: ValueKey('$index:$address'),
      loadImage: widget.loadImage,
      address: address,
      index: _imageNumbers[index],
      style: part.style,
      paged: !_scrolling && part is! _InlinePicture,
      onZoom: _zoom,
      onRetry: () => _actionRevision++,
    );
  }

  void closePreview() {
    final route = _preview;
    _preview = null;
    if (route != null && route.isActive) route.navigator?.removeRoute(route);
  }

  void _zoom(Uint8List bytes) {
    if (_preview != null) return;
    final route = DialogRoute<void>(
      context: context,
      builder: (context) => Dialog.fullscreen(
        child: Stack(
          children: [
            InteractiveViewer(
              minScale: 0.5,
              maxScale: 5,
              child: Center(child: Image.memory(bytes, cacheWidth: 2048)),
            ),
            Positioned(
              top: 8,
              right: 8,
              child: SafeArea(
                child: IconButton(
                  tooltip: '关闭图片',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    _preview = route;
    Navigator.of(context, rootNavigator: true).push(route).whenComplete(() {
      if (identical(_preview, route)) _preview = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final hasText = _parts.any(_hasText);
    final viewport = _viewport(context);
    return ReaderTapZones(
      horizontal: !_scrolling && widget.mode.horizontal,
      selecting: widget.selecting,
      selectionActive: () => _selectedText.isNotEmpty,
      tapRevision: () => _actionRevision,
      mouseBodyInset: (width) {
        final overText = _scrolling
            ? hasText
            : _hasText(_parts.elementAtOrNull(_page));
        return overText ? readerBodyInset(width, widget.margin) : null;
      },
      onEndSelection: widget.onEndSelection,
      onTurn: widget.onTurn ?? turn,
      onWheelTurn:
          widget.onWheelTurn ?? (direction) => turn(direction, immediate: true),
      onMenu: widget.onMenu ?? () {},
      turnOnWheel: (direction) =>
          !_scrolling || readerAtScrollBoundary(_scroll, direction),
      prioritizeWheel: !_scrolling && !hasText,
      handleTrackpad: !_scrolling && hasText,
      trackpadCanTurn: (direction) =>
          widget.mode.horizontal ||
          (_textScroll[_page]?.currentState?.atBoundary(direction) ?? true),
      child: !hasText
          ? viewport
          : readerSelectionSurface(
              context,
              _paperKey,
              viewport,
              selecting: widget.selecting,
              wrap: (child) => SelectionArea(
                key: _selection,
                onSelectionChanged: (selection) {
                  _selectedText = selection?.plainText ?? '';
                  widget.onSelectionChanged?.call(_selectedText);
                },
                child: child,
              ),
            ),
    );
  }

  Widget _viewport(BuildContext context) {
    if (!_scrolling) {
      final behavior = ScrollConfiguration.of(context);
      return PageView.builder(
        key: ValueKey(_pager),
        controller: _pager,
        scrollBehavior: _parts.any(_hasText)
            ? behavior.copyWith(
                dragDevices: {...behavior.dragDevices}
                  ..remove(PointerDeviceKind.trackpad),
              )
            : null,
        physics: widget.selecting ? const NeverScrollableScrollPhysics() : null,
        scrollDirection: widget.mode.horizontal
            ? Axis.horizontal
            : Axis.vertical,
        itemCount: _parts.length + 1,
        onPageChanged: (index) {
          _page = index;
          widget.onPartChanged?.call(index);
          widget.onProgress?.call(_parts.isEmpty ? 0 : index / _parts.length);
        },
        itemBuilder: _part,
      );
    }
    final keepAlive = _parts.any(_hasText);
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (_) {
        _scheduleRestore();
        _reportProgress();
        return false;
      },
      child: NotificationListener<UserScrollNotification>(
        onNotification: (event) {
          if (event.depth == 0 &&
              !_restoring &&
              event.direction != ScrollDirection.idle) {
            _userMoved = true;
          }
          return false;
        },
        child: CustomScrollView(
          key: ValueKey(_scroll),
          controller: _scroll,
          center: _scrollAnchor > 0 ? _forwardSliver : null,
          scrollCacheExtent:
              widget.initialPart == null && widget.initialFraction > 0
              ? const ScrollCacheExtent.viewport(1.5)
              : null,
          slivers: [
            if (_scrollAnchor > 0)
              SliverList.builder(
                key: _backwardSliver,
                addAutomaticKeepAlives: keepAlive,
                itemCount: _scrollAnchor,
                itemBuilder: (context, index) =>
                    _part(context, _scrollAnchor - index - 1),
              ),
            SliverList.builder(
              key: _forwardSliver,
              addAutomaticKeepAlives: keepAlive,
              itemCount: _parts.length - _scrollAnchor + 1,
              itemBuilder: (context, index) =>
                  _part(context, _scrollAnchor + index),
            ),
          ],
        ),
      ),
    );
  }
}

class _ChapterImage extends StatefulWidget {
  const _ChapterImage({
    super.key,
    required this.loadImage,
    required this.address,
    required this.index,
    required this.paged,
    required this.style,
    required this.onZoom,
    required this.onRetry,
  });

  final ChapterImageLoader loadImage;
  final Uri address;
  final int index;
  final bool paged;
  final String style;
  final ValueChanged<Uint8List> onZoom;
  final VoidCallback onRetry;

  @override
  State<_ChapterImage> createState() => _ChapterImageState();
}

class _ChapterImageState extends State<_ChapterImage> {
  final _token = CancellationToken();
  late Future<({Uint8List bytes, double aspect, double naturalWidth})> _image =
      _load();

  Future<({Uint8List bytes, double aspect, double naturalWidth})>
  _load() async {
    final payload = await widget.loadImage(widget.address, _token);
    final bytes = payload is Uint8List ? payload : Uint8List.fromList(payload);
    _token.check();
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    try {
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      try {
        final width = descriptor.width;
        final height = descriptor.height;
        if (width <= 0 || height <= 0 || width * height > 24000000) {
          throw const FormatException('章节图片像素超过限制');
        }
        _token.check();
        return (
          bytes: bytes,
          aspect: height / width,
          naturalWidth: width.toDouble(),
        );
      } finally {
        descriptor.dispose();
      }
    } finally {
      buffer.dispose();
    }
  }

  @override
  void dispose() {
    _token.cancel();
    super.dispose();
  }

  @override
  Widget build(
    BuildContext context,
  ) => FutureBuilder<({Uint8List bytes, double aspect, double naturalWidth})>(
    future: _image,
    builder: (context, snapshot) {
      if (widget.style == 'TEXT') {
        if (snapshot.hasError) {
          return GestureDetector(
            onTap: () {
              widget.onRetry();
              setState(() => _image = _load());
            },
            child: const Icon(Icons.refresh, size: 16, semanticLabel: '重新加载插图'),
          );
        }
        if (!snapshot.hasData) return const SizedBox.shrink();
        final bytes = snapshot.requireData.bytes;
        return GestureDetector(
          onLongPress: () => widget.onZoom(bytes),
          child: Image.memory(
            bytes,
            fit: BoxFit.contain,
            cacheWidth: 192,
            semanticLabel: '文中插图',
          ),
        );
      }
      if (snapshot.hasError) {
        return Padding(
          padding: const EdgeInsets.all(20),
          child: TextButton.icon(
            onPressed: () {
              widget.onRetry();
              setState(() => _image = _load());
            },
            icon: const Icon(Icons.refresh),
            label: Text('第 ${widget.index} 张图片加载失败，重试'),
          ),
        );
      }
      if (!snapshot.hasData) {
        return SizedBox(
          height: MediaQuery.sizeOf(context).height,
          child: const Center(child: CircularProgressIndicator()),
        );
      }
      final content = snapshot.data!;
      final bytes = content.bytes;
      return Semantics(
        label: '第 ${widget.index} 张章节图片',
        hint: '长按放大图片；点按两侧翻页，中央打开菜单',
        onLongPress: () => widget.onZoom(bytes),
        child: GestureDetector(
          onLongPress: () => widget.onZoom(bytes),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final natural = const {
                'DEFAULT',
                'LEFT',
                'RIGHT',
              }.contains(widget.style);
              final width = natural
                  ? content.naturalWidth.clamp(1.0, constraints.maxWidth)
                  : constraints.maxWidth;
              final alignment = switch (widget.style) {
                'LEFT' => Alignment.centerLeft,
                'RIGHT' => Alignment.centerRight,
                _ => Alignment.center,
              };
              return Align(
                alignment: alignment,
                child: Image.memory(
                  bytes,
                  width: width,
                  height: widget.paged
                      ? constraints.maxHeight
                      : width * content.aspect,
                  fit: widget.paged ? BoxFit.contain : BoxFit.fitWidth,
                  cacheWidth: (width * MediaQuery.devicePixelRatioOf(context))
                      .ceil()
                      .clamp(1, 1600),
                  errorBuilder: (_, _, _) => Padding(
                    padding: const EdgeInsets.all(20),
                    child: Text('第 ${widget.index} 张图片格式无法解码'),
                  ),
                ),
              );
            },
          ),
        ),
      );
    },
  );
}
