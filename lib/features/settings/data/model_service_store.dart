import 'dart:convert';
import 'dart:math';

import 'package:flutter/services.dart';

import '../../../core/network/network_target_policy.dart';
import '../../../core/persistence/app_database.dart';
import '../../../core/platform/device_secret_cipher.dart';

enum ModelServiceProtocol {
  openAiCompatible('OpenAI 兼容文本与 Speech'),
  messages('Messages'),
  gemini('Gemini'),
  azureSpeech('Azure Speech'),
  azureTranslator('Azure Translator');

  const ModelServiceProtocol(this.label);
  final String label;
}

enum ModelReasoningEffort {
  automatic('服务默认', null),
  none('关闭推理', 'none'),
  low('低', 'low'),
  medium('中', 'medium'),
  high('高', 'high');

  const ModelReasoningEffort(this.label, this.wire);
  final String label;
  final String? wire;
}

typedef ModelService = ({
  String id,
  int revision,
  String label,
  ModelServiceProtocol protocol,
  Uri endpoint,
  String model,
  String? region,
});

typedef ModelSecretTransform =
    Future<Uint8List> Function(Uint8List, {required bool seal});

/// Model descriptions and the device-bound credential have separate records.
/// IDs are bound to the protocol, endpoint and Translator region when created.
final class ModelServiceStore {
  const ModelServiceStore(this.db, {required this.authorize, this.transform});

  final AppDatabase db;
  final void Function() authorize;
  final ModelSecretTransform? transform;
  static const registryKey = 'reader-model-services:v1';
  static const _cipher = DeviceSecretCipher(
    MethodChannel('zero_player/model_keys'),
    '无法访问系统保护的模型密钥',
  );
  static final _idPattern = RegExp(r'^[a-f0-9]{32}$');
  static const _limit = 32;
  static const _secretPrefix = 'reader-model-secret:v1:';
  String _secretKey(String id) => '$_secretPrefix$id';
  ModelSecretTransform get _transform => transform ?? _cipher.transform;

  Future<List<ModelService>> list() async {
    final raw = await _read(registryKey, 65536);
    if (raw == null) return const [];
    return decodeRegistry(raw);
  }

  static List<ModelService> decodeRegistry(Object? raw) {
    if (raw is! List || raw.length > _limit) {
      throw const FormatException('模型配置损坏');
    }
    final values = raw.map(_decode).toList();
    if (values.map((service) => service.id).toSet().length != values.length) {
      throw const FormatException('模型配置标识冲突');
    }
    return values;
  }

  /// Called inside the backup transaction after the reader chooses replacement.
  /// Old revisions may still be referenced inside a locked private library.
  static Future<String> prepareRegistryRestore(
    AppDatabase db,
    String raw,
  ) async {
    final profiles = decodeRegistry(jsonDecode(raw));
    final local = await db.rows(
      'SELECT 1 FROM app_meta WHERE key=? OR key GLOB ? LIMIT 1',
      [registryKey, '$_secretPrefix*'],
    );
    if (local.isEmpty) return raw;
    await db.write('DELETE FROM app_meta WHERE key GLOB ?', [
      '$_secretPrefix*',
    ]);
    // A new key can otherwise bring a restored revision back to the exact
    // identity of an old book override, even if it is stale immediately after import.
    return jsonEncode([
      for (final profile in profiles)
        {..._encode(profile), 'id': _newId(), 'revision': 1},
    ]);
  }

  Future<bool> hasSecret(ModelService service) async =>
      switch (await _read(_secretKey(service.id), 131072)) {
        final String value => value.isNotEmpty,
        _ => false,
      };

  Future<void> save({
    required String label,
    required ModelServiceProtocol protocol,
    required Uri endpoint,
    required String model,
    required String secret,
    String? region,
    ModelService? previous,
  }) async {
    authorize();
    final id = previous?.id ?? _newId();
    final isTranslator = protocol == ModelServiceProtocol.azureTranslator;
    final resourceRegion = region?.trim().toLowerCase() ?? '';
    if (!isTranslator && resourceRegion.isNotEmpty) {
      throw const FormatException('资源区域仅适用于 Translator 配置');
    }
    final service = _decode({
      'id': id,
      'revision': (previous?.revision ?? 0) + 1,
      'label': label.trim(),
      'protocol': protocol.name,
      'endpoint': endpoint.toString(),
      'model': isTranslator ? '' : model.trim(),
      if (isTranslator) 'region': normalizeTranslatorRegion(resourceRegion),
    });
    if (previous != null &&
        (previous.endpoint != endpoint ||
            previous.protocol != protocol ||
            previous.region != service.region)) {
      throw const FormatException('修改地址、协议或资源区域需要新增配置');
    }
    if (previous == null && secret.isEmpty) {
      throw const FormatException('请输入 API 密钥');
    }
    if (secret.length > 4096 || secret.contains(RegExp(r'[\x00-\x20\x7f]'))) {
      throw const FormatException('API 密钥格式无效');
    }
    final ciphertext = secret.isEmpty ? null : await _seal(service, secret);
    await db.atomic(() async {
      authorize();
      db.beforeCommit(authorize);
      final saved = await list();
      final current = saved.where((item) => item.id == id).firstOrNull;
      if (current != previous || current == null && saved.length >= _limit) {
        throw const FormatException('模型配置已变化或达到数量上限');
      }
      if (ciphertext != null) await _write(_secretKey(id), ciphertext);
      await _write(registryKey, [
        for (final item in saved)
          if (item.id != id) _encode(item),
        _encode(service),
      ]);
    }, tables: {'app_meta'});
  }

