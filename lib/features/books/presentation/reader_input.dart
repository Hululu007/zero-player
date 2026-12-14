import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show Selectable, SelectionRegistrar, SelectionStatus;
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';

bool readerUsesMouseSelection(BuildContext context) {
  final platform = Theme.of(context).platform;
  return platform == TargetPlatform.windows ||
      platform == TargetPlatform.linux ||
      platform == TargetPlatform.macOS;
}

// Keep the same scrollable and controllers when selection is toggled.
// On touch screens even an empty SelectionArea competes for long drags.
Widget readerSelectionSurface(
  BuildContext context,
  GlobalKey contentKey,
  Widget child, {
  required bool selecting,
  required Widget Function(Widget) wrap,
}) {
  if (readerUsesMouseSelection(context)) return wrap(child);
  final content = KeyedSubtree(key: contentKey, child: child);
  return selecting
      ? wrap(content)
      : SelectionRegistrarScope(
          registrar: const _PassiveRegistrar(),
          child: content,
        );
}

// Keep lazy scroll children attached to a registrar during reparenting. An
// idle registrar needs no geometry, listeners or gesture recognizers.
final class _PassiveRegistrar implements SelectionRegistrar {
  const _PassiveRegistrar();
  @override
  void add(Selectable selectable) {}
  @override
  void remove(Selectable selectable) {}
}

double readerBodyInset(double width, double margin) =>
    math.min(width / 3, math.max(margin, (width - 840) / 2));

bool readerAtScrollBoundary(ScrollController? controller, int direction) {
  if (controller == null || !controller.hasClients) return false;
  final position = controller.position;
  return position.hasContentDimensions &&
      (direction < 0
          ? position.pixels <= position.minScrollExtent + 1
          : position.pixels >= position.maxScrollExtent - 1);
}

int? readerKeyDirection(LogicalKeyboardKey key, {bool reverse = false}) {
  if (key == LogicalKeyboardKey.arrowLeft) return reverse ? 1 : -1;
  if (key == LogicalKeyboardKey.arrowRight) return reverse ? -1 : 1;
  if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.pageUp) {
    return -1;
  }
  if (key == LogicalKeyboardKey.arrowDown ||
      key == LogicalKeyboardKey.pageDown ||
      key == LogicalKeyboardKey.space) {
    return 1;
  }
  return null;
}

/// Retains only pages with a live selection when a lazy viewport recycles them.
class ReaderSelectionPage extends StatefulWidget {
  const ReaderSelectionPage({super.key, required this.child});

  final Widget child;

  @override
  State<ReaderSelectionPage> createState() => _ReaderSelectionPageState();
}

class _ReaderSelectionPageState extends State<ReaderSelectionPage>
    with AutomaticKeepAliveClientMixin {
  final _selection = SelectionListenerNotifier();
  bool _selected = false;

  @override
  bool get wantKeepAlive => _selected;

  @override
  void initState() {
    super.initState();
    _selection.addListener(_changed);
  }

  void _changed() {
    final selected =
        _selection.registered &&
        _selection.selection.status == SelectionStatus.uncollapsed;
    if (_selected == selected) return;
    _selected = selected;
    updateKeepAlive();
  }

  @override
  void dispose() {
    _selection.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return SelectionListener(
      selectionNotifier: _selection,
      child: widget.child,
    );
  }
}

/// Hands a deliberate drag past the edge of a page's inner scroller to paging.
class ReaderPageScroll extends StatefulWidget {
  const ReaderPageScroll({
    super.key,
    required this.child,
    required this.onTurn,
    this.handoffTrackpad = true,
  });

  final Widget child;
  final ValueChanged<int>? onTurn;
  final bool handoffTrackpad;

  @override
  State<ReaderPageScroll> createState() => ReaderPageScrollState();
}

class ReaderPageScrollState extends State<ReaderPageScroll> {
  final _controller = ScrollController();
  double _overscroll = 0;
  bool _trackpad = false;

