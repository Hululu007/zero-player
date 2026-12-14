import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zero_player/features/settings/data/model_service_store.dart';
import 'package:zero_player/features/settings/presentation/settings_page.dart';

import '../test_support/mobile_app_fixture.dart';
import '../test_support/catalog_probe_fixture.dart';
import '../test_support/model_upload_fixture.dart';

const _key = CatalogProbeFixture.key;
const _label = '合成模型服务';
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows) {
    setUpAll(
      () => binding.platformDispatcher.semanticsEnabledTestValue = false,
    );
    tearDownAll(binding.platformDispatcher.clearSemanticsEnabledTestValue);
  }
  for (final protocol in [
    ModelServiceProtocol.messages,
    ModelServiceProtocol.gemini,
  ]) {
    testWidgets(
      'settings selects a listed ${protocol.name} model and confirms a sample with the device-bound key',
      (tester) => _verifySettingsProbe(tester, CatalogProbeFixture(protocol)),
      skip: !(Platform.isWindows || Platform.isAndroid),
      timeout: const Timeout(Duration(minutes: 3)),
    );
  }
}

Future<void> _verifySettingsProbe(
  WidgetTester tester,
  CatalogProbeFixture probe,
) async {
  final useTestInput = !tester.testTextInput.isRegistered;
  if (useTestInput) {
    tester.testTextInput.register();
    addTearDown(tester.testTextInput.unregister);
  }
  final fixture = MobileAppFixture();
  await fixture.initialize();
  addTearDown(() => fixture.finish(tester));
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(body: SettingsPage(services: fixture.services)),
    ),
  );
  for (final item in ['通用', '模型服务', '添加模型服务']) {
    await tester.ensureVisible(find.widgetWithText(ListTile, item));
    await tester.tap(find.widgetWithText(ListTile, item));
    await tester.pumpAndSettle();
  }
  final tls = await probe.bind();
  final previous = HttpOverrides.current;
  HttpOverrides.global = ModelUploadFixture(tls);
  try {
    await _saveModel(tester, fixture, probe);
    await tester.tap(find.widgetWithText(ListTile, _label));
    await tester.pumpAndSettle();
    final keyInput = find.widgetWithText(TextFormField, '新 API 密钥（可选）');
    expect(tester.widget<TextFormField>(keyInput).controller!.text, isEmpty);
    await _verifyConfirmation(tester, fixture, probe);
    expect(tls.listenerErrors, isEmpty);
  } finally {
    HttpOverrides.global = previous;
    await tls.close();
  }
}

Future<void> _saveModel(
  WidgetTester tester,
  MobileAppFixture fixture,
  CatalogProbeFixture probe,
) async {
  final protocols = find.byType(DropdownButtonFormField<ModelServiceProtocol>);
  await tester.tap(protocols);
  await tester.pumpAndSettle();
  await tester.tap(find.text(probe.protocol.label).last);
  await tester.pumpAndSettle();
  for (final (label, value) in [
    ('服务名称', _label),
    ('HTTPS 服务地址', probe.base.toString()),
    ('API 密钥', _key),
  ]) {
    final input = find.widgetWithText(TextFormField, label);
    await tester.ensureVisible(input);
    await tester.enterText(input, value);
  }
  await _chooseCatalogModel(tester, fixture, probe);
  await tester.tap(find.widgetWithText(FilledButton, '保存到本机'));
  await fixture.waitFor(
    tester,
    () => find.widgetWithText(ListTile, _label).evaluate().isNotEmpty,
  );
}

Future<void> _chooseCatalogModel(
  WidgetTester tester,
  MobileAppFixture fixture,
  CatalogProbeFixture probe,
) async {
  final fetch = find.widgetWithText(OutlinedButton, '获取模型列表');
  await tester.ensureVisible(fetch);
  expect(probe.requests, isEmpty);
  await tester.tap(fetch);
  final picker = find.byType(DropdownButton<String>);
  await fixture.waitFor(tester, () => picker.evaluate().isNotEmpty);
  await tester.ensureVisible(picker);
  await tester.tap(picker);
  await tester.pumpAndSettle();
  expect(find.text('fixture-embedding'), findsNothing);
  await tester.tap(find.text(probe.model).last);
  await tester.pumpAndSettle();
  expect(probe.requests, [probe.page, probe.next]);
  debugPrintSynchronously(
    'ZP_AI_SETTINGS_CATALOG_VERIFIED selected=true requests=2',
  );
}

Future<void> _verifyConfirmation(
  WidgetTester tester,
  MobileAppFixture fixture,
  CatalogProbeFixture probe,
) async {
  final testButton = find.widgetWithText(OutlinedButton, '测试文本生成');
  await tester.ensureVisible(testButton);
  await tester.tap(testButton);
  await tester.pumpAndSettle();
  expect(find.text('POST ${probe.endpoint}'), findsOneWidget);
  expect(find.text('样本  请只回复 OK 两个字母。'), findsOneWidget);
  expect(find.text('生成上限  128 token'), findsOneWidget);
  expect(find.text(_key), findsNothing);
  expect(probe.requests, [probe.page, probe.next]);
  await tester.tap(find.widgetWithText(TextButton, '取消').last);
  await tester.pumpAndSettle();
  expect(probe.requests, [probe.page, probe.next]);
  await tester.tap(testButton);
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(FilledButton, '发送样本'));
  await fixture.waitFor(
    tester,
    () => find.text('文本生成 · 通过').evaluate().isNotEmpty,
  );
  expect(find.text('HTTPS 已响应 · HTTP 200'), findsOneWidget);
  expect(find.text('认证 · 通过'), findsOneWidget);
  expect(find.text('模型或资源 · 通过'), findsOneWidget);
  expect(find.text('服务报告用量  输入 9 · 输出 1 token'), findsOneWidget);
  expect(probe.requests, [probe.page, probe.next, probe.endpoint]);
  final profiles = await fixture.services.modelServices.list();
  expect(profiles.single.model, probe.model);
  expect(profiles.single.protocol, probe.protocol);
  debugPrintSynchronously(
    'ZP_AI_SETTINGS_PROBE_VERIFIED model=${probe.model} usage=9,1',
  );
}
