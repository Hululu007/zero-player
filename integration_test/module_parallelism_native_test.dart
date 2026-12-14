import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/settings/domain/book_parallelism.dart';
import 'package:zero_player/features/settings/domain/task_pool.dart';
import 'package:zero_player/features/settings/presentation/settings_page.dart';
import '../test_support/verified_temp_directory.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('module and network entries share the saved feature limits', (
    tester,
  ) async {
    final temp = await VerifiedTempDirectory.create('module-settings-');
    final services = AppServices.scoped(temp.directory, AppDatabase.memory());
    addTearDown(() async {
      await services.close();
      await temp.delete();
    });
    await services.supervision.load();
    await services.settings.load();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SettingsPage(services: services)),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> tap(Finder target) async {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await tap(find.text('模块设置'));
    await tap(find.widgetWithText(ListTile, '网络小说'));
    await tap(find.byKey(const ValueKey(TaskGroup.reading)));
    final download = find.byKey(const ValueKey(BookPool.text));
    await tap(download);
    await tester.tap(find.text('6').hitTestable().last);
    await tester.pumpAndSettle();
    await tap(find.text('保存'));
    await services.settings.load();
    expect(services.books.parallelism[BookPool.text], 6);
    expect(services.books.parallelism[BookPool.comic], 3);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    for (final name in ['通用', '网络与存储', '分模块并发设置', '网络小说并发设置']) {
      await tap(find.text(name));
    }
    expect(tester.widget<DropdownButton<int>>(download).value, 6);
    await tap(find.text('取消'));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}
