import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/data/book_store.dart';
import 'package:zero_player/features/books/data/book_vault.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/settings/data/backup_service.dart';
import 'package:zero_player/features/settings/data/model_scene_bindings.dart';
import 'package:zero_player/features/settings/data/model_service_store.dart';

import '../../test_support/model_service_fixture.dart';

final _book = Book(
  'fixture',
  BookKind.text,
  '绑定样书',
  '',
  Uri.https('reader.example', '/book'),
);
const _scene = ModelScene.translation;
void _allow() {}

void main() {
  test(
    'each scene resolves protocol-compatible defaults and independent book overrides',
    _bindings,
  );
  test('a new service revision never inherits an old binding', _revision);
  test(
    'reasoning is scoped to the selected use and freezes its identity',
    _reasoning,
  );
  test(
    'book bindings move to the vault and fresh backups require local configuration',
    _privateAndBackup,
  );
  test(
    'adding a key to a restored model requires a fresh choice for each scene',
    _restoreAndRebind,
  );
  test(
    'restoring an older profile cannot reactivate stale scene or book choices',
    _restoreOldProfile,
  );
}

BookStore _library() {
  final db = AppDatabase.memory();
  final store = BookStore(db);
  addTearDown(() async {
    store.vault.dispose();
    await db.close();
  });
  return store;
}

Future<void> _assign(
  ModelSceneBindings store,
  ModelScene scene,
  ModelBindingMode mode, {
  ModelService? service,
  ModelReasoningEffort reasoning = ModelReasoningEffort.automatic,
}) async => store.assign(
  scene: scene,
  previous: await store.load(_allow),
  mode: mode,
  service: service,
  reasoning: reasoning,
  check: _allow,
);

Future<void> _reasoning() async {
  final library = _library();
  final services = fixtureModelStore(library.db);
  final defaults = ModelSceneBindings(services);
  final local = defaults.forBook(library, _book);
  final profile = await saveFixtureModel(
    services,
    label: '推理夹具',
    endpoint: Uri.https('reasoning.example', '/v1'),
  );
  await _assign(
    defaults,
    ModelScene.rewrite,
    ModelBindingMode.service,
    service: profile,
  );
  final original = (await defaults.resolve(ModelScene.rewrite, _allow)).choice;
  await _assign(
    defaults,
    ModelScene.rewrite,
    ModelBindingMode.service,
    service: profile,
    reasoning: ModelReasoningEffort.low,
  );
  final inherited = (await local.resolve(ModelScene.rewrite, _allow)).choice;
  expect(inherited.reasoning, ModelReasoningEffort.low);
  expect(inherited.signature, isNot(original.signature));
  await _assign(
    local,
    ModelScene.rewrite,
    ModelBindingMode.service,
    service: profile,
    reasoning: ModelReasoningEffort.high,
  );
  expect(
    (await local.resolve(ModelScene.rewrite, _allow)).choice.reasoning,
    ModelReasoningEffort.high,
  );
  expect(
    (await defaults.resolve(ModelScene.rewrite, _allow)).choice,
    inherited,
  );
  expect(
    (await local.resolve(ModelScene.question, _allow)).choice.reasoning,
    ModelReasoningEffort.automatic,
  );
  await expectLater(
    _assign(
      defaults,
      ModelScene.speech,
      ModelBindingMode.service,
      service: profile,
      reasoning: ModelReasoningEffort.none,
    ),
    throwsFormatException,
  );
  await _assign(
    defaults,
    ModelScene.rewrite,
    ModelBindingMode.service,
    service: profile,
  );
  expect((await defaults.resolve(ModelScene.rewrite, _allow)).choice, original);
}