  Future<Uint8List> readSecret(ModelService service) async {
    final raw = await db.transaction(() async {
      await _requireCurrent(service);
      return _read(_secretKey(service.id), 131072);
    });
    if (raw is! String) throw const FormatException('请重新绑定 API 密钥');
    final sealed = base64Decode(raw);
    final plain = await _transform(sealed, seal: false);
    try {
      final body = jsonDecode(utf8.decode(plain));
      final binding = _binding(service);
      if (body is List &&
          body.length == binding.length + 1 &&
          binding.indexed.every((item) => body[item.$1] == item.$2)) {
        final secret = body.last;
        if (secret is String && secret.isNotEmpty) {
          await _requireCurrent(service);
          return Uint8List.fromList(utf8.encode(secret));
        }
      }
      throw const FormatException('模型密钥不匹配，请重新绑定');
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  Future<void> remove(ModelService service) async {
    authorize();
    await db.atomic(() async {
      authorize();
      final saved = await _requireCurrent(service);
      db.beforeCommit(authorize);
      await db.write('DELETE FROM app_meta WHERE key=?', [
        _secretKey(service.id),
      ]);
      await _write(registryKey, [
        for (final item in saved)
          if (item.id != service.id) _encode(item),
      ]);
    }, tables: {'app_meta'});
  }

  Future<List<ModelService>> _requireCurrent(ModelService service) async {
    final saved = await list();
    if (!saved.contains(service)) throw const FormatException('模型配置已变化');
    return saved;
  }

  Future<String> _seal(ModelService service, String secret) async {
    final plain = Uint8List.fromList(
      utf8.encode(jsonEncode([..._binding(service), secret])),
    );
    try {
      final protected = await _transform(plain, seal: true);
      return base64Encode(protected);
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  List<String> _binding(ModelService service) => [
    service.id,
    service.protocol.name,
    service.endpoint.toString(),
    ?service.region,
  ];

  Future<Object?> _read(String key, int maxBytes) async {
    final rows = await db.rows(
      'SELECT CASE WHEN length(value) <= ? THEN value END AS value FROM app_meta WHERE key=?',
      [maxBytes, key],
    );
    if (rows.isEmpty) return null;
    final data = rows.single['value'];
    if (data is! String) throw const FormatException('模型配置损坏');
    return jsonDecode(data);
  }

  Future<void> _write(String key, Object value) {
    final encoded = jsonEncode(value);
    if (encoded.length > (key == registryKey ? 65536 : 131072)) {
      throw const FormatException('模型配置超过大小限制');
    }
    return db.write(
      'INSERT INTO app_meta(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value',
      [key, encoded],
    );
  }

  static String _newId() {
    final rand = Random.secure();
    return List.generate(
      16,
      (_) => rand.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  static Map<String, Object> _encode(ModelService value) => {
    'id': value.id,
    'revision': value.revision,
    'label': value.label,
    'protocol': value.protocol.name,
    'endpoint': value.endpoint.toString(),
    'model': value.model,
    'region': ?value.region,
  };

  static ModelService _decode(Object? raw) {
    if (raw is! Map || raw.length < 6 || raw.length > 7) {
      throw const FormatException('模型配置字段无效');
    }
    if (raw
        case {
          'id': final String id,
          'revision': final int revision,
          'label': final String label,
          'protocol': final String protocol,
          'endpoint': final String address,
          'model': final String model,
        }
        when _idPattern.hasMatch(id) &&
            revision >= 1 &&
            label.trim().isNotEmpty &&
            label.length <= 80 &&
            model.length <= 160 &&
            address.length <= 1000) {
      final endpoint = Uri.tryParse(address);
      final kind = ModelServiceProtocol.values
          .where((item) => item.name == protocol)
          .firstOrNull;
      if (endpoint != null &&
          kind != null &&
          endpoint.scheme == 'https' &&
          endpoint.hasAuthority &&
          endpoint.userInfo.isEmpty &&
          !endpoint.hasQuery &&
          !endpoint.hasFragment) {
        final region = raw['region'];
        final translator = kind == ModelServiceProtocol.azureTranslator;
        if (translator) {
          if (raw.length != 7 ||
              model.isNotEmpty ||
              region is! String ||
              region.isNotEmpty && !_azureRegion.hasMatch(region)) {
            throw const FormatException('请输入有效的 Azure 资源区域');
          }
        } else if (raw.length != 6 || region != null || model.trim().isEmpty) {
          throw const FormatException('请输入有效的模型名称');
        }
        NetworkTargetPolicy.validateUri(endpoint);
        return (
          id: id,
          revision: revision,
          label: label,
          protocol: kind,
          endpoint: endpoint,
          model: model,
          region: region as String?,
        );
      }
    }
    throw const FormatException('请输入有效的模型名称和 HTTPS 服务地址');
  }

  static final _azureRegion = RegExp(r'^[a-z][a-z0-9]{0,63}$');

  static String normalizeTranslatorRegion(String? region) {
    final value = region?.trim().toLowerCase() ?? '';
    if (value.isEmpty || value == 'global') return '';
    if (!_azureRegion.hasMatch(value)) {
      throw const FormatException('请输入有效的 Azure 资源区域');
    }
    return value;
  }
}
