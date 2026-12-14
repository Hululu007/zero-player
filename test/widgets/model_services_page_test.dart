import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/settings/application/model_service_catalog.dart';
import 'package:zero_player/features/settings/application/model_service_probe.dart';
import 'package:zero_player/features/settings/data/backup_service.dart';
import 'package:zero_player/features/settings/data/model_scene_bindings.dart';
import 'package:zero_player/features/settings/data/model_service_store.dart';
import 'package:zero_player/features/settings/presentation/model_services_page.dart';
import 'package:zero_player/features/settings/presentation/settings_page.dart';
import 'package:zero_player/features/supervision/domain/supervision_rules.dart';

import '../../test_support/mobile_app_fixture.dart';
import '../../test_support/model_http_fixture.dart';
import '../../test_support/model_service_fixture.dart';

void main() {
  testWidgets(
    'settings stores a Windows user-protected model key and removes it on request',
    _checkModelSettings,
    skip: !Platform.isWindows,
  );
  testWidgets(
    'an Azure Translator resource keeps its region and device-bound key',
    (tester) => _checkModelSettings(
      tester,
      protocol: ModelServiceProtocol.azureTranslator,
    ),
    skip: !Platform.isWindows,
  );
  testWidgets(
    'an Azure Speech resource keeps its standard voice and device-bound key',
    (tester) =>
        _checkModelSettings(tester, protocol: ModelServiceProtocol.azureSpeech),
    skip: !Platform.isWindows,
  );
  testWidgets(
    'model settings binds a scene and leaves the other scenes local',
    _checkSceneSettings,
    skip: !Platform.isWindows,
  );
  for (final protocol in [
    ModelServiceProtocol.openAiCompatible,
    ModelServiceProtocol.messages,
    ModelServiceProtocol.gemini,
  ]) {
    testWidgets(
      '${protocol.name} model catalog is fetched on request and saves the chosen ID',
      (tester) => _selectCatalogModel(tester, protocol),
      skip: !Platform.isWindows,
    );
  }
  for (final background in [false, true]) {
    testWidgets(
      background
          ? 'backgrounding the model editor stops a streaming test'
          : 'revoking settings authorization stops a streaming test',
      (tester) => _cancelModelProbe(tester, background: background),
      skip: !Platform.isWindows,
    );
  }
}

Future<void> _selectCatalogModel(
  WidgetTester tester,
  ModelServiceProtocol protocol,
) async {
  final fixture = MobileAppFixture();
  await tester.runAsync(fixture.initialize);
  addTearDown(() => fixture.finish(tester));
  final store = fixtureModelStore(fixture.services.db);
  final gemini = protocol == ModelServiceProtocol.gemini;
  final version = gemini ? 'v1beta' : 'v1';
  final endpoint = Uri.https('models.example', '/$version/models');
  final http = ModelHttpFixture(
    endpoint,
    (_) => (
      status: 200,
      headers: {'content-type': 'application/json'},
      body: Stream.value(
        utf8.encode(
          gemini
              ? '{"models":[{"name":"models/catalog-model-a"},{"name":"models/catalog-model-b"}]}'
              : '{"data":[{"id":"catalog-model-a"},{"id":"catalog-model-b"}]}',
        ),
      ),
    ),
    expectedMethod: 'GET',
  );
  await tester.pumpWidget(
    MaterialApp(
      home: ModelServicesPage(
        store: store,
        supervision: fixture.services.supervision,
        catalog: ModelServiceCatalog(
          client: () => http.run(MediaHttpClient.new),
        ),
      ),
    ),
  );
  final add = find.widgetWithText(ListTile, '添加模型服务');
  await fixture.waitFor(tester, () => add.evaluate().isNotEmpty);
  await tester.tap(add);
  await tester.pumpAndSettle();
  if (protocol != ModelServiceProtocol.openAiCompatible) {
    await tester.tap(
      find.byType(DropdownButtonFormField<ModelServiceProtocol>),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(protocol.label).last);
    await tester.pumpAndSettle();
  }
  for (final (label, text) in [
    ('服务名称', '目录选择夹具'),
    ('HTTPS 服务地址', 'https://models.example/$version'),
    ('API 密钥', 'synthetic-catalog-credential'),
  ]) {
    final input = find.widgetWithText(TextFormField, label);
    await tester.ensureVisible(input);
    await tester.enterText(input, text);
  }
  expect(http.opened, isEmpty);
  final fetch = find.widgetWithText(OutlinedButton, '获取模型列表');
  await tester.ensureVisible(fetch);
  await tester.tap(fetch);
  final picker = find.byType(DropdownButton<String>);
  await fixture.waitFor(tester, () => picker.evaluate().isNotEmpty);
  await tester.ensureVisible(picker);
  await tester.tap(picker);
  await tester.pumpAndSettle();
  await tester.tap(find.text('catalog-model-b').last);
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(FilledButton, '保存到本机'));
  await fixture.waitFor(
    tester,
    () => find.widgetWithText(ListTile, '目录选择夹具').evaluate().isNotEmpty,
  );
  final profiles = await tester.runAsync(store.list);
  expect(profiles?.single.model, 'catalog-model-b');
  expect(profiles?.single.protocol, protocol);
  expect(http.opened, [endpoint]);
  expect(http.sent.single.bytes, isEmpty);
}

