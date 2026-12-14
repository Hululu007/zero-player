import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../../core/network/cancellation_token.dart';
import '../../../core/network/header_policy.dart';
import '../../../core/network/media_http_client.dart';
import '../../../core/network/network_target_policy.dart';
import '../../../core/network/request_trace.dart';
import '../data/model_service_store.dart';
import 'model_service_wire.dart';

/// Reads protocol-specific model IDs with the credential for the configured base.
final class ModelServiceCatalog {
  const ModelServiceCatalog({this.client});

  final MediaHttpClient Function()? client;
  static const _maxReplyBytes = 512 * 1024;
  static const _maxPages = 8;
  static const _maxModels = 2000;

  static bool supports(ModelServiceProtocol protocol) => switch (protocol) {
    ModelServiceProtocol.openAiCompatible ||
    ModelServiceProtocol.messages ||
    ModelServiceProtocol.gemini => true,
    _ => false,
  };

  static Uri endpointFor(
    Uri address, {
    ModelServiceProtocol protocol = ModelServiceProtocol.openAiCompatible,
  }) {
    if (!supports(protocol)) throw const FormatException('当前协议未提供模型目录');
    NetworkTargetPolicy.validateUri(address);
    if (address.scheme != 'https' ||
        address.hasQuery ||
        address.hasFragment ||
        address.path.contains('\\')) {
      throw const FormatException('请输入无查询参数的 HTTPS 服务地址');
    }
    final path = [...address.pathSegments];
    while (path.isNotEmpty && path.last.isEmpty) {
      path.removeLast();
    }
    if (protocol == ModelServiceProtocol.openAiCompatible && path.length >= 2) {
      final tail = (path[path.length - 2], path.last);
      if (tail == ('chat', 'completions') || tail == ('audio', 'speech')) {
        path.removeRange(path.length - 2, path.length);
      }
    }
    if (protocol == ModelServiceProtocol.messages &&
        path.lastOrNull == 'messages') {
      path.removeLast();
    }
    if (protocol == ModelServiceProtocol.gemini &&
        path.length >= 2 &&
        path[path.length - 2] == 'models') {
      path.removeLast();
    }
    if (path.isEmpty && protocol != ModelServiceProtocol.openAiCompatible) {
      path.add(protocol == ModelServiceProtocol.gemini ? 'v1beta' : 'v1');
    }
    if (path.lastOrNull != 'models') path.add('models');
    return address.replace(pathSegments: path);
  }

  Future<List<String>> load(
    Uri service,
    Uint8List secret,
    CancellationToken caller, {
    required void Function() require,
    ModelServiceProtocol protocol = ModelServiceProtocol.openAiCompatible,
    Future<void> Function()? verifyCredential,
  }) async {
    final endpoint = endpointFor(service, protocol: protocol);
    final headers = {
      ...modelServiceCredentials(protocol, secret),
      HttpHeaders.acceptHeader: 'application/json',
    };
    caller.check();
    require();
    final http =
        client?.call() ?? MediaHttpClient(timeout: const Duration(seconds: 12));
    final token = CancellationToken();
    final deadline = Timer(const Duration(seconds: 25), token.cancel);
    final unlink = caller.listen(() {
      deadline.cancel();
      token.cancel();
    });
    void check() {
      token.check();
      require();
    }

    try {
      final policy = HeaderPolicy({endpoint: headers});
      final ids = <String>{};
      final cursors = <String>{};
      var pageAddress = endpoint;
      for (var page = 0; page < _maxPages; page++) {
        check();
        final data = await _getPage(http, pageAddress, policy, token, () async {
          check();
          await verifyCredential?.call();
          check();
        }, check);
        ids.addAll(_modelIds(data, protocol));
        if (ids.length > _maxModels) {
          throw const FormatException('模型目录超过可读取的大小，可手动输入模型');
        }
        final next = _nextPage(data, protocol);
        if (next == null) {
          if (ids.isEmpty) throw const FormatException('目录没有返回可用模型');
          return List.unmodifiable(ids.toList()..sort());
        }
        if (!cursors.add(next)) throw const FormatException('模型目录返回了重复分页');
        pageAddress = endpoint.replace(
          queryParameters: {
            if (protocol == ModelServiceProtocol.messages) 'after_id': next,
            if (protocol == ModelServiceProtocol.gemini) 'pageToken': next,
          },
        );
      }
      throw const FormatException('模型目录超过本次分页上限，可手动输入模型');
    } on RequestCancelled {
      caller.check();
      require();
      throw const FormatException('获取模型列表超时，请重新尝试');
    } on FormatException {
      rethrow;
    } on Exception {
      throw const FormatException('暂时无法读取模型目录');
    } finally {
      deadline.cancel();
      unlink();
      http.close();
    }
  }