  bool atBoundary(int direction) =>
      readerAtScrollBoundary(_controller, direction);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(
    BuildContext context,
  ) => NotificationListener<ScrollNotification>(
    onNotification: (event) {
      if (event.depth != 0 || event.metrics.axis != Axis.vertical) return false;
      if (event is ScrollStartNotification) {
        _trackpad = event.dragDetails?.kind == PointerDeviceKind.trackpad;
        _overscroll = 0;
      } else if (event is ScrollUpdateNotification) {
        _overscroll = 0;
      } else if (event is OverscrollNotification && event.dragDetails != null) {
        _overscroll += event.overscroll;
      } else if (event is ScrollEndNotification) {
        final delta = _overscroll;
        _overscroll = 0;
        if (delta.abs() >= 42 && (!_trackpad || widget.handoffTrackpad)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) widget.onTurn?.call(delta.sign.toInt());
          });
        }
      }
      return false;
    },
    child: SingleChildScrollView(
      controller: _controller,
      physics: const ClampingScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      ),
      child: widget.child,
    ),
  );
}

/// Pointer taps coexist with text selection and the viewport's drag gestures.
class ReaderTapZones extends StatefulWidget {
  const ReaderTapZones({
    super.key,
    required this.horizontal,
    this.reverse = false,
    this.tapRevision,
    this.mouseBodyInset,
    this.mouseTopGutter = 0,
    this.mouseBottomGutter = 0,
    this.turnOnWheel,
    this.onWheelTurn,
    this.onEndSelection,
    this.prioritizeWheel = false,
    this.handleTrackpad = false,
    this.trackpadCanTurn,
    this.selecting = false,
    required this.selectionActive,
    required this.onTurn,
    required this.onMenu,
    required this.child,
  });
  final bool horizontal, reverse;
  final int Function()? tapRevision;
  final double? Function(double width)? mouseBodyInset;
  final double mouseTopGutter, mouseBottomGutter;
  final bool Function(int direction)? turnOnWheel;
  final bool Function(int direction)? trackpadCanTurn;
  final bool handleTrackpad, selecting, prioritizeWheel;
  final VoidCallback? onEndSelection;
  final ValueChanged<int>? onWheelTurn;
  final bool Function() selectionActive;
  final ValueChanged<int> onTurn;
  final VoidCallback onMenu;
  final Widget child;

  @override
  State<ReaderTapZones> createState() => _ReaderTapZonesState();
}

class _ReaderTapZonesState extends State<ReaderTapZones> {
  PointerDownEvent? _start;
  int? _revision;
  Duration? _lastWheel;
  double _wheel = 0;
  Offset _pan = Offset.zero;
  int? _trackpad;
  bool _panCanGoBack = true, _panCanGoForward = true;

  bool get _canUseZones => !widget.selecting && !widget.selectionActive();

