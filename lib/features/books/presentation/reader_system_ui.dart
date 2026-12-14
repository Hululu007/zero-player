import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';

import '../../../core/platform/platform_services.dart';

/// Restores the shell's previous fullscreen state when a reader is removed.
class ReaderSystemUi {
  ReaderSystemUi(this.platform);

  static const _channel = MethodChannel('zero_player/platform');
  final PlatformServices? platform;
  bool _applied = false;

  void apply(bool immersive) {
    if (kIsWeb) return;
    _applied = true;
    unawaited(
      _set(immersive).onError((Object error, StackTrace stack) {
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: error,
            stack: stack,
            library: 'book reader system UI',
          ),
        );
      }),
    );
  }

  void restore() {
    if (!_applied) return;
    apply(platform?.appFullscreen.value ?? false);
  }

  Future<void> _set(bool immersive) async {
    if (defaultTargetPlatform == TargetPlatform.android) {
      try {
        await _channel.invokeMethod<void>('setReaderImmersive', immersive);
        return;
      } on MissingPluginException {
        // The reader may be hosted without the application's Android activity.
      } on PlatformException {
        // Fall back to Flutter's system-bar handling if the native request fails.
      }
    } else if (defaultTargetPlatform != TargetPlatform.iOS) {
      return;
    }
    await SystemChrome.setEnabledSystemUIMode(
      immersive ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
    );
  }
}

class ReaderWakeScope extends StatefulWidget {
  const ReaderWakeScope({super.key, required this.active, required this.child});

  final bool active;
  final Widget child;

  @override
  State<ReaderWakeScope> createState() => _ReaderWakeScopeState();
}

class _ReaderWakeScopeState extends State<ReaderWakeScope>
    with WidgetsBindingObserver {
  static const _channel = MethodChannel('zero_player/reader_power');
  static final _owners = <_ReaderWakeScopeState>{};
  bool _current = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _current = ModalRoute.isCurrentOf(context) ?? true;
    _sync();
  }

  @override
  void didUpdateWidget(covariant ReaderWakeScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _sync();

  void _sync() => _set(
    _current &&
        widget.active &&
        (WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed) ==
            AppLifecycleState.resumed,
  );

  void _set(bool active) {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.windows &&
            defaultTargetPlatform != TargetPlatform.android)) {
      return;
    }
    final wasAwake = _owners.isNotEmpty;
    if (active) {
      _owners.add(this);
    } else {
      _owners.remove(this);
    }
    final awake = _owners.isNotEmpty;
    if (awake != wasAwake) unawaited(_keepAwake(awake));
  }

  Future<void> _keepAwake(bool awake) async {
    try {
      await _channel.invokeMethod<void>('keepAwake', awake);
    } on MissingPluginException {
      // Widget hosts can omit the native runner.
    } on PlatformException {
      // OS power requests are best effort.
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _set(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
