import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/platform/desktop_lifecycle.dart';
import 'package:integration_test/integration_test.dart';
import 'package:window_manager/window_manager.dart';
import 'package:zero_player/core/platform/platform_services.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'a maximized window reopens with its last normal size',
    (_) async {
      await windowManager.ensureInitialized();
      final root = await Directory.systemTemp.createTemp('window-restore-');
      final file = File('${root.path}/window.json');
      final wasPrevented = await windowManager.isPreventClose();
      final wasMaximized = await windowManager.isMaximized();
      if (wasMaximized) {
        await windowManager.unmaximize();
        await _waitMaximized(false);
      }
      final before = await windowManager.getBounds();
      final first = DesktopLifecycle(file);
      final reopened = DesktopLifecycle(file);
      try {
        await windowManager.setSize(const Size(1450, 900));
        await first.initialize();
        await windowManager.maximize();
        await _waitMaximized(true);
        await first.saveWindow();
        final saved = jsonDecode(await file.readAsString()) as Map;
        expect(saved['maximized'], isTrue);
        expect(saved['width'], closeTo(1450, 2));
        expect(saved['height'], closeTo(900, 2));
        first.dispose();

        await windowManager.unmaximize();
        await _waitMaximized(false);
        await windowManager.setSize(const Size(1100, 760));
        await reopened.initialize();
        await _waitMaximized(true);
        await windowManager.unmaximize();
        await _waitMaximized(false);
        final normal = await windowManager.getSize();
        expect(normal.width, closeTo(1450, 2));
        expect(normal.height, closeTo(900, 2));
      } finally {
        first.dispose();
        reopened.dispose();
        if (await windowManager.isMaximized()) await windowManager.unmaximize();
        await windowManager.setBounds(before);
        if (wasMaximized) await windowManager.maximize();
        await windowManager.setPreventClose(wasPrevented);
        await root.delete(recursive: true);
      }
    },
    skip: !Platform.isWindows,
  );
  testWidgets(
    'small window restores native bounds and application fullscreen',
    (tester) async {
      await windowManager.ensureInitialized();
      final wasTop = await windowManager.isAlwaysOnTop();
      final wasMaximized = await windowManager.isMaximized();
      if (wasMaximized) {
        await windowManager.unmaximize();
        await _waitMaximized(false);
      }
      final bounds = await windowManager.getBounds();
      final platform = PlatformServices();
      try {
        await platform.setAppFullscreen(true);
        await platform.fullscreen(true);
        await platform.pictureInPicture();
        expect(await windowManager.isAlwaysOnTop(), isTrue);
        expect(platform.smallWindow, isTrue);
        await platform.restorePlayerWindow();
        expect(platform.smallWindow, isFalse);
        expect(await windowManager.isAlwaysOnTop(), wasTop);
        expect(await windowManager.isFullScreen(), isTrue);
        await platform.setAppFullscreen(false);
        final restored = await windowManager.getBounds();
        expect(restored.left, closeTo(bounds.left, 2));
        expect(restored.top, closeTo(bounds.top, 2));
        expect(restored.width, closeTo(bounds.width, 2));
        expect(restored.height, closeTo(bounds.height, 2));
      } finally {
        await platform.restorePlayerWindow();
        await platform.setAppFullscreen(false);
        await windowManager.setAlwaysOnTop(wasTop);
        await windowManager.setBounds(bounds);
        if (wasMaximized) await windowManager.maximize();
        await platform.dispose();
      }
    },
  );
}

// The Windows plugin posts WM_SYSCOMMAND. Completion of the platform call
// only means the message was queued, not that the window has changed yet.
Future<void> _waitMaximized(bool expected) async {
  final watch = Stopwatch()..start();
  while (await windowManager.isMaximized() != expected &&
      watch.elapsed < const Duration(seconds: 3)) {
    await Future<void>.delayed(const Duration(milliseconds: 30));
  }
  expect(await windowManager.isMaximized(), expected);
}
