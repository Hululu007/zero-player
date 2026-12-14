import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zero_player/app/app_destinations.dart';
import 'package:zero_player/app/local_open_startup.dart';
import 'package:zero_player/app/shell.dart';
import '../../test_support/mobile_app_fixture.dart';

void main() {
  late MobileAppFixture fixture;
  setUp(() async {
    fixture = MobileAppFixture();
    await fixture.initialize(appHome: '/discover');
  });
  tearDown(() {
    LocalOpenStartup.path = null;
    debugDefaultTargetPlatformOverride = null;
  });

  GoRouter routerOf(WidgetTester tester) =>
      GoRouter.of(tester.element(find.byType(AppShell)));

  testWidgets('fresh home opens discover and root back returns there first', (
    tester,
  ) async {
    await tester.runAsync(
      () => fixture.services.settings.update({'navigationGuideSeen': false}),
    );
    await fixture.pump(tester);
    final router = routerOf(tester);
    expect(router.state.uri.path, '/discover');
    expect(find.text('从这里开始'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    router.go('/settings');
    await fixture.settle(tester);
    await tester.binding.handlePopRoute();
    await fixture.settle(tester);
    expect(router.state.uri.path, '/discover');
    expect(find.text('退出 Zero Player？'), findsNothing);
    await tester.binding.handlePopRoute();
    await fixture.settle(tester);
    expect(find.text('退出 Zero Player？'), findsOneWidget);
    await tester.tap(find.text('继续使用'));
    await fixture.settle(tester);
    expect(router.state.uri.path, '/discover');
    await fixture.finish(tester);
  });

  testWidgets(
    'chosen home applies on launch and settings never navigates now',
    (tester) async {
      await tester.runAsync(
        () => fixture.services.settings.update({'appHome': '/reading'}),
      );
      await fixture.pump(tester);
      final router = routerOf(tester);
      expect(router.state.uri.path, '/reading');
      router.go('/settings');
      await fixture.settle(tester);
      expect(find.widgetWithText(ListTile, '监管'), findsOneWidget);
      expect(find.widgetWithText(ListTile, '模块设置'), findsOneWidget);
      await tester.tap(find.widgetWithText(ListTile, '通用'));
      await fixture.settle(tester);
      await tester.tap(find.widgetWithText(ListTile, '启动与模块'));
      await fixture.settle(tester);
      await tester.tap(find.text('启动首页'));
      await fixture.settle(tester);
      await tester.tap(find.text('发现').last);
      await fixture.waitFor(
        tester,
        () => fixture.services.settings.value.appHome == '/discover',
      );
      expect(router.state.uri.path, '/settings');
      await tester.binding.handlePopRoute();
      await fixture.settle(tester);
      expect(find.widgetWithText(ListTile, '启动与模块'), findsOneWidget);
      expect(find.text('启动首页'), findsNothing);
      await tester.binding.handlePopRoute();
      await fixture.settle(tester);
      expect(find.widgetWithText(ListTile, '通用'), findsOneWidget);
      expect(router.state.uri.path, '/settings');
      await fixture.finish(tester);
    },
  );

  testWidgets('TV unavailable chosen home falls back to discover', (
    tester,
  ) async {
    fixture.services.platform.television = true;
    await tester.runAsync(
      () => fixture.services.settings.update({'appHome': '/publications'}),
    );
    await fixture.pump(tester, size: const Size(1100, 820));
    expect(routerOf(tester).state.uri.path, '/discover');
    expect(find.widgetWithText(ListTile, '出版图书'), findsNothing);
    expect(find.widgetWithText(ListTile, '网络小说'), findsOneWidget);
    await fixture.finish(tester);
  });

  testWidgets(
    'module toolbar and total settings share the current preference',
    (tester) async {
      await fixture.pump(tester, size: const Size(1100, 820));
      final router = routerOf(tester);
      router.go('/local');
      await fixture.settle(tester);
      await tester.tap(find.byTooltip('本模块设置'));
      await fixture.settle(tester);
      final gestures = find.widgetWithText(SwitchListTile, '播放屏幕手势');
      final initial = fixture.services.settings.value.gestures;
      expect(tester.widget<SwitchListTile>(gestures).value, initial);
      await tester.tap(gestures);
      await fixture.waitFor(
        tester,
        () => fixture.services.settings.value.gestures != initial,
      );
      await tester.binding.handlePopRoute();
      await fixture.settle(tester);
      expect(router.state.uri.path, '/local');

      router.go('/settings');
      await fixture.settle(tester);
      await tester.tap(find.widgetWithText(ListTile, '模块设置'));
      await fixture.settle(tester);
      final local = find.widgetWithText(ListTile, '本地视频');
      await tester.scrollUntilVisible(local, 200);
      await tester.tap(local);
      await fixture.settle(tester);
      expect(tester.widget<SwitchListTile>(gestures).value, !initial);
      expect(router.state.uri.path, '/settings');
      await fixture.finish(tester);
    },
  );

  testWidgets('file activation opens its target before the configured home', (
    tester,
  ) async {
    final path = '${fixture.directory.path}/missing.mp4';
    LocalOpenStartup.path = path;
    await fixture.pump(tester);
    final router = routerOf(tester);
    expect(router.state.uri.path, '/local');
    expect(router.state.uri.queryParameters['path'], path);
    expect(LocalOpenStartup.path, isNull);
    expect(find.text('从这里开始'), findsNothing);
    await fixture.finish(tester);
  });

  testWidgets('desktop root back and cancel keep discovery alive', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    await fixture.pump(tester, size: const Size(1100, 820));
    final router = routerOf(tester);
    router.go('/settings');
    await fixture.settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await fixture.settle(tester);
    expect(router.state.uri.path, '/settings');
    expect(fixture.services.platform.appFullscreen.value, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await fixture.settle(tester);
    expect(router.state.uri.path, '/discover');
    expect(find.text('退出 Zero Player？'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await fixture.settle(tester);
    expect(find.text('退出 Zero Player？'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await fixture.settle(tester);
    expect(find.text('退出 Zero Player？'), findsNothing);
    expect(router.state.uri.path, '/discover');
    await fixture.finish(tester);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('flat cloud entry returns to discover rather than prior module', (
    tester,
  ) async {
    await fixture.pump(tester);
    final router = routerOf(tester);
    router.go('/settings');
    await fixture.settle(tester);
    router.go('/cloud-resources', extra: AppNavigationOrigin.root);
    await fixture.settle(tester);
    await tester.binding.handlePopRoute();
    await fixture.settle(tester);
    expect(router.state.uri.path, '/discover');
    await fixture.finish(tester);
  });

  testWidgets('standalone page returns before leaving application fullscreen', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await fixture.pump(tester, size: const Size(1100, 820));
      final router = routerOf(tester);
      router.push('/supervision');
      await fixture.settle(tester);
      expect(router.state.uri.path, '/supervision');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await fixture.settle(tester);
      expect(router.state.uri.path, '/discover');
      expect(fixture.services.platform.appFullscreen.value, isTrue);
      expect(find.text('退出 Zero Player？'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await fixture.settle(tester);
      expect(fixture.services.platform.appFullscreen.value, isFalse);
      await fixture.finish(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('discover and more remain reachable at 320dp and large text', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await fixture.pump(tester, size: const Size(320, 740));
    final bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
    expect(bar.destinations, hasLength(4));
    expect(find.widgetWithText(NavigationDestination, '发现'), findsOneWidget);
    await tester.tap(find.widgetWithText(NavigationDestination, '更多'));
    await fixture.settle(tester);
    expect(find.byType(Drawer).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await fixture.finish(tester);
  });
}