Future<void> _cancelModelProbe(
  WidgetTester tester, {
  required bool background,
}) async {
  final fixture = MobileAppFixture();
  await tester.runAsync(fixture.initialize);
  addTearDown(() => fixture.finish(tester));
  var listening = false;
  final response = StreamController<List<int>>(
    onListen: () => listening = true,
  );
  addTearDown(() => response.close().ignore());
  final http = ModelHttpFixture(
    Uri.https('models.example', '/v1/chat/completions'),
    (_) => (
      status: 200,
      headers: {'content-type': 'application/json'},
      body: response.stream,
    ),
  );
  await tester.pumpWidget(
    MaterialApp(
      home: ModelServicesPage(
        store: fixtureModelStore(fixture.services.db),
        supervision: fixture.services.supervision,
        probe: ModelServiceProbe(client: () => http.run(MediaHttpClient.new)),
      ),
    ),
  );
  final add = find.widgetWithText(ListTile, '添加模型服务');
  await fixture.waitFor(tester, () => add.evaluate().isNotEmpty);
  await tester.tap(add);
  await tester.pumpAndSettle();
  for (final (label, value) in [
    ('HTTPS 服务地址', 'https://models.example/v1'),
    ('模型名称', 'fixture-probe'),
    ('API 密钥', 'synthetic-widget-probe'),
  ]) {
    final field = find.widgetWithText(TextFormField, label);
    await tester.ensureVisible(field);
    await tester.enterText(field, value);
  }
  final testButton = find.widgetWithText(OutlinedButton, '测试文本生成');
  await tester.ensureVisible(testButton);
  await tester.tap(testButton);
  await tester.pumpAndSettle();
  expect(http.sent, isEmpty);
  await tester.tap(find.widgetWithText(FilledButton, '发送样本'));
  await fixture.waitFor(tester, () => listening);
  expect(http.sent, hasLength(1));
  if (background) {
    addTearDown(() => _modelProbeLifecycle(tester, AppLifecycleState.resumed));
    await _modelProbeLifecycle(tester, AppLifecycleState.paused);
  } else {
    fixture.services.supervision.invalidatePermissions();
  }
  response.add(
    utf8.encode(
      '{"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"OK"}}]}',
    ),
  );
  var responseClosed = false;
  unawaited(response.close().then((_) => responseClosed = true));
  if (background) {
    await _modelProbeLifecycle(tester, AppLifecycleState.resumed);
  }
  await fixture.waitFor(tester, () => http.aborted == 1 && responseClosed);
  await tester.pumpAndSettle();
  expect(find.text('文本生成 · 通过'), findsNothing);
  expect(find.text('等待样本测试完成'), findsNothing);
  expect(tester.widget<OutlinedButton>(testButton).onPressed, isNotNull);
}

Future<void> _modelProbeLifecycle(
  WidgetTester tester,
  AppLifecycleState state,
) => tester.binding.defaultBinaryMessenger.handlePlatformMessage(
  SystemChannels.lifecycle.name,
  const StringCodec().encodeMessage(state.toString()),
  (_) {},
);

