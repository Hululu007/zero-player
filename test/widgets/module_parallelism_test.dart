import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/settings/domain/book_parallelism.dart';
import 'package:zero_player/features/settings/domain/task_pool.dart';
import 'package:zero_player/features/settings/presentation/settings_page.dart';
import 'package:zero_player/features/settings/presentation/book_parallelism_dialog.dart';
import '../../test_support/mobile_app_fixture.dart';

void main() {
  testWidgets(
    'module settings expose only their own operations and save without changing peers',
    (tester) async {
      final f = MobileAppFixture();
      await tester.runAsync(() => f.initialize());
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 720);
      addTearDown(tester.view.reset);
      addTearDown(() => f.finish(tester));
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Column(
                children: [
                  for (final module in SettingsModule.values)
                    TextButton(
                      onPressed: () =>
                          showModuleSettings(context, f.services, module),
                      child: Text(module.name),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      Future<void> tap(Finder finder) async {
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      for (final module in SettingsModule.values) {
        await tap(find.text(module.name));
        if (module != SettingsModule.local) {
          final group = TaskGroup.values.byName(module.name);
          await tap(find.byKey(ValueKey(group)));
          final fields = optionsFor(group).toList();
          expect(
            find.byType(DropdownButton<int>),
            findsNWidgets(fields.length),
          );
          for (final option in fields) {
            expect(find.text(option.label), findsOneWidget);
          }
          if (group == TaskGroup.comics) {
            await tap(find.byKey(const ValueKey(BookPool.comic)));
            await tap(find.text('1').hitTestable().last);
            await tap(find.text('保存'));
            await f.settle(tester);
            final settings = f.services.settings.value;
            expect(settings.bookParallelism[BookPool.comic], 1);
            expect(settings.bookParallelism[BookPool.audio], 3);
          } else {
            await tap(find.text('取消'));
          }
        }
        await tester.pageBack();
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('automatic checks are opt-in and independent', (tester) async {
    final f = MobileAppFixture();
    await tester.runAsync(() => f.initialize());
    addTearDown(() => f.finish(tester));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SettingsPage(services: f.services)),
      ),
    );
    for (final label in ['通用', '网络与存储', '自动刷新与检测']) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    final settings = f.services.settings;
    expect(settings.value.radioAutoRefresh, isFalse);
    await tester.tap(find.text('自动刷新广播列表'));
    await f.settle(tester);
    await tester.runAsync(settings.load);
    await tester.pumpAndSettle();
    expect(settings.value.radioAutoRefresh, isTrue);
    expect(settings.value.liveAutoRefresh, isFalse);
    expect(settings.value.subscriptionAutoRefresh, isFalse);
    expect(settings.value.publicationAutoCheckEnabled, isFalse);
    expect(settings.value.backgroundProbe, isFalse);
    expect(settings.value.cinemaPickerAutoCheck, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'network overview links to all groups and reset only affects the selected group',
    (tester) async {
      final f = MobileAppFixture();
      await tester.runAsync(() async {
        await f.initialize();
        await f.services.settings.update({'liveManual': 2, 'radioManual': 3});
      });
      addTearDown(() => f.finish(tester));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: SettingsPage(services: f.services)),
        ),
      );
      for (final label in ['通用', '网络与存储', '分模块并发设置', '直播并发设置', '恢复默认', '保存']) {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }
      await f.settle(tester);
      expect(f.services.settings.value.limit(TaskPool.liveManual), 8);
      expect(f.services.settings.value.limit(TaskPool.radioManual), 3);
    },
  );
}
