import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import '../core/platform/platform_services.dart';

/// Let the router close popups, drawers and pages before handling a root exit.
final class AppBackDispatcher extends RootBackButtonDispatcher {
  AppBackDispatcher({
    required this.router,
    required this.platform,
    required this.shutdown,
    required this.closeDrawer,
    this.returnToRoot,
    this.leaveFullscreen,
  });

  final GoRouter router;
  final PlatformServices platform;
  final Future<void> Function() shutdown;
  final bool Function() closeDrawer;
  final VoidCallback? returnToRoot;
  final Future<bool> Function()? leaveFullscreen;
  bool _dialogOpen = false;
  bool _exiting = false;
  bool _handlingBack = false;

  @override
  Future<bool> invokeCallback(Future<bool> defaultValue) =>
      _handle(defaultValue);

  Future<bool> invokeEscape() => _handle(Future.value(false), escape: true);

  Future<bool> _handle(Future<bool> defaultValue, {bool escape = false}) async {
    if (_exiting || _handlingBack) return true;
    _handlingBack = true;
    try {
      if (closeDrawer()) return true;
      if (await super.invokeCallback(defaultValue)) return true;
      if (escape && await leaveFullscreen?.call() == true) return true;
      if (returnToRoot != null && router.state.uri.path != '/discover') {
        returnToRoot!();
        return true;
      }
      unawaited(confirmExit());
      return true;
    } finally {
      _handlingBack = false;
    }
  }

  Future<void> confirmExit() async {
    if (_dialogOpen || _exiting) return;
    final context = router.routerDelegate.navigatorKey.currentContext;
    if (context == null || !context.mounted) return;
    _dialogOpen = true;
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          icon: const Icon(Icons.exit_to_app),
          title: const Text('退出 Zero Player？'),
          content: const Text('退出会停止播放和下载。观看记录会保留。'),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
              child: const Text('继续使用'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('退出'),
            ),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return;
      _exiting = true;
      final desktop = platform.desktop;
      if (desktop != null) {
        await desktop.closeWindow(force: true);
      } else {
        await shutdown();
        await SystemNavigator.pop();
      }
    } catch (error, stack) {
      _exiting = false;
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'app exit',
        ),
      );
    } finally {
      _dialogOpen = false;
    }
  }
}
