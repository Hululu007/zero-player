import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../../core/network/cancellation_token.dart';
import '../../books/data/book_store.dart';
import '../../books/domain/book.dart';
import 'model_service_store.dart';

enum ModelScene {
  translation('AI 翻译'),
  onlineTranslation('在线翻译'),
  question('阅读问答'),
  terminology('术语提取'),
  summary('总结'),
  rewrite('创意试写'),
  memoryReview('记忆与一致性复核'),
  speech('AI 朗读');

  const ModelScene(this.label);
  final String label;

  bool supports(ModelServiceProtocol protocol) => switch (protocol) {
    ModelServiceProtocol.openAiCompatible => this != onlineTranslation,
    ModelServiceProtocol.messages ||
    ModelServiceProtocol.gemini => this != onlineTranslation && this != speech,
    ModelServiceProtocol.azureSpeech => this == speech,
    ModelServiceProtocol.azureTranslator => this == onlineTranslation,
  };

  bool supportsReasoning(ModelServiceProtocol protocol) =>
      protocol == ModelServiceProtocol.openAiCompatible &&
      this != speech &&
      this != onlineTranslation;
}

enum ModelBindingMode { inherit, local, service }

typedef ModelBindingChoice = ({
  ModelBindingMode mode,
  String? id,
  int? revision,
  String? signature,
  ModelReasoningEffort reasoning,
});

enum ModelBindingStatus {
  local('仅本机处理'),
  serviceRemoved('原配置已移除，请重新选择'),
  changed('模型配置已变化，请重新选择'),
  keyMissing('待绑定本机密钥'),
  configured('已选择配置');

  const ModelBindingStatus(this.label);
  final String label;
}

typedef ModelBindingResolution = ({
  ModelBindingChoice choice,
  ModelBindingStatus status,
  ModelService? service,
  bool inherited,
  (int, int?) scopeRevision,
});

typedef ModelBindingOverview = ({
  ModelBindingSnapshot own,
  Map<ModelScene, ModelBindingResolution> scenes,
  List<(ModelService, bool)> profiles,
});

final class ModelBindingSnapshot {
  ModelBindingSnapshot._(
    this.generation,
    Map<ModelScene, ModelBindingChoice> entries,
    this.bookScoped,
  ) : _entries = Map.unmodifiable(entries);

  final int generation;
  final bool bookScoped;
  final Map<ModelScene, ModelBindingChoice> _entries;

  ModelBindingChoice choice(ModelScene scene) =>
      _entries[scene] ??
      (
        mode: bookScoped ? ModelBindingMode.inherit : ModelBindingMode.local,
        id: null,
        revision: null,
        signature: null,
        reasoning: ModelReasoningEffort.automatic,
      );
}

/// Assignments are installation-local and pin an exact registry revision.
/// An absent book choice inherits the installation's choice for that scene.
final class ModelSceneBindings {
  const ModelSceneBindings(this.services) : _bookStore = null, _book = null;
  const ModelSceneBindings._(this.services, this._bookStore, this._book);

  final ModelServiceStore services;
  final BookStore? _bookStore;
  final Book? _book;
  bool get bookScoped => _book != null;
  static const registryKey = 'reader-model-scene-bindings:v1';
  static final _id = RegExp(r'^[0-9a-f]{32}$');
  static final _digest = RegExp(r'^[0-9a-f]{64}$');
  static const _maxRecordLength = 8192;

  ModelSceneBindings forBook(BookStore store, Book book) {
    if (!identical(store.db, services.db)) {
      throw ArgumentError('模型用途与书库必须使用同一数据库');
    }
    return ModelSceneBindings._(services, store, book);
  }

  String get _key =>
      _book == null ? registryKey : 'books_model_bindings:${_book.id}:scenes';