Future<void> _bindings() async {
  final library = _library();
  final services = fixtureModelStore(library.db);
  final defaults = ModelSceneBindings(services);
  final book = defaults.forBook(library, _book);
  expect((await book.resolve(_scene, _allow)).status, ModelBindingStatus.local);
  final first = await saveFixtureModel(
    services,
    label: '默认服务',
    endpoint: Uri.https('a.example', '/v1'),
  );
  final other = await saveFixtureModel(
    services,
    label: '本书服务',
    endpoint: Uri.https('b.example', '/v1'),
    protocol: ModelServiceProtocol.gemini,
  );
  final voice = await saveFixtureModel(
    services,
    label: '语音服务',
    endpoint: Uri.https('s.example', '/speech'),
    protocol: ModelServiceProtocol.azureSpeech,
  );
  final translator = await saveFixtureModel(
    services,
    label: '翻译服务',
    endpoint: Uri.https('t.example', '/translate'),
    protocol: ModelServiceProtocol.azureTranslator,
    model: '',
  );

  final empty = await defaults.load(_allow);
  await _assign(defaults, _scene, ModelBindingMode.service, service: first);
  await expectLater(
    defaults.assign(
      scene: ModelScene.summary,
      previous: empty,
      mode: ModelBindingMode.service,
      service: first,
      check: _allow,
    ),
    throwsFormatException,
  );
  await _assign(
    defaults,
    ModelScene.speech,
    ModelBindingMode.service,
    service: voice,
  );
  await _assign(
    defaults,
    ModelScene.onlineTranslation,
    ModelBindingMode.service,
    service: translator,
  );
  await expectLater(
    _assign(defaults, _scene, ModelBindingMode.service, service: translator),
    throwsFormatException,
  );
  await expectLater(
    _assign(
      defaults,
      ModelScene.speech,
      ModelBindingMode.service,
      service: other,
    ),
    throwsFormatException,
  );
  expect((await book.resolve(_scene, _allow)).service, first);
  expect((await book.resolve(_scene, _allow)).inherited, isTrue);
  await _assign(book, _scene, ModelBindingMode.service, service: other);
  await _assign(book, ModelScene.speech, ModelBindingMode.local);
  final overview = await book.overview(_allow);
  expect(overview.scenes[_scene]?.service, other);
  expect(overview.scenes[ModelScene.speech]?.status, ModelBindingStatus.local);
  expect(overview.scenes[ModelScene.onlineTranslation]?.service, translator);
  expect((await defaults.resolve(ModelScene.speech, _allow)).service, voice);
  await _assign(book, _scene, ModelBindingMode.inherit);
  expect((await book.resolve(_scene, _allow)).service, first);
}

Future<void> _revision() async {
  final services = fixtureModelStore(_library().db);
  final bindings = ModelSceneBindings(services);
  final saved = await saveFixtureModel(
    services,
    label: '原配置',
    endpoint: Uri.https('a.example', '/v1'),
  );
  await _assign(bindings, _scene, ModelBindingMode.service, service: saved);
  await services.save(
    label: saved.label,
    protocol: saved.protocol,
    endpoint: saved.endpoint,
    model: 'fixture-next',
    secret: '',
    previous: saved,
  );
  final next = (await services.list()).single;
  expect(
    (await bindings.resolve(_scene, _allow)).status,
    ModelBindingStatus.changed,
  );
  await expectLater(
    _assign(bindings, _scene, ModelBindingMode.service, service: saved),
    throwsFormatException,
  );
  await _assign(bindings, _scene, ModelBindingMode.service, service: next);
  expect((await bindings.resolve(_scene, _allow)).service, next);
  await services.remove(next);
  expect(
    (await bindings.resolve(_scene, _allow)).status,
    ModelBindingStatus.serviceRemoved,
  );
  await _assign(bindings, _scene, ModelBindingMode.local);
  expect(
    (await bindings.resolve(_scene, _allow)).status,
    ModelBindingStatus.local,
  );
}

Future<void> _privateAndBackup() async {
  final library = _library();
  await library.saveBook(_book, favorite: true);
  final services = fixtureModelStore(library.db);
  final defaults = ModelSceneBindings(services);
  final book = defaults.forBook(library, _book);
  final profile = await saveFixtureModel(
    services,
    label: '合成配置',
    endpoint: Uri.https('a.example', '/v1'),
  );
  await _assign(book, _scene, ModelBindingMode.service, service: profile);
  await _assign(defaults, _scene, ModelBindingMode.service, service: profile);
  await library.vault.create('model-binding-fixture');
  await library.moveToVault(_book);
  expect(
    await library.db.rows(
      "SELECT key FROM app_meta WHERE key GLOB 'books_model_bindings:*'",
    ),
    isEmpty,
  );
  expect(
    await library.db.rows('SELECT key FROM app_meta WHERE key GLOB ?', [
      '${BookVault.dataPrefix}books_model_bindings:*',
    ]),
    hasLength(1),
  );
  library.vault.lock();
  await expectLater(
    book.resolve(_scene, _allow),
    throwsA(isA<VaultLockedException>()),
  );
  expect(await library.vault.unlock('model-binding-fixture'), isTrue);
  expect((await book.resolve(_scene, _allow)).service, profile);

  final backup = await BackupService(library.db).export();
  expect(backup, contains(ModelServiceStore.registryKey));
  for (final field in [
    ModelSceneBindings.registryKey,
    'books_model_bindings',
    fixtureModelSecret,
  ]) {
    expect(backup, isNot(contains(field)));
  }
  final restored = _library();
  final receiver = BackupService(restored.db);
  await receiver.restore(await receiver.preview(backup));
  final received = fixtureModelStore(restored.db);
  final newDefaults = ModelSceneBindings(received);
  expect(
    (await newDefaults.resolve(_scene, _allow)).status,
    ModelBindingStatus.local,
  );
  await _assign(
    newDefaults,
    _scene,
    ModelBindingMode.service,
    service: (await received.list()).single,
  );
  expect(
    (await newDefaults.resolve(_scene, _allow)).status,
    ModelBindingStatus.keyMissing,
  );
}

