import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zero_player/app/shell.dart';

import '../../test_support/mobile_app_fixture.dart';

void main() {
  late MobileAppFixture fixture;
  setUp(() async {
    fixture = MobileAppFixture();
    await fixture.initialize(appHome: '/discover');
  });

  testWidgets('Ctrl+K follows the active module and focuses its search field', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await _checkSearchScopes(fixture, tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}

Future<void> _checkSearchScopes(
  MobileAppFixture fixture,
  WidgetTester tester,
) async {
  await fixture.pump(tester, size: const Size(590, 844));
  final router = GoRouter.of(tester.element(find.byType(AppShell)));

  Future<void> search() async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> checkModule(String path, String label) async {
    router.go(path);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await search();
    expect(router.state.uri.path, path);
    final field = find.widgetWithText(TextField, label);
    await fixture.waitFor(
      tester,
      () =>
          field.evaluate().length == 1 &&
          tester.widget<TextField>(field).focusNode?.hasPrimaryFocus == true,
    );
  }

  await search();
  expect(router.state.uri.path, '/search');
  await checkModule('/music', '搜索歌名或歌手');
  await checkModule('/reading', '搜书名、作者或书籍链接');
  await checkModule('/cloud-resources', '搜索网盘资源');
  await checkModule('/music', '搜索歌名或歌手');

  await fixture.finish(tester);
}
