import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zero_player/app/app_back_dispatcher.dart';
import 'package:zero_player/core/platform/platform_services.dart';
import 'package:zero_player/core/platform/desktop_lifecycle.dart';

void main() {
  testWidgets('explicit app exit closes Windows even with tray playback', (
    tester,
  ) async {
    final calls = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    const channel = MethodChannel('window_manager');
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'isFullScreen') return true;
      return null;
    });
    final desktop = DesktopLifecycle(File('unused-app-exit-window.json'));
    final platform = PlatformServices()..desktop = desktop;
    desktop.keepInTray = () => true;
    desktop.hideToTray = () async => calls.add('hide');
    desktop.shutdown = () async => calls.add('shutdown');
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Scaffold(body: Text('Home')),
        ),
      ],
    );
    final dispatcher = AppBackDispatcher(
      router: router,
      platform: platform,
      closeDrawer: () => false,
      shutdown: () async => fail('Desktop lifecycle owns shutdown'),
    );
    try {
      await tester.runAsync(desktop.initialize);
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();
      final exiting = dispatcher.confirmExit();
      await tester.pumpAndSettle();
      await tester.tap(find.text('退出'));
      await tester.pumpAndSettle();
      await exiting;
      expect(calls, isNot(contains('hide')));
      expect(calls.where((call) => call == 'destroy'), hasLength(1));
      expect(calls.indexOf('shutdown'), lessThan(calls.indexOf('destroy')));
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      router.dispose();
      await platform.dispose();
      messenger.setMockMethodCallHandler(channel, null);
    }
  });

  testWidgets('failed exit can be confirmed again', (tester) async {
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Scaffold(body: Text('Home')),
        ),
      ],
    );
    var attempts = 0, exits = 0;
    final dispatcher = AppBackDispatcher(
      router: router,
      platform: PlatformServices(),
      closeDrawer: () => false,
      shutdown: () async {
        if (++attempts == 1) throw StateError('close failed');
      },
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemNavigator.pop') exits++;
        return null;
      },
    );
    try {
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();
      for (var i = 0; i < 2; i++) {
        final exit = dispatcher.confirmExit();
        await tester.pumpAndSettle();
        expect(find.text('退出 Zero Player？'), findsOneWidget);
        await tester.tap(find.text('退出'));
        await tester.pumpAndSettle();
        await exit;
        if (i == 0) expect(tester.takeException(), isA<StateError>());
      }
      expect(attempts, 2);
      expect(exits, 1);
    } finally {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      router.dispose();
    }
  });
}