Future<void> _restoreAndRebind() async {
  final original = fixtureModelStore(_library().db);
  final profile = await saveFixtureModel(
    original,
    label: '创意试写夹具',
    endpoint: Uri.https('models.example', '/v1'),
  );
  await _assign(
    ModelSceneBindings(original),
    ModelScene.rewrite,
    ModelBindingMode.service,
    service: profile,
    reasoning: ModelReasoningEffort.high,
  );
  final backup = await BackupService(original.db).export();
  final restored = fixtureModelStore(_library().db);
  final receiver = BackupService(restored.db);
  await receiver.restore(await receiver.preview(backup));
  final bindings = ModelSceneBindings(restored);
  final imported = (await restored.list()).single;
  expect(imported, profile);
  final initial = await bindings.overview(_allow);
  for (final scene in ModelScene.values) {
    expect(initial.scenes[scene]?.status, ModelBindingStatus.local);
    expect(
      initial.scenes[scene]?.choice.reasoning,
      ModelReasoningEffort.automatic,
    );
  }

  const selected = [ModelScene.rewrite, ModelScene.translation];
  for (final scene in selected) {
    await _assign(bindings, scene, ModelBindingMode.service, service: imported);
    expect(
      (await bindings.resolve(scene, _allow)).status,
      ModelBindingStatus.keyMissing,
    );
  }
  await restored.save(
    label: imported.label,
    protocol: imported.protocol,
    endpoint: imported.endpoint,
    model: imported.model,
    previous: imported,
    secret: 'replacement-fixture-key',
  );
  for (final scene in selected) {
    expect(
      (await bindings.resolve(scene, _allow)).status,
      ModelBindingStatus.changed,
    );
    await expectLater(
      _assign(bindings, scene, ModelBindingMode.service, service: imported),
      throwsFormatException,
    );
  }
  final updated = (await restored.list()).single;
  await _assign(
    bindings,
    ModelScene.rewrite,
    ModelBindingMode.service,
    service: updated,
    reasoning: ModelReasoningEffort.medium,
  );
  final reopened = ModelSceneBindings(fixtureModelStore(restored.db));
  final rewrite = await reopened.resolve(ModelScene.rewrite, _allow);
  expect(rewrite.status, ModelBindingStatus.configured);
  expect(rewrite.service, updated);
  expect(rewrite.choice.reasoning, ModelReasoningEffort.medium);
  expect(
    (await reopened.resolve(ModelScene.translation, _allow)).status,
    ModelBindingStatus.changed,
  );
}

Future<void> _restoreOldProfile() async {
  final library = _library();
  await library.saveBook(_book, favorite: true);
  final store = fixtureModelStore(library.db);
  final defaults = ModelSceneBindings(store);
  final book = defaults.forBook(library, _book);
  final saved = await saveFixtureModel(
    store,
    label: '旧配置',
    endpoint: Uri.https('models.example', '/v1'),
  );
  await _assign(defaults, _scene, ModelBindingMode.service, service: saved);
  final backup = BackupService(library.db);
  final preview = await backup.preview(await backup.export());
  Future<void> changeKey(ModelService previous) => store.save(
    label: previous.label,
    protocol: previous.protocol,
    endpoint: previous.endpoint,
    model: previous.model,
    previous: previous,
    secret: 'new-local-fixture-key',
  );
  await changeKey(saved);
  final current = (await store.list()).single;
  await _assign(book, _scene, ModelBindingMode.service, service: current);
  expect(
    (await defaults.resolve(_scene, _allow)).status,
    ModelBindingStatus.changed,
  );
  expect(
    (await book.resolve(_scene, _allow)).status,
    ModelBindingStatus.configured,
  );

  expect(preview.includesModels, isTrue);
  await backup.restore(preview.withoutModels());
  expect((await store.list()).single, current);
  expect(await store.hasSecret(current), isTrue);

  await library.vault.create('private-restore-fixture');
  await library.moveToVault(_book);
  library.vault.lock();
  await library.db.customStatement('''
    CREATE TRIGGER abort_model_import BEFORE INSERT ON app_meta
    WHEN NEW.key = '${ModelServiceStore.registryKey}'
    BEGIN SELECT RAISE(ABORT, 'model import interrupted'); END
  ''');
  await expectLater(backup.restore(preview), throwsA(anything));
  await library.db.customStatement('DROP TRIGGER abort_model_import');
  expect((await store.list()).single, current);
  expect(await store.hasSecret(current), isTrue);
  await backup.restore(preview);
  final imported = (await store.list()).single;
  expect(
    (await defaults.resolve(_scene, _allow)).status,
    ModelBindingStatus.serviceRemoved,
  );
  expect(await store.hasSecret(imported), isFalse);
  expect(await store.hasSecret(current), isFalse);
  await changeKey(imported);
  expect(await library.vault.unlock('private-restore-fixture'), isTrue);
  expect(
    (await book.resolve(_scene, _allow)).status,
    ModelBindingStatus.serviceRemoved,
  );
}
