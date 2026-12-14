import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../app/app_layout.dart';
import '../../../app/widgets.dart';
import '../../../core/diagnostics/performance_counters.dart';
import '../application/playback_controller.dart';
import 'filter_playback_overlay.dart';
import 'playback_state_overlay.dart';

final class PlaybackSurface extends StatefulWidget {
  const PlaybackSurface({
    super.key,
    required this.controller,
    required this.video,
    required this.transport,
    required this.title,
    required this.onBack,
    required this.onOptions,
    required this.locked,
    required this.onLock,
    required this.gestures,
    this.errorAction,
  });
  final PlaybackController controller;
  final Widget video;
  final Widget transport;
  final String title;
  final VoidCallback onBack;
  final VoidCallback onOptions;
  final bool locked;
  final ValueChanged<bool> onLock;
  final bool gestures;
  final Widget? errorAction;
  @override
  State<PlaybackSurface> createState() => _PlaybackSurfaceState();
}

final class _PlaybackSurfaceState extends State<PlaybackSurface> {
  bool visible = true;
  bool interacting = false;
  bool _keyboardInput = false;
  final _surfaceFocus = FocusNode();
  final _backFocus = FocusNode(debugLabel: '播放返回');
  final _optionsFocus = FocusNode(debugLabel: '选集与播放设置');
  Timer? timer;
  Timer? _hintTimer;
  Duration? seekPreview;
  Duration seekStart = Duration.zero;
  double dragX = 0, dragY = 0, baseVolume = 0, shade = 0, baseShade = 0;
  bool volumeSide = true;
  String? hint;
  bool get canGesture => !widget.locked && widget.gestures;
  bool get controlsFocused =>
      _surfaceFocus.hasFocus && !_surfaceFocus.hasPrimaryFocus;
  bool get _televisionControls {
    final services = widget.controller.services;
    return services.platform.television ||
        (services.settings.value.mode == 'television' &&
            !usesCompactNavigation(context, services.platform));
  }

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_sync);
    _arm();
  }

  @override
  void didUpdateWidget(covariant PlaybackSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_sync);
      widget.controller.addListener(_sync);
    }
    if (oldWidget.controller != widget.controller ||
        oldWidget.locked != widget.locked) {
      seekPreview = null;
      hint = null;
      interacting = false;
      visible = true;
      _arm();
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    _hintTimer?.cancel();
    _surfaceFocus.dispose();
    _backFocus.dispose();
    _optionsFocus.dispose();
    widget.controller.removeListener(_sync);
    super.dispose();
  }

  void _sync() {
    if (!mounted) return;
    if (!widget.controller.state.playing || widget.controller.error != null) {
      timer?.cancel();
      visible = true;
    } else if (!(timer?.isActive ?? false) && visible && !interacting) {
      _arm();
    }
    setState(() {});
  }

  void _arm() {
    timer?.cancel();
    if (!widget.controller.state.playing ||
        widget.locked ||
        interacting ||
        (controlsFocused && _keyboardInput)) {
      return;
    }
    timer = Timer(const Duration(seconds: 3), () {
      if (mounted &&
          ModalRoute.of(context)?.isCurrent != false &&
          !(controlsFocused && _keyboardInput)) {
        _surfaceFocus.requestFocus();
        setState(() => visible = false);
      }
    });
  }

  void _show() {
    if (!visible) setState(() => visible = true);
    _arm();
  }

  void _tap() {
    _surfaceFocus.requestFocus();
    final wasVisible = visible;
    _show();
    if (wasVisible && !widget.locked && !widget.controller.busy) {
      widget.controller.toggle();
    }
  }

  @override
  Widget build(BuildContext context) {
    PerformanceCounters.add('player.surface.build');
    final television = _televisionControls;
    final surface = Focus(
      focusNode: _surfaceFocus,
      autofocus: true,
      skipTraversal: television,
      onKeyEvent: _onKey,
      child: _surface(),
    );
    return television
        ? MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(navigationMode: NavigationMode.directional),
            child: surface,
          )
        : surface;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent && _moveHeaderFocus(event.logicalKey)) {
      return KeyEventResult.handled;
    }
    if (event is KeyDownEvent &&
        _televisionControls &&
        _surfaceFocus.hasPrimaryFocus &&
        ({
          LogicalKeyboardKey.arrowDown,
          LogicalKeyboardKey.arrowUp,
          LogicalKeyboardKey.arrowLeft,
          LogicalKeyboardKey.arrowRight,
          if (!visible || widget.locked) LogicalKeyboardKey.select,
          if (!visible || widget.locked) LogicalKeyboardKey.enter,
        }.contains(event.logicalKey))) {
      _keyboardInput = true;
      _show();
      _focusControls();
      return KeyEventResult.handled;
    }
    if ((event is KeyDownEvent || event is KeyRepeatEvent) &&
        _surfaceFocus.hasPrimaryFocus &&
        !widget.locked) {
      final key = event.logicalKey;
      if (key == LogicalKeyboardKey.arrowUp ||
          key == LogicalKeyboardKey.arrowDown) {
        final volume =
            (widget.controller.state.volume +
                    (key == LogicalKeyboardKey.arrowUp ? 5 : -5))
                .clamp(0.0, 100.0);
        widget.controller.engine.setVolume(volume);
        _showHint('音量 ${volume.round()}%');
        return KeyEventResult.handled;
      }
      if (!widget.controller.isLive &&
          (key == LogicalKeyboardKey.arrowLeft ||
              key == LogicalKeyboardKey.arrowRight)) {
        final seconds = HardwareKeyboard.instance.isShiftPressed ? 30 : 10;
        final target =
            widget.controller.originalPosition +
            Duration(
              seconds: key == LogicalKeyboardKey.arrowRight
                  ? seconds
                  : -seconds,
            );
        widget.controller.seek(target);
        _showHint(
          '跳转 ${clockText(target < Duration.zero ? Duration.zero : target)}',
        );
        return KeyEventResult.handled;
      }
      if (event is KeyDownEvent && key == LogicalKeyboardKey.space) {
        widget.controller.toggle();
        _show();
        return KeyEventResult.handled;
      }
    }
    if (event is KeyDownEvent) {
      _keyboardInput = true;
      final wasHidden = !visible;
      _show();
      if (wasHidden &&
          !widget.locked &&
          {
            LogicalKeyboardKey.arrowDown,
            LogicalKeyboardKey.arrowUp,
            LogicalKeyboardKey.arrowLeft,
            LogicalKeyboardKey.arrowRight,
            LogicalKeyboardKey.select,
            LogicalKeyboardKey.enter,
          }.contains(event.logicalKey)) {
        _focusControls();
        return KeyEventResult.handled;
      }
      if (_surfaceFocus.hasPrimaryFocus &&
          !widget.locked &&
          {
            LogicalKeyboardKey.select,
            LogicalKeyboardKey.enter,
            LogicalKeyboardKey.mediaPlayPause,
          }.contains(event.logicalKey)) {
        widget.controller.toggle();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  void _focusControls() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && visible && _surfaceFocus.hasPrimaryFocus) {
        if (_televisionControls && !widget.locked) {
          _backFocus.requestFocus();
        } else {
          FocusScope.of(context).nextFocus();
        }
      }
    });
  }

  bool _moveHeaderFocus(LogicalKeyboardKey key) {
    if (!_televisionControls || !visible || widget.locked) return false;
    final ltr = Directionality.of(context) == TextDirection.ltr;
    final towardOptions = ltr
        ? LogicalKeyboardKey.arrowRight
        : LogicalKeyboardKey.arrowLeft;
    final towardBack = ltr
        ? LogicalKeyboardKey.arrowLeft
        : LogicalKeyboardKey.arrowRight;
    final target = switch (key) {
      _ when key == towardOptions && _backFocus.hasPrimaryFocus =>
        _optionsFocus,
      _ when key == towardBack && _optionsFocus.hasPrimaryFocus => _backFocus,
      _ => null,
    };
    if (target == null) return false;
    _keyboardInput = true;
    target.requestFocus();
    _show();
    return true;
  }

  void _controlsFocusChanged(bool _) {
    if (controlsFocused && _keyboardInput) {
      timer?.cancel();
    } else {
      _arm();
    }
  }

  void _showHint(String value) {
    _hintTimer?.cancel();
    setState(() => hint = value);
    _show();
    _hintTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => hint = null);
    });
  }

  Widget _surface() => MouseRegion(
    cursor: visible ? SystemMouseCursors.basic : SystemMouseCursors.none,
    onHover: (_) => _show(),
    child: Listener(
      onPointerDown: (_) {
        _keyboardInput = false;
        interacting = true;
        timer?.cancel();
      },
      onPointerUp: (_) {
        interacting = false;
        _arm();
      },
      onPointerCancel: (_) {
        interacting = false;
        _arm();
      },
      child: ColoredBox(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            IgnorePointer(
              ignoring: widget.locked,
              child: ExcludeFocus(
                excluding: widget.locked,
                child: Stack(fit: StackFit.expand, children: _playbackLayers()),
              ),
            ),
            if (widget.locked)
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _show,
                ),
              ),
            if (visible || widget.locked) _lockButton(),
          ],
        ),
      ),
    ),
  );

  List<Widget> _playbackLayers() => [
    _gestureVideo(),
    if (!visible && !widget.locked)
      Positioned(
        left: 0,
        right: 0,
        bottom: 0,
        height: 72,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _show,
          child: const SizedBox.expand(),
        ),
      ),
    if (shade > 0)
      IgnorePointer(
        child: ColoredBox(color: Colors.black.withValues(alpha: shade)),
      ),
    PlaybackStateOverlay(controller: widget.controller),
    FilterPlaybackOverlay(controller: widget.controller),
    if (widget.controller.error != null) _errorPanel(),
    if (widget.controller.error == null &&
        widget.controller.routeWarning != null)
      _routeWarningPanel(),
    if (hint != null)
      Center(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.black87,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Text(hint!, style: const TextStyle(color: Colors.white)),
          ),
        ),
      ),
    Positioned(top: 0, left: 0, right: 0, child: _chrome(_topBar())),
    Positioned(bottom: 0, left: 0, right: 0, child: _chrome(_bottomBar())),
  ];

  Widget _lockButton() => Positioned(
    right: 12,
    top: 60,
    child: SafeArea(
      child: Focus(
        canRequestFocus: false,
        onFocusChange: _controlsFocusChanged,
        child: IconButton.filledTonal(
          tooltip: widget.locked ? '解除防误触' : '锁定防误触',
          onPressed: () {
            _endSpeed();
            widget.onLock(!widget.locked);
            _show();
          },
          icon: Icon(widget.locked ? Icons.lock : Icons.lock_open),
        ),
      ),
    ),
  );

  Widget _routeWarningPanel() => Positioned(
    top: 56,
    left: 16,
    right: 16,
    child: SafeArea(
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(widget.controller.routeWarning!),
              if (!widget.locked && widget.errorAction != null)
                widget.errorAction!,
              TextButton(
                onPressed: widget.locked
                    ? null
                    : widget.controller.dismissRouteWarning,
                child: const Text('继续当前播放'),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _errorPanel() => SafeArea(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 64, 16, 64),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Card(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(widget.controller.error!),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: widget.locked ? null : widget.controller.retry,
                    child: const Text('重试'),
                  ),
                  if (widget.errorAction != null) widget.errorAction!,
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _chrome(Widget child) {
    final shown = visible && !widget.locked;
    return IgnorePointer(
      ignoring: !shown,
      child: ExcludeFocus(
        excluding: !shown,
        child: ExcludeSemantics(
          excluding: !shown,
          child: AnimatedOpacity(
            opacity: shown ? 1 : 0,
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 180),
            child: Focus(
              canRequestFocus: false,
              onFocusChange: _controlsFocusChanged,
              child: child,
            ),
          ),
        ),
      ),
    );
  }

  Widget _topBar() => DecoratedBox(
    decoration: const BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Colors.black87, Colors.transparent],
      ),
    ),
    child: SafeArea(
      bottom: false,
      child: SizedBox(
        height: 48,
        child: Row(
          children: [
            IconButton(
              focusNode: _backFocus,
              tooltip: '返回',
              onPressed: widget.onBack,
              icon: const Icon(Icons.arrow_back, color: Colors.white),
            ),
            Expanded(
              child: Text(
                widget.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 15),
              ),
            ),
            IconButton(
              focusNode: _optionsFocus,
              tooltip: '选集与播放设置',
              onPressed: widget.onOptions,
              icon: const Icon(Icons.tune, color: Colors.white),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _bottomBar() => DecoratedBox(
    decoration: const BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Colors.transparent, Colors.black87],
      ),
    ),
    child: SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
        child: widget.transport,
      ),
    ),
  );

  Widget _gestureVideo() => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: _tap,
    onLongPressStart: canGesture
        ? (_) {
            widget.controller.beginSpeed();
            setState(() => hint = '3× 倍速播放');
          }
        : null,
    onLongPressEnd: canGesture ? (_) => _endSpeed() : null,
    onLongPressCancel: _endSpeed,
    onHorizontalDragStart: canGesture && !widget.controller.isLive
        ? (_) {
            dragX = 0;
            seekStart = widget.controller.originalPosition;
            seekPreview = seekStart;
          }
        : null,
    onHorizontalDragUpdate: canGesture && !widget.controller.isLive
        ? (event) {
            dragX += event.delta.dx;
            final ms = (seekStart.inMilliseconds + dragX * 200).round().clamp(
              0,
              widget.controller.originalDuration.inMilliseconds,
            );
            setState(() {
              seekPreview = Duration(milliseconds: ms);
              hint = '跳转 ${clockText(seekPreview!)}';
            });
          }
        : null,
    onHorizontalDragEnd: canGesture && !widget.controller.isLive
        ? (_) {
            if (seekPreview != null) widget.controller.seek(seekPreview!);
            setState(() {
              seekPreview = null;
              hint = null;
            });
          }
        : null,
    onHorizontalDragCancel: () => setState(() {
      seekPreview = null;
      hint = null;
    }),
    onVerticalDragStart: canGesture
        ? (event) {
            volumeSide = event.localPosition.dx > context.size!.width / 2;
            dragY = 0;
            baseVolume = widget.controller.state.volume;
            baseShade = shade;
          }
        : null,
    onVerticalDragUpdate: canGesture ? _vertical : null,
    onVerticalDragEnd: (_) => setState(() => hint = null),
    onVerticalDragCancel: () => setState(() => hint = null),
    child: widget.video,
  );

  void _vertical(DragUpdateDetails event) {
    dragY -= event.delta.dy / context.size!.height;
    if (volumeSide) {
      final volume = (baseVolume + dragY * 100).clamp(0.0, 100.0);
      widget.controller.engine.setVolume(volume);
      setState(() => hint = '音量 ${volume.round()}%');
    } else {
      setState(() {
        shade = (baseShade - dragY).clamp(0.0, .7);
        hint = '画面亮度 ${((1 - shade) * 100).round()}%';
      });
    }
  }

  void _endSpeed() {
    widget.controller.endSpeed();
    if (mounted) setState(() => hint = null);
  }
}