  Future<ModelBindingSnapshot> load(void Function() check) async {
    check();
    final Object? raw;
    if (_book case final book?) {
      final store = _bookStore!;
      final vault = store.vault;
      await vault.ensureLoaded();
      check();
      final private = vault.isPrivate(book.id);
      final session = private ? vault.captureSession() : null;
      raw = await store.readBookValue(book, _key);
      if (vault.isPrivate(book.id) != private) throw const RequestCancelled();
      if (session != null) vault.checkSession(session);
    } else {
      final rows = await services.db.rows(
        'SELECT CASE WHEN length(value) <= ? THEN value END AS value FROM app_meta WHERE key=?',
        [_maxRecordLength, _key],
      );
      final data = rows.firstOrNull?['value'];
      if (data is! String && rows.isNotEmpty) {
        throw const FormatException('模型用途记录损坏');
      }
      raw = data is String ? jsonDecode(data) : null;
    }
    check();
    return _decode(raw);
  }

  Future<ModelBindingResolution> resolve(
    ModelScene scene,
    void Function() check,
  ) => services.db.transaction(() async {
    final (own, defaults) = await _scopes(check);
    final (choice, inherited) = _effective(scene, own, defaults);
    final service = choice.id == null
        ? null
        : (await services.list())
              .where((item) => item.id == choice.id)
              .firstOrNull;
    final bound = service != null && await services.hasSecret(service);
    check();
    return _resolution(scene, choice, inherited, service, bound, (
      own.generation,
      inherited ? defaults?.generation : null,
    ));
  });

  Future<ModelBindingOverview> overview(void Function() check) =>
      services.db.transaction(() async {
        final (own, defaults) = await _scopes(check);
        final profiles = [
          for (final service in await services.list())
            (service, await services.hasSecret(service)),
        ];
        final byId = {for (final item in profiles) item.$1.id: item};
        final scenes = <ModelScene, ModelBindingResolution>{};
        for (final scene in ModelScene.values) {
          final (choice, inherited) = _effective(scene, own, defaults);
          final saved = byId[choice.id];
          scenes[scene] = _resolution(
            scene,
            choice,
            inherited,
            saved?.$1,
            saved?.$2 ?? false,
            (own.generation, inherited ? defaults?.generation : null),
          );
        }
        check();
        return (
          own: own,
          scenes: Map<ModelScene, ModelBindingResolution>.unmodifiable(scenes),
          profiles: List<(ModelService, bool)>.unmodifiable(profiles),
        );
      });

  Future<(ModelBindingSnapshot, ModelBindingSnapshot?)> _scopes(
    void Function() check,
  ) async => (
    await load(check),
    bookScoped ? await ModelSceneBindings(services).load(check) : null,
  );

  static (ModelBindingChoice, bool) _effective(
    ModelScene scene,
    ModelBindingSnapshot own,
    ModelBindingSnapshot? defaults,
  ) {
    final choice = own.choice(scene);
    return choice.mode == ModelBindingMode.inherit
        ? (defaults!.choice(scene), true)
        : (choice, false);
  }

  static ModelBindingResolution _resolution(
    ModelScene scene,
    ModelBindingChoice choice,
    bool inherited,
    ModelService? service,
    bool bound,
    (int, int?) scopeRevision,
  ) => (
    choice: choice,
    status: switch (service) {
      _ when choice.mode == ModelBindingMode.local => ModelBindingStatus.local,
      null => ModelBindingStatus.serviceRemoved,
      _
          when choice != _bind(service, reasoning: choice.reasoning) ||
              !scene.supports(service.protocol) ||
              choice.reasoning.wire != null &&
                  !scene.supportsReasoning(service.protocol) =>
        ModelBindingStatus.changed,
      _ when !bound => ModelBindingStatus.keyMissing,
      _ => ModelBindingStatus.configured,
    },
    service: service,
    inherited: inherited,
    scopeRevision: scopeRevision,
  );

