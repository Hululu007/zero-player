import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'package:flutter/widgets.dart';
import 'package:window_manager/window_manager.dart';

/// Saves a normal window size and awaits pending progress before native close.
final class DesktopLifecycle with WindowListener {
  DesktopLifecycle(
    this.file, {
    this.stepTimeout = const Duration(seconds: 2),
    this.shutdownTimeout = const Duration(seconds: 8),
  });
  final File file;
  final Duration stepTimeout;
  final Duration shutdownTimeout;
  Future<void> Function()? beforeClose;
  Future<void> Function()? shutdown;
  bool Function()? keepInTray;
  Future<void> Function()? hideToTray;
  Size? _normalSize;
  Future<void>? _resize;
  bool _closing = false;
  bool _listening = false;

  Future<void> initialize() async {
    await windowManager.setPreventClose(true);
    windowManager.addListener(this);
    _listening = true;
    try {
      if (await file.exists()) {
        final state = jsonDecode(await file.readAsString()) as Map;
        final width = (state['width'] as num).toDouble().clamp(720.0, 3840.0);
        final height = (state['height'] as num).toDouble().clamp(480.0, 2160.0);
        _normalSize = Size(width, height);
        await windowManager.setSize(_normalSize!);
        if (state['maximized'] == true) await windowManager.maximize();
      } else {
        await _rememberSize();
      }
    } catch (_) {
      // A damaged optional window preference must not prevent app startup.
    }
  }

  @override
  void onWindowResized() {
    _resize = _rememberSize().catchError(_report);
  }

  Future<void> _rememberSize() async {
    final size = await windowManager.getSize();
    if (!await windowManager.isMaximized() &&
        !await windowManager.isFullScreen() &&
        !await windowManager.isMinimized()) {
      _normalSize = size;
    }
  }

  Future<void> saveWindow() async {
    if (await windowManager.isFullScreen()) return;
    await _resize;
    final maximized = await windowManager.isMaximized();
    if (!maximized) await _rememberSize();
    final size = _normalSize ?? const Size(1100, 760);
    await file.writeAsString(
      jsonEncode({
        'width': size.width,
        'height': size.height,
        'maximized': maximized,
      }),
      flush: true,
    );
  }

  @override
  void onWindowClose() => unawaited(closeWindow().catchError(_report));

  Future<void> closeWindow({bool force = false}) async {
    if (_closing) return;
    _closing = true;
    if (!force && keepInTray?.call() == true && hideToTray != null) {
      try {
        await saveWindow().timeout(stepTimeout);
        await hideToTray!().timeout(stepTimeout);
      } finally {
        _closing = false;
      }
      return;
    }
    for (final step in [beforeClose, saveWindow, shutdown]) {
      try {
        await Future<void>.sync(
          () async => step?.call(),
        ).timeout(step == shutdown ? shutdownTimeout : stepTimeout);
      } catch (error, stack) {
        _report(error, stack);
      }
    }
    try {
      await windowManager.destroy();
    } catch (_) {
      _closing = false;
      if (!_listening) {
        windowManager.addListener(this);
        _listening = true;
      }
      rethrow;
    }
  }

  void _report(Object error, StackTrace stack) => FlutterError.reportError(
    FlutterErrorDetails(
      exception: error,
      stack: stack,
      library: 'desktop shutdown',
    ),
  );

  void dispose() {
    windowManager.removeListener(this);
    _listening = false;
  }
}
