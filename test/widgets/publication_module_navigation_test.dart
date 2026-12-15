import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zero_player/app/shell.dart';
import 'package:zero_player/features/publications/presentation/cloud_resources_page.dart';
import 'package:zero_player/features/publications/presentation/publications_page.dart';

import '../../test_support/mobile_app_fixture.dart';

void main() {
  testWidgets(
    'cloud switch cancels its overlays and keeps publication routes',
    _disableCloud,
  );
  testWidgets(
    'publication switch filters entries while cloud stays usable',
    _disablePublications,
  );
}

Future<void> _disableCloud(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  await tester.runAsync(() => fixture.initialize(appHome: '/cloud-resources'));
  try {
    await fixture.pump(tester, size: const Size(390, 1120));
    final router = GoRouter.of(tester.element(find.byType(AppShell)));
    expect(router.state.uri.path, '/cloud-resources');
    await tester.tap(find.text('解析分享'));
    await fixture.settle(tester);
    expect(find.text('未找到可识别的 HTTP(S) 分享或文件链接'), findsOneWidget);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await fixture.settle(tester);
    expect(find.text('搜索网盘资源'), findsOneWidget);
    await tester.tap(find.text('链接下载'));
    await fixture.settle(tester);
    await tester.tap(find.text('网盘账号'));
    await fixture.settle(tester);
    await tester.tap(
      find.descendant(
        of: find.widgetWithText(ListTile, '123 云盘'),
        matching: find.text('登录'),
      ),
    );
    await fixture.settle(tester);
    expect(find.text('登录 123 云盘'), findsOneWidget);
    expect(
      tester
          .widgetList<TextField>(
            find.descendant(
              of: find.widgetWithText(AlertDialog, '登录 123 云盘'),
              matching: find.byType(TextField),
            ),
          )
          .where((field) => field.obscureText),
      hasLength(1),
    );
    await tester.tap(find.text('取消'));
    await fixture.settle(tester);
    await tester.tap(find.text('添加访问令牌'));
    await fixture.settle(tester);
    expect(find.text('输入百度网盘访问令牌'), findsOneWidget);

    final module = fixture.services.publications;
    module.cloudAccounts.useUc('__pus=fixture; __puus=fixture');
    final previous = module.cloudAccess.value;
    await tester.runAsync(
      () => fixture.services.settings.update({'cloudResourcesEnabled': false}),
    );
    await fixture.settle(tester);
    expect(previous.isCancelled, isTrue);
    expect(module.cloudAccounts.uc, isNull);
    expect(router.state.uri.path, '/discover');
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.widgetWithText(ListTile, '网盘资源'), findsNothing);
    expect(find.widgetWithText(ListTile, '出版图书'), findsOneWidget);

    router.go('/downloads');
    await fixture.settle(tester);
    expect(find.text('出版图书任务'), findsOneWidget);
    expect(find.text('网盘资源下载'), findsNothing);
    router.go('/cloud-resources');
    await fixture.settle(tester);
    expect(router.state.uri.path, '/discover');
    expect(find.text('网盘资源已停用'), findsOneWidget);
    router.go('/publications?tab=library');
    await fixture.waitFor(
      tester,
      () => find.byType(PublicationsPage).evaluate().isNotEmpty,
    );
    expect(router.state.uri.path, '/publications');

    router.go('/settings');
    await fixture.settle(tester);
    await tester.tap(find.widgetWithText(ListTile, '通用'));
    await fixture.settle(tester);
    await tester.tap(find.widgetWithText(ListTile, '启动与模块'));
    await fixture.settle(tester);
    final control = find.widgetWithText(SwitchListTile, '启用网盘资源');
    await tester.ensureVisible(control);
    expect(tester.widget<SwitchListTile>(control).value, isFalse);
    await tester.tap(control);
    await fixture.waitFor(tester, () => module.cloudsEnabled);
    expect(previous.isCancelled, isTrue);
    expect(module.cloudAccess.value.isCancelled, isFalse);
    expect(tester.takeException(), isNull);
  } finally {
    await fixture.finish(tester);
  }
}

Future<void> _disablePublications(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  await tester.runAsync(() => fixture.initialize(appHome: '/publications'));
  try {
    await tester.runAsync(
      () => fixture.services.settings.update({'publicationsEnabled': false}),
    );
    await fixture.pump(tester, size: const Size(390, 1120));
    final router = GoRouter.of(tester.element(find.byType(AppShell)));
    expect(router.state.uri.path, '/discover');
    expect(find.widgetWithText(ListTile, '出版图书'), findsNothing);
    expect(find.widgetWithText(ListTile, '网盘资源'), findsOneWidget);

    router.go('/downloads');
    await fixture.settle(tester);
    expect(find.text('出版图书任务'), findsNothing);
    expect(find.text('网盘资源下载'), findsOneWidget);
    await tester.tap(find.text('网盘资源下载'));
    await fixture.settle(tester);
    expect(router.state.uri.path, '/cloud-resources');
    final cloud = tester.widget<CloudResourcesPage>(
      find.byType(CloudResourcesPage),
    );
    expect(cloud.onOpenLibrary, isNull);
    expect(cloud.onOpenTasks, isNull);
    expect(find.text('解析分享'), findsOneWidget);
    expect(find.text('网盘账号'), findsOneWidget);

    router.go('/settings');
    await fixture.settle(tester);
    await tester.tap(find.widgetWithText(ListTile, '通用'));
    await fixture.settle(tester);
    await tester.tap(find.widgetWithText(ListTile, '启动与模块'));
    await fixture.settle(tester);
    final control = find.widgetWithText(SwitchListTile, '启用出版图书');
    await tester.ensureVisible(control);
    expect(tester.widget<SwitchListTile>(control).value, isFalse);
    await tester.tap(control);
    await fixture.waitFor(
      tester,
      () => fixture.services.settings.value.publicationsEnabled,
    );
    await tester.binding.handlePopRoute();
    await fixture.settle(tester);
    await tester.binding.handlePopRoute();
    await fixture.settle(tester);

    router.go('/downloads');
    await fixture.settle(tester);
    expect(find.text('出版图书任务'), findsOneWidget);
    router.go('/cloud-resources');
    await fixture.settle(tester);
    final restored = tester.widget<CloudResourcesPage>(
      find.byType(CloudResourcesPage),
    );
    expect(restored.onOpenLibrary, isNotNull);
    expect(restored.onOpenTasks, isNotNull);
    expect(tester.takeException(), isNull);
  } finally {
    await fixture.finish(tester);
  }
}
