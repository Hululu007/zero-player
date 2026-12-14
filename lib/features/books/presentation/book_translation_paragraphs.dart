import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../domain/book_adopted_translation.dart';
import 'book_bilingual_paragraph.dart';

/// Two lazy slivers meet at the requested source paragraph. A display mode
/// or width change can start at that paragraph without laying out its predecessors.
final class BookTranslationParagraphs extends StatefulWidget {
  const BookTranslationParagraphs({
    super.key,
    required this.translation,
    required this.body,
    required this.display,
    required this.initialOffset,
    required this.destination,
    required this.onLeadingOffset,
  });

  final AdoptedChapterTranslation translation;
  final String body;
  final BookTranslationDisplay display;
  final int initialOffset;
  final ({int offset, int request})? destination;
  final ValueChanged<int> onLeadingOffset;

  @override
  State<BookTranslationParagraphs> createState() =>
      _BookTranslationParagraphsState();
}

final class _BookTranslationParagraphsState
    extends State<BookTranslationParagraphs> {
  late var _offset = widget.initialOffset;
  late var _pivot = widget.translation.blockAt(_offset);
  var _before = GlobalKey();
  var _after = GlobalKey();
  var _view = UniqueKey();
  final _scroll = ScrollController(keepScrollOffset: false);
  (double, double, TextScaler)? _layout;
  var _reportPending = false;

  @override
  void didUpdateWidget(covariant BookTranslationParagraphs oldWidget) {
    super.didUpdateWidget(oldWidget);
    final destination = widget.destination;
    if (destination != null && destination != oldWidget.destination) {
      _anchorAt(destination.offset);
    } else if (widget.display != oldWidget.display ||
        widget.translation.digest != oldWidget.translation.digest) {
      _anchorAt(_offset);
    }
  }

  void _anchorAt(int offset) {
    _pivot = widget.translation.blockAt(offset);
    _offset = widget.translation.blocks[_pivot].start;
    _before = GlobalKey();
    _after = GlobalKey();
    _view = UniqueKey();
  }

  void _reportOffset() {
    if (_reportPending) return;
    _reportPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _reportPending = false;
      if (!mounted) return;
      final index = _leadingParagraph();
      if (index == null) return;
      _offset = widget.translation.blocks[index].start;
      widget.onLeadingOffset(_offset);
    });
  }

  int? _leadingParagraph() {
    int? leading;
    var top = double.infinity;
    for (final (key, direction) in [(_before, -1), (_after, 1)]) {
      final list = key.currentContext?.findRenderObject();
      if (list is! RenderSliverList || !list.attached) continue;
      final viewport = RenderAbstractViewport.maybeOf(list);
      if (viewport is! RenderViewport || !viewport.hasSize) continue;
      for (
        var child = list.firstChild;
        child != null;
        child = list.childAfter(child)
      ) {
        if (!child.hasSize) continue;
        final y = child.localToGlobal(Offset.zero, ancestor: viewport).dy;
        if (!y.isFinite ||
            y >= viewport.size.height ||
            y + child.size.height <= 0 ||
            y >= top) {
          continue;
        }
        top = y;
        final index = list.indexOf(child);
        leading = direction < 0 ? _pivot - 1 - index : _pivot + index;
      }
    }
    return leading;
  }

  Widget _paragraph(BuildContext context, int index) {
    final block = widget.translation.blocks[index];
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          BookBilingualParagraph(
            display: widget.display,
            translated: block.text,
            original: widget.body.substring(block.start, block.end),
          ),
          const Divider(height: 16),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context);
    return LayoutBuilder(
      builder: (context, limits) {
        final layout = (limits.maxWidth, limits.maxHeight, scale);
        if (_layout != layout) {
          _layout = layout;
          _anchorAt(_offset);
        }
        _reportOffset();
        return NotificationListener<ScrollNotification>(
          onNotification: (event) {
            if (event.depth == 0 &&
                (event is ScrollUpdateNotification ||
                    event is ScrollEndNotification)) {
              _reportOffset();
            }
            return false;
          },
          child: CustomScrollView(
            key: _view,
            center: _after,
            primary: false,
            controller: _scroll,
            slivers: [
              if (_pivot > 0)
                SliverList.builder(
                  key: _before,
                  itemBuilder: (context, index) =>
                      _paragraph(context, _pivot - 1 - index),
                  itemCount: _pivot,
                ),
              SliverList.builder(
                key: _after,
                itemBuilder: (context, index) =>
                    _paragraph(context, _pivot + index),
                itemCount: widget.translation.blocks.length - _pivot,
              ),
            ],
          ),
        );
      },
    );
  }
}