  void _signal(PointerSignalEvent event) {
    final accepts = widget.turnOnWheel;
    if (event is! PointerScrollEvent ||
        accepts == null ||
        (!_canUseZones && widget.onEndSelection == null) ||
        event.kind == PointerDeviceKind.trackpad ||
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed) {
      return;
    }
    final delta = event.scrollDelta;
    final amount = delta.dy.abs() >= delta.dx.abs()
        ? delta.dy
        : delta.dx * (widget.reverse ? -1 : 1);
    if (amount == 0) return;
    if (!accepts(amount.sign.toInt())) {
      if (!_canUseZones) widget.onEndSelection?.call();
      return;
    }
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      final time = event.timeStamp;
      if (_lastWheel == null ||
          time - _lastWheel! > const Duration(milliseconds: 180) ||
          _wheel.sign != amount.sign) {
        _wheel = 0;
      }
      _lastWheel = time;
      _wheel += amount;
      if (_wheel.abs() < 24) return;
      _wheel = 0;
      (widget.onWheelTurn ?? widget.onTurn)(amount.sign.toInt());
    });
  }

  bool _canStartTap(PointerDownEvent event) =>
      _canUseZones ||
      widget.onEndSelection != null &&
          event.kind == PointerDeviceKind.mouse &&
          event.buttons == kPrimaryButton;

  @override
  Widget build(BuildContext context) => Semantics(
    customSemanticsActions: {
      const CustomSemanticsAction(label: '上一页'): () => widget.onTurn(-1),
      const CustomSemanticsAction(label: '下一页'): () => widget.onTurn(1),
      const CustomSemanticsAction(label: '阅读菜单'): widget.onMenu,
    },
    child: LayoutBuilder(
      builder: (context, constraints) => Listener(
        behavior: HitTestBehavior.opaque,
        onPointerSignal: widget.prioritizeWheel ? null : _signal,
        onPointerPanZoomStart: (event) {
          if (widget.handleTrackpad && _canUseZones) {
            _trackpad = event.pointer;
            _pan = Offset.zero;
            _panCanGoBack = widget.trackpadCanTurn?.call(-1) ?? true;
            _panCanGoForward = widget.trackpadCanTurn?.call(1) ?? true;
          }
        },
        onPointerPanZoomUpdate: (event) {
          if (_trackpad == event.pointer) _pan = event.pan;
        },
        onPointerPanZoomEnd: (event) {
          if (_trackpad != event.pointer) return;
          _trackpad = null;
          final delta = widget.horizontal ? _pan.dx : _pan.dy;
          final crossAxis = widget.horizontal ? _pan.dy : _pan.dx;
          final direction = (delta < 0 ? 1 : -1) * (widget.reverse ? -1 : 1);
          if (_canUseZones &&
              delta.abs() >= 42 &&
              delta.abs() >= crossAxis.abs() &&
              (direction < 0 ? _panCanGoBack : _panCanGoForward)) {
            widget.onTurn(direction);
          }
        },
        onPointerDown: (event) {
          if (_start != null || !_canStartTap(event)) {
            _start = null;
          } else if (event.buttons == kPrimaryButton ||
              (event.kind == PointerDeviceKind.mouse &&
                  widget.mouseBodyInset != null &&
                  event.buttons == kSecondaryButton)) {
            _start = event;
            _revision = widget.tapRevision?.call();
          }
        },
        onPointerMove: (event) {
          final start = _start;
          if (start != null &&
              start.pointer == event.pointer &&
              (event.position - start.position).distance > 12) {
            _start = null;
          }
        },
        onPointerCancel: (_) => _start = null,
        onPointerUp: (event) {
          final start = _start;
          _start = null;
          if (start == null ||
              start.pointer != event.pointer ||
              event.timeStamp - start.timeStamp >
                  const Duration(milliseconds: 340) ||
              !_canStartTap(start)) {
            return;
          }
          final inset = start.kind == PointerDeviceKind.mouse
              ? widget.mouseBodyInset?.call(constraints.maxWidth)
              : null;
          if (start.buttons == kSecondaryButton && inset == null) return;
          final direction = start.buttons == kSecondaryButton
              ? 0
              : _tapDirection(
                  start.localPosition,
                  event.localPosition,
                  constraints.biggest,
                  inset,
                );
          if (direction == null || (direction == 0 && !_canUseZones)) return;
          void dispatch() {
            if (direction == 0) {
              widget.onMenu();
            } else {
              widget.onTurn(widget.reverse ? -direction : direction);
            }
          }

          final revision = _revision;
          if (revision == null) {
            dispatch();
          } else {
            scheduleMicrotask(() {
              if (mounted &&
                  widget.tapRevision?.call() == revision &&
                  _canStartTap(start)) {
                dispatch();
              }
            });
          }
        },
        child: widget.prioritizeWheel
            ? Stack(
                fit: StackFit.expand,
                children: [
                  widget.child,
                  Listener(
                    behavior: HitTestBehavior.translucent,
                    onPointerSignal: _signal,
                  ),
                ],
              )
            : widget.child,
      ),
    ),
  );

  int? _tapDirection(Offset start, Offset end, Size size, double? inset) {
    if (inset != null) {
      bool inColumn(Offset point) =>
          point.dx >= inset && point.dx <= size.width - inset;
      if (inColumn(start) || inColumn(end)) {
        final top =
            start.dy < widget.mouseTopGutter && end.dy < widget.mouseTopGutter;
        final bottom =
            start.dy > size.height - widget.mouseBottomGutter &&
            end.dy > size.height - widget.mouseBottomGutter;
        return inColumn(start) && inColumn(end) && (top || bottom) ? 0 : null;
      }
      return end.dx < inset ? -1 : 1;
    }
    final fraction = widget.horizontal
        ? end.dx / size.width
        : end.dy / size.height;
    return fraction < .20
        ? -1
        : fraction > .80
        ? 1
        : 0;
  }
}