  Future<Map> _getPage(
    MediaHttpClient http,
    Uri endpoint,
    HeaderPolicy policy,
    CancellationToken token,
    Future<void> Function() beforeSend,
    void Function() check,
  ) async {
    final response = await withoutRequestTrace(
      () => http.open(
        endpoint,
        policy: policy,
        cancellation: token,
        followRedirects: false,
        beforeSend: beforeSend,
      ),
    );
    final status = response.response.statusCode;
    if (status != HttpStatus.ok) {
      await response.body.take(0).drain<void>();
      throw FormatException(switch (status) {
        >= 300 && < 400 => '模型目录返回了重定向，请核对服务地址',
        401 || 403 => '模型目录拒绝访问，请核对密钥和权限',
        404 => '服务地址未提供模型目录，可手动输入模型',
        429 => '模型目录已限流，请稍后重试',
        _ => '模型目录请求失败（$status）',
      });
    }
    final data = BytesBuilder(copy: false);
    await for (final chunk in response.body) {
      check();
      if (data.length + chunk.length > _maxReplyBytes) {
        throw const FormatException('模型目录超过可读取的大小');
      }
      data.add(chunk);
    }
    check();
    try {
      final decoded = jsonDecode(utf8.decode(data.takeBytes()));
      if (decoded is Map) return decoded;
    } on FormatException {
      throw const FormatException('无法读取模型目录格式');
    }
    throw const FormatException('无法读取模型目录格式');
  }

  static Iterable<String> _modelIds(
    Map data,
    ModelServiceProtocol protocol,
  ) sync* {
    final gemini = protocol == ModelServiceProtocol.gemini;
    final rows = data[gemini ? 'models' : 'data'];
    if (rows is! List) {
      throw const FormatException('无法读取模型目录格式');
    }
    for (final item in rows.whereType<Map>()) {
      final name = item[gemini ? 'name' : 'id'];
      if (name is! String || name.isEmpty) continue;
      final methods = item['supportedGenerationMethods'];
      if (gemini) {
        if (!name.startsWith('models/') ||
            (methods != null &&
                (methods is! List || !methods.contains('generateContent')))) {
          continue;
        }
        final id = name.substring('models/'.length);
        if (_geminiId.hasMatch(id)) yield id;
      } else if (name.length <= 160 && !_invalidModel.hasMatch(name)) {
        yield name;
      }
    }
  }

  static String? _nextPage(Map data, ModelServiceProtocol protocol) {
    final expectsCursor =
        protocol == ModelServiceProtocol.messages && data['has_more'] == true;
    final raw = switch (protocol) {
      ModelServiceProtocol.messages when expectsCursor => data['last_id'],
      ModelServiceProtocol.gemini => data['nextPageToken'],
      _ => null,
    };
    if (!expectsCursor && (raw == null || raw == '')) return null;
    if (raw is! String ||
        raw.isEmpty ||
        raw.length > 1024 ||
        _invalidModel.hasMatch(raw)) {
      throw const FormatException('模型目录分页标识无效');
    }
    return raw;
  }

  static final _invalidModel = RegExp(r'[\s\x00-\x1f\x7f]');
  static final _geminiId = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,159}$');
}