Future<void> _checkSceneSettings(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  await tester.runAsync(fixture.initialize);
  addTearDown(() => fixture.finish(tester));
  final store = fixtureModelStore(fixture.services.db);
  final textModel = (await tester.runAsync(() async {
    final selected = await saveFixtureModel(
      store,
      label: '文本选择夹具',
      endpoint: Uri.https('models.example', '/v1'),
    );
    await saveFixtureModel(
      store,
      label: '仅语音夹具',
      endpoint: Uri.https('speech.example', '/synthesis'),
      protocol: ModelServiceProtocol.azureSpeech,
    );
    return selected;
  }))!;
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(body: SettingsPage(services: fixture.services)),
    ),
  );
  await tester.tap(find.widgetWithText(ListTile, '通用'));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(ListTile, '模型服务'));
  final scenes = find.widgetWithText(ListTile, '按用途选择模型');
  await fixture.waitFor(tester, () => scenes.evaluate().isNotEmpty);
  await tester.tap(scenes);
  final translation = find.widgetWithText(ListTile, 'AI 翻译');
  await fixture.waitFor(tester, () => translation.evaluate().isNotEmpty);
  await tester.tap(translation);
  await tester.pumpAndSettle();
  expect(find.widgetWithText(ListTile, '仅语音夹具'), findsNothing);
  await tester.tap(find.widgetWithText(ListTile, '文本选择夹具'));
  await fixture.waitFor(
    tester,
    () => find
        .text('文本选择夹具 · fixture-model · 推理强度 服务默认 · 已选择配置')
        .evaluate()
        .isNotEmpty,
  );
  await tester.tap(find.byTooltip('AI 翻译的推理强度'));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(SimpleDialogOption, '低'));
  await fixture.waitFor(
    tester,
    () => find.textContaining('推理强度 低').evaluate().isNotEmpty,
  );
  final defaults = ModelSceneBindings(store);
  final selected = await tester.runAsync(
    () => defaults.resolve(ModelScene.translation, () {}),
  );
  expect(selected?.service, textModel);
  expect(selected?.choice.reasoning, ModelReasoningEffort.low);
  final summary = await tester.runAsync(
    () => defaults.resolve(ModelScene.summary, () {}),
  );
  expect(summary?.status, ModelBindingStatus.local);
  expect(tester.takeException(), isNull);
}

Future<void> _checkModelSettings(
  WidgetTester tester, {
  ModelServiceProtocol protocol = ModelServiceProtocol.openAiCompatible,
}) async {
  final f = MobileAppFixture();
  await tester.runAsync(f.initialize);
  addTearDown(() => f.finish(tester));
  final db = f.services.db;
  final store = ModelServiceStore(
    db,
    authorize: () =>
        f.services.supervision.require(SensitiveOperation.settings),
  );
  const key = 'fixture-only-model-key';
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(body: SettingsPage(services: f.services)),
    ),
  );
  await tester.tap(find.widgetWithText(ListTile, '通用'));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(ListTile, '模型服务'));
  await f.waitFor(
    tester,
    () => find.widgetWithText(ListTile, '添加模型服务').evaluate().isNotEmpty,
  );
  await tester.tap(find.widgetWithText(ListTile, '添加模型服务'));
  await tester.pumpAndSettle();
  final endpoint = await _fillService(tester, key, protocol);
  await tester.tap(find.text('保存到本机'));
  await f.waitFor(
    tester,
    () => find.widgetWithText(ListTile, '合成服务').evaluate().isNotEmpty,
  );
  final service = (await tester.runAsync(store.list))!.single;
  expect(service.protocol, protocol);
  expect(service.endpoint.toString(), endpoint);
  expect(
    service.region,
    protocol == ModelServiceProtocol.azureTranslator ? 'eastus2' : null,
  );
  expect(service.model, switch (protocol) {
    ModelServiceProtocol.azureSpeech => 'zh-CN-XiaoxiaoNeural',
    ModelServiceProtocol.azureTranslator => '',
    _ => 'fixture-model',
  });
  await _checkProtection(tester, f, store, service, key);
  await tester.tap(find.widgetWithText(ListTile, '合成服务'));
  await tester.pumpAndSettle();
  final secretField = tester.widget<TextFormField>(
    find.widgetWithText(TextFormField, '新 API 密钥（可选）'),
  );
  expect(secretField.controller!.text, isEmpty);
  await tester.tap(find.text('取消'));
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('移除配置'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('移除'));
  await f.waitFor(tester, () => find.text('尚未配置模型服务').evaluate().isNotEmpty);
  expect(await tester.runAsync(store.list), isEmpty);
  final rows = await tester.runAsync(
    () => db.rows(
      "SELECT key FROM app_meta WHERE key GLOB 'reader-model-secret:*'",
    ),
  );
  expect(rows, isEmpty);
  expect(tester.takeException(), isNull);
}

