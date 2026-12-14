import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/settings/data/backup_service.dart';
import 'package:zero_player/features/settings/data/model_service_store.dart';
import 'package:zero_player/features/settings/presentation/settings_page.dart';
import 'package:zero_player/features/supervision/domain/supervision_rules.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Android model settings use Keystore across portrait and landscape',
    _checkModelSettings,
    skip: !Platform.isAndroid,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

const _fixtureKey = 'synthetic-native-keystore-value';
const _fixtureName = '离线模型夹具';

Future<void> _checkModelSettings(WidgetTester tester) async {
  final root = await (await getTemporaryDirectory()).createTemp(
    'phase-two-native-',
  );
  final services = AppServices.scoped(
    root,
    AppDatabase(File('${root.path}/phase-two.sqlite')),
  );
  try {
    await services.settings.load();
    await services.supervision.load();
    await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SettingsPage(services: services)),
      ),
    );
    final general = find.widgetWithText(ListTile, '通用');
    await _wait(
      tester,
      () =>
          general.evaluate().isNotEmpty &&
          _orientation(tester, general) == Orientation.portrait,
    );
    await tester.tap(general);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, '模型服务'));
    final add = find.widgetWithText(ListTile, '添加模型服务');
    await _wait(tester, () => add.evaluate().isNotEmpty);
    await tester.tap(add);
    await tester.pumpAndSettle();
    await _fillModel(tester);
    await tester.tap(find.text('保存到本机'));
    final configured = find.widgetWithText(ListTile, _fixtureName);
    await _wait(tester, () => configured.evaluate().isNotEmpty);
    await _verifyKeystore(services);

    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
    ]);
    await _wait(
      tester,
      () =>
          configured.evaluate().isNotEmpty &&
          _orientation(tester, configured) == Orientation.landscape,
    );
    await tester.ensureVisible(configured);
    await tester.tap(configured);
    await tester.pumpAndSettle();
    final replacement = find.widgetWithText(TextFormField, '新 API 密钥（可选）');
    expect(tester.widget<TextFormField>(replacement).controller!.text, isEmpty);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(configured, findsOneWidget);
    expect(tester.takeException(), isNull);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await SystemChrome.setPreferredOrientations([]);
    await services.close();
    await root.delete(recursive: true);
  }
}

Orientation _orientation(WidgetTester tester, Finder widget) =>
    MediaQuery.orientationOf(tester.element(widget));

Future<void> _fillModel(WidgetTester tester) async {
  for (final (label, input) in [
    ('服务名称', _fixtureName),
    ('HTTPS 服务地址', 'https://models.example/v1'),
    ('模型名称', 'emulator-fixture'),
    ('API 密钥', _fixtureKey),
  ]) {
    final field = find.widgetWithText(TextFormField, label);
    await tester.ensureVisible(field);
    await tester.enterText(field, input);
  }
  await tester.pump();
}

Future<void> _verifyKeystore(AppServices services) async {
  final store = ModelServiceStore(
    services.db,
    authorize: () => services.supervision.require(SensitiveOperation.settings),
  );
  final saved = (await store.list()).single;
  final rows = await services.db.rows(
    "SELECT value FROM app_meta WHERE key GLOB 'reader-model-secret:*'",
  );
  expect(rows.single['value'], isNot(contains(_fixtureKey)));
  final secret = await store.readSecret(saved);
  try {
    expect(utf8.decode(secret) == _fixtureKey, isTrue);
  } finally {
    secret.fillRange(0, secret.length, 0);
  }
  final backup = await BackupService(services.db).export();
  expect(backup, isNot(contains(_fixtureKey)));
  expect(backup, isNot(contains('reader-model-secret:')));
  final target = AppDatabase.memory();
  try {
    final importer = BackupService(target);
    await importer.restore(await importer.preview(backup));
    final restored = ModelServiceStore(target, authorize: () {});
    expect((await restored.list()).single, saved);
    expect(await restored.hasSecret(saved), isFalse);
  } finally {
    await target.close();
  }
}

Future<void> _wait(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 150 && !ready(); i++) {
    await tester.pump(const Duration(milliseconds: 20));
    await Future<void>.delayed(const Duration(milliseconds: 40));
  }
  expect(ready(), isTrue);
}
