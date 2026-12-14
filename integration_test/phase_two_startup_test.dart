import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/app/product_app.dart';
import 'package:zero_player/app/shell.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/settings/presentation/app_home_preference.dart';

import '../test_support/fake_player_engine.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'offline startup invitation, saved home and return to Discover survive restart',
    (tester) async {
      final root = await Directory.systemTemp.createTemp('phase-two-startup-');
      final boundary = GlobalKey();
      AppServices? services;
      try {
        services = await _openServices(root);
        await _mount(tester, services, boundary);
        var router = _router(tester);
        expect(router.state.uri.path, '/discover');
        expect(find.text('从这里开始'), findsOneWidget);
        expect(find.text('从这里开始探索'), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text('是否设置监管模式？'), findsOneWidget);
        expect(services.settings.value.navigationGuideSeen, isFalse);
        expect(services.installationAccess.introductionSeen, isFalse);
        await _capture(boundary);

        await tester.tap(find.byTooltip('关闭监管邀请'));
        await _wait(
          tester,
          () => services!.installationAccess.introductionSeen,
        );
        await tester.pumpAndSettle();
        expect(find.text('是否设置监管模式？'), findsNothing);
        expect(services.installationAccess.adultVerified, isFalse);
        expect(services.settings.value.filterAdult, isTrue);
        await expectLater(
          services.settings.update({'filterAdult': false}),
          throwsFormatException,
        );

        router.go('/settings');
        await tester.pumpAndSettle();
        await _chooseLocalHome(tester);
        await _wait(tester, () => services!.settings.value.appHome == '/local');
        await tester.pumpAndSettle();
        expect(router.state.uri.path, '/settings');
        expect(find.textContaining('本地视频 · 下次普通启动生效'), findsOneWidget);

        await _unmount(tester);
        await services.close();
        services = await _openServices(root);
        expect(services.settings.value.appHome, '/local');
        expect(services.installationAccess.introductionSeen, isTrue);
        expect(services.installationAccess.adultVerified, isFalse);
        await _mount(tester, services, boundary);
        router = _router(tester);
        expect(router.state.uri.path, '/local');
        expect(find.text('从这里开始探索'), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        await tester.pumpAndSettle();
        expect(router.state.uri.path, '/discover');
        expect(find.text('是否设置监管模式？'), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.text('退出 Zero Player？'), findsOneWidget);
        await tester.tap(find.text('继续使用'));
        await tester.pumpAndSettle();
        expect(router.state.uri.path, '/discover');
        expect(find.byType(AlertDialog), findsNothing);
        expect(services.settings.value.filterAdult, isTrue);
        expect(tester.takeException(), isNull);
      } finally {
        await _unmount(tester);
        await services?.close();
        await root.delete(recursive: true);
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
  testWidgets(
    'Windows shell keeps module search and return shortcuts at scaled sizes',
    _verifyScaledWindowsNavigation,
    skip: !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

Future<void> _verifyScaledWindowsNavigation(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('phase-two-scale-');
  final services = await _openServices(root);
  final display = tester.view;
  debugPrint(
    'Windows native startup view ${display.physicalSize} DPR ${display.devicePixelRatio}',
  );
  try {
    await services.settings.update({'appHome': '/cloud-resources'});
    await _mount(tester, services, GlobalKey());
    final router = _router(tester);
    for (final (scale, size) in [
      (1.0, const Size(1100, 740)),
      (1.25, const Size(960, 640)),
      (1.5, const Size(800, 580)),
      (2.0, const Size(740, 520)),
    ]) {
      display.devicePixelRatio = scale;
      display.physicalSize = size * scale;
      router.go('/cloud-resources');
      await tester.pumpAndSettle();
      expect(router.state.uri.path, '/cloud-resources');
      expect(
        MediaQuery.devicePixelRatioOf(tester.element(find.byType(AppShell))),
        scale,
      );
      await tester.tap(find.text('链接下载').hitTestable());
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      final field = find.byWidgetPredicate(
        (widget) =>
            widget is TextField && widget.decoration?.labelText == '搜索网盘资源',
      );
      await _wait(tester, () => field.evaluate().isNotEmpty);
      expect(
        tester.widget<TextField>(field).focusNode!.hasFocus,
        isTrue,
        reason: 'DPR $scale',
      );
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pumpAndSettle();
      expect(router.state.uri.path, '/discover');
      expect(tester.takeException(), isNull);
    }
  } finally {
    display.resetPhysicalSize();
    display.resetDevicePixelRatio();
    await _unmount(tester);
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<AppServices> _openServices(Directory root) async {
  final services = AppServices.scoped(
    root,
    AppDatabase(File('${root.path}/phase-two.sqlite')),
    radioEngine: FakePlayerEngine.new,
    musicEngine: FakePlayerEngine.new,
  );
  try {
    await services.supervision.load();
    await services.settings.load();
    await services.settings.update({
      'recommendation': 'off',
      'backgroundProbe': false,
      'bookSiteAutoCheck': false,
      'navigationGuideSeen': false,
      'startFullscreen': false,
    });
    return services;
  } catch (_) {
    await services.close();
    rethrow;
  }
}

Future<void> _mount(
  WidgetTester tester,
  AppServices services,
  GlobalKey boundary,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [servicesProvider.overrideWithValue(services)],
      child: RepaintBoundary(key: boundary, child: const ProductApp()),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}

GoRouter _router(WidgetTester tester) =>
    GoRouter.of(tester.element(find.byType(AppShell)));

Future<void> _chooseLocalHome(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(ListTile, '通用'));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(ListTile, '启动与模块'));
  await tester.pumpAndSettle();
  await tester.tap(find.byType(AppHomePreference));
  await tester.pumpAndSettle();
  final local = find.descendant(
    of: find.byType(SimpleDialog),
    matching: find.text('本地视频'),
  );
  await tester.ensureVisible(local);
  await tester.tap(local);
  await tester.pumpAndSettle();
}

Future<void> _wait(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 100 && !ready(); i++) {
    await tester.pump(const Duration(milliseconds: 50));
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(ready(), isTrue, reason: 'Startup operation did not complete');
}

Future<void> _capture(GlobalKey boundary) async {
  final image =
      await (boundary.currentContext!.findRenderObject()!
              as RenderRepaintBoundary)
          .toImage();
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    const configuredRoot = String.fromEnvironment('PROJECT_ROOT');
    final project = configuredRoot.isEmpty
        ? Directory.current.path
        : configuredRoot;
    final file = File('$project/build/phase-two-discover-windows.png');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(data!.buffer.asUint8List());
  } finally {
    image.dispose();
  }
}