Future<String> _fillService(
  WidgetTester tester,
  String key,
  ModelServiceProtocol protocol,
) async {
  final translator = protocol == ModelServiceProtocol.azureTranslator;
  final azureSpeech = protocol == ModelServiceProtocol.azureSpeech;
  final endpoint = switch (protocol) {
    ModelServiceProtocol.azureTranslator =>
      'https://api.cognitive.microsofttranslator.com',
    ModelServiceProtocol.azureSpeech =>
      'https://speech-fixture.example/cognitiveservices/v1',
    _ => 'https://models.example/v1',
  };
  if (protocol != ModelServiceProtocol.openAiCompatible) {
    await tester.tap(
      find.byType(DropdownButtonFormField<ModelServiceProtocol>),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(protocol.label).last);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextFormField, '模型名称'), findsNothing);
    if (translator) {
      final field = find.widgetWithText(TextFormField, 'HTTPS 服务地址');
      expect(tester.widget<TextFormField>(field).controller!.text, endpoint);
    }
  }
  for (final (label, text) in [
    ('服务名称', '合成服务'),
    if (translator) ('资源区域（全局可留空）', 'EastUS2'),
    if (!translator) ...[
      ('HTTPS 服务地址', endpoint),
      if (azureSpeech)
        ('默认标准音色 ID', 'zh-CN-XiaoxiaoNeural')
      else
        ('模型名称', 'fixture-model'),
    ],
    ('API 密钥', key),
  ]) {
    final field = find.widgetWithText(TextFormField, label);
    await tester.ensureVisible(field);
    await tester.enterText(field, text);
  }
  await tester.pump();
  return endpoint;
}

Future<void> _checkProtection(
  WidgetTester tester,
  MobileAppFixture f,
  ModelServiceStore store,
  ModelService service,
  String key,
) async {
  await tester.runAsync(() async {
    final rows = await f.services.db.rows(
      "SELECT value FROM app_meta WHERE key GLOB 'reader-model-*'",
    );
    expect(rows, hasLength(2));
    expect(
      rows.every((row) => !(row['value'] as String).contains(key)),
      isTrue,
    );
    final decrypted = await store.readSecret(service);
    try {
      expect(utf8.decode(decrypted), key);
    } finally {
      decrypted.fillRange(0, decrypted.length, 0);
    }
    final backup = await BackupService(f.services.db).export();
    expect(backup, contains(ModelServiceStore.registryKey));
    expect(backup, isNot(contains(key)));
    expect(backup, isNot(contains('reader-model-secret:')));
    final restored = AppDatabase.memory();
    try {
      final transfer = BackupService(restored);
      await transfer.restore(await transfer.preview(backup));
      final restoredStore = ModelServiceStore(restored, authorize: () {});
      final recovered = (await restoredStore.list()).single;
      expect(recovered, service);
      expect(await restoredStore.hasSecret(recovered), isFalse);
      await expectLater(
        restoredStore.readSecret(recovered),
        throwsFormatException,
      );
    } finally {
      await restored.close();
    }
    await expectLater(
      store.save(
        label: service.label,
        protocol: service.protocol,
        endpoint: Uri.parse('https://other.example/v1'),
        model: service.model,
        secret: '',
        region: service.region,
        previous: service,
      ),
      throwsFormatException,
    );
    if (service.region != null) {
      await expectLater(
        store.save(
          label: service.label,
          protocol: service.protocol,
          endpoint: service.endpoint,
          model: service.model,
          secret: '',
          region: 'westus2',
          previous: service,
        ),
        throwsFormatException,
      );
    }
  });
}