  Future<void> assign({
    required ModelScene scene,
    required ModelBindingSnapshot previous,
    required ModelBindingMode mode,
    ModelService? service,
    ModelReasoningEffort reasoning = ModelReasoningEffort.automatic,
    required void Function() check,
  }) => services.db.atomic(() async {
    void require() {
      check();
      services.authorize();
    }

    final current = await load(require);
    if (current.generation != previous.generation ||
        previous.bookScoped != bookScoped) {
      throw const FormatException('模型用途设置已变化，请重新打开');
    }
    final entries = {...current._entries};
    final profile = service;
    if (mode == ModelBindingMode.service) {
      if (profile == null ||
          !scene.supports(profile.protocol) ||
          !(await services.list()).contains(profile) ||
          reasoning.wire != null &&
              !scene.supportsReasoning(profile.protocol)) {
        throw const FormatException('请选择适用于该用途的有效模型配置');
      }
      entries[scene] = _bind(profile, reasoning: reasoning);
    } else {
      if (profile != null ||
          reasoning.wire != null ||
          mode == ModelBindingMode.inherit && !bookScoped) {
        throw const FormatException('模型用途选择无效');
      }
      if (mode == ModelBindingMode.local && bookScoped) {
        entries[scene] = (
          mode: mode,
          id: null,
          revision: null,
          signature: null,
          reasoning: ModelReasoningEffort.automatic,
        );
      } else {
        entries.remove(scene);
      }
    }
    if (entries[scene] == current._entries[scene]) return;
    require();
    services.db.beforeCommit(require);
    final value = {
      'version': 1,
      'generation': current.generation + 1,
      'scenes': {
        for (final entry in entries.entries)
          entry.key.name: entry.value.mode == ModelBindingMode.local
              ? null
              : [
                  entry.value.id,
                  entry.value.revision,
                  entry.value.signature,
                  if (entry.value.reasoning.wire != null)
                    entry.value.reasoning.name,
                ],
      },
    };
    if (_book case final book?) {
      await _bookStore!.writeBookValue(book, _key, value);
    } else {
      await services.db.write('INSERT OR REPLACE INTO app_meta VALUES(?,?)', [
        _key,
        jsonEncode(value),
      ]);
    }
  }, tables: {'app_meta'});

  ModelBindingSnapshot _decode(Object? raw) {
    if (raw == null) return ModelBindingSnapshot._(0, {}, bookScoped);
    if (raw case {
      'version': 1,
      'generation': final int generation,
      'scenes': final Map entries,
    } when generation > 0 && entries.length <= ModelScene.values.length) {
      final parsed = <ModelScene, ModelBindingChoice>{};
      for (final entry in entries.entries) {
        final scene = ModelScene.values.asNameMap()[entry.key];
        if (scene == null) throw const FormatException('模型用途记录损坏');
        parsed[scene] = _decodeChoice(entry.value);
      }
      return ModelBindingSnapshot._(generation, parsed, bookScoped);
    }
    throw const FormatException('模型用途记录损坏');
  }

  ModelBindingChoice _decodeChoice(Object? raw) => switch (raw) {
    null when bookScoped => (
      mode: ModelBindingMode.local,
      id: null,
      revision: null,
      signature: null,
      reasoning: ModelReasoningEffort.automatic,
    ),
    [final String id, final int revision, final String signature]
        when _id.hasMatch(id) && revision > 0 && _digest.hasMatch(signature) =>
      (
        mode: ModelBindingMode.service,
        id: id,
        revision: revision,
        signature: signature,
        reasoning: ModelReasoningEffort.automatic,
      ),
    [
      final String id,
      final int revision,
      final String signature,
      final String effort,
    ]
        when _id.hasMatch(id) &&
            revision > 0 &&
            _digest.hasMatch(signature) &&
            ModelReasoningEffort.values.asNameMap()[effort]?.wire != null =>
      (
        mode: ModelBindingMode.service,
        id: id,
        revision: revision,
        signature: signature,
        reasoning: ModelReasoningEffort.values.byName(effort),
      ),
    _ => throw const FormatException('模型用途绑定损坏'),
  };

  static ModelBindingChoice _bind(
    ModelService profile, {
    required ModelReasoningEffort reasoning,
  }) => (
    mode: ModelBindingMode.service,
    id: profile.id,
    revision: profile.revision,
    reasoning: reasoning,
    signature: sha256
        .convert(
          utf8.encode(
            jsonEncode([
              profile.id,
              profile.revision,
              profile.label,
              profile.protocol.name,
              profile.endpoint.toString(),
              profile.model,
              profile.region,
              if (reasoning.wire != null) reasoning.wire,
            ]),
          ),
        )
        .toString(),
  );
}
