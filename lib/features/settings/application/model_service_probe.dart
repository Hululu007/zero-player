import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../../core/network/cancellation_token.dart';
import '../../../core/network/header_policy.dart';
import '../../../core/network/media_http_client.dart';
import '../../../core/network/network_target_policy.dart';
import '../../../core/network/request_trace.dart';
import '../../books/application/book_speech_request.dart';
import '../../books/application/book_text_model_request.dart';
import '../data/model_service_store.dart';
import 'model_service_wire.dart';

enum ModelProbeCapability {
  text('文本生成'),
  speech('语音合成'),
  translation('在线翻译');

  const ModelProbeCapability(this.label);
  final String label;

  bool supports(ModelServiceProtocol protocol) => switch (this) {
    text =>
      protocol == ModelServiceProtocol.openAiCompatible ||
          protocol == ModelServiceProtocol.messages ||
          protocol == ModelServiceProtocol.gemini,
    speech => BookSpeechRequest.versionFor(protocol) != null,
    translation => protocol == ModelServiceProtocol.azureTranslator,
  };
}

enum ModelProbeState { unverified, passed, failed }

final class ModelProbeResult {
  const ModelProbeResult(
    this.detail, {
    this.httpStatus,
    this.authentication = ModelProbeState.unverified,
    this.model = ModelProbeState.unverified,
    this.capability = ModelProbeState.unverified,
    this.usage,
    this.audioDuration,
  });

  final int? httpStatus;
  final ModelProbeState authentication, model, capability;
  final String detail;
  final ModelTokenUsage? usage;
  final Duration? audioDuration;
}

typedef _DecodedModelSample = ({
  bool matches,
  ModelTokenUsage? usage,
  Duration? audioDuration,
});

/// A preview of one built-in sample. It has no key or reading data.
final class ModelProbeRequest {
  factory ModelProbeRequest({
    required ModelProbeCapability capability,
    required ModelServiceProtocol protocol,
    required Uri address,
    required String model,
    String? region,
  }) {
    NetworkTargetPolicy.validateUri(address);
    if (address.scheme != 'https' ||
        address.hasQuery ||
        address.hasFragment ||
        address.path.contains(r'\')) {
      throw const FormatException('请输入无查询参数的 HTTPS 服务地址');
    }
    if (!capability.supports(protocol)) {
      throw const FormatException('当前协议不支持此能力测试');
    }
    final translating = capability == ModelProbeCapability.translation;
    final name = translating ? '' : model.trim();
    if (!translating && (name.isEmpty || name.length > 160)) {
      throw const FormatException('请填写要测试的模型或音色');
    }
    final service = (
      id: '',
      revision: 0,
      label: '内置样本',
      protocol: protocol,
      endpoint: address,
      model: name,
      region: translating
          ? ModelServiceStore.normalizeTranslatorRegion(region)
          : null,
    );
    if (capability == ModelProbeCapability.speech) {
      final speech = BookSpeechRequest.forService(
        service,
        text: _phrase,
        voice: (
          id: protocol == ModelServiceProtocol.azureSpeech ? name : 'alloy',
          custom: false,
        ),
        speed: 1,
        instructions: '',
      );
      return ModelProbeRequest._(
        service,
        capability,
        speech.endpoint,
        speech.body,
        _phrase,
        speech is AzureSpeechRequest
            ? ModelServiceMedia.wave
            : ModelServiceMedia.pcm,
        0,
        (bytes, token, require) async {
          final audio = await speech.readClip(
            Stream.value(bytes),
            token,
            require,
          );
          return (matches: true, usage: null, audioDuration: audio.duration);
        },
      );
    }
    final request = translating
        ? BookAzureTranslationRequest(
            address: address,
            text: _phrase,
            target: BookAzureTranslationRequest.defaultTarget,
            source: 'en',
          )
        : BookTextModelRequest.forService(
            service,
            _textPrompt,
            completionTokens: _completionLimit,
          );
    return ModelProbeRequest._(
      service,
      capability,
      request.endpoint,
      request.jsonBody,
      translating ? _phrase : _textPrompt,
      ModelServiceMedia.json,
      request.completionTokens,
      (bytes, _, _) {
        final reply = request.readReply(utf8.decode(bytes));
        return (
          matches: translating || reply.content.trim() == 'OK',
          usage: reply.tokens,
          audioDuration: null,
        );
      },
    );
  }

  const ModelProbeRequest._(
    this._service,
    this.capability,
    this.endpoint,
    this.payload,
    this.sample,
    this._media,
    this.completionTokens,
    this._decode,
  );

  static const _phrase = 'The lamp is on.';
  static const _textPrompt = '请只回复 OK 两个字母。';
  static const _completionLimit = 128;
  final ModelService _service;
  final ModelProbeCapability capability;
  final Uri endpoint;
  final String payload, sample;
  final ModelServiceMedia _media;
  final int completionTokens;
  final FutureOr<_DecodedModelSample> Function(
    Uint8List,
    CancellationToken,
    void Function(),
  )
  _decode;

  String get model => _service.model;
  String? get region => _service.region;
}

/// Diagnostic requests use the same codec and credential rules as reading.
final class ModelServiceProbe {
  const ModelServiceProbe({this.client});

  final MediaHttpClient Function()? client;

  Future<ModelProbeResult> run(
    ModelProbeRequest request,
    Uint8List secret,
    CancellationToken caller, {
    required void Function() require,
    Future<void> Function()? verifyCredential,
  }) async {
    caller.check();
    require();
    final headers = request._media.requestHeaders(request._service, secret);
    final http =
        client?.call() ?? MediaHttpClient(timeout: const Duration(seconds: 15));
    final token = CancellationToken();
    final deadline = Timer(const Duration(seconds: 25), token.cancel);
    final detach = caller.listen(() {
      deadline.cancel();
      token.cancel();
    });
    void check() {
      token.check();
      require();
    }

    int? status;
    try {
      final response = await withoutRequestTrace(
        () => http.open(
          request.endpoint,
          method: 'POST',
          body: utf8.encode(request.payload),
          policy: HeaderPolicy({request.endpoint: headers}),
          cancellation: token,
          followRedirects: false,
          beforeSend: () async {
            check();
            await verifyCredential?.call();
            check();
          },
        ),
      );
      status = response.response.statusCode;
      if (status != HttpStatus.ok) {
        return await _rejected(response, request, check);
      }
      return await _decodeReply(response, request, token, check);
    } on RequestCancelled {
      caller.check();
      require();
      return _interrupted(status);
    } on TimeoutException {
      caller.check();
      require();
      return _interrupted(status);
    } on IOException {
      caller.check();
      require();
      return _interrupted(status);
    } finally {
      deadline.cancel();
      detach();
      http.close();
    }
  }

  Future<ModelProbeResult> _decodeReply(
    HttpPayload response,
    ModelProbeRequest request,
    CancellationToken token,
    void Function() check,
  ) async {
    check();
    try {
      request._media.validateResponse(response.response);
    } on FormatException {
      await response.body.take(0).drain<void>();
      check();
      return _invalidReply();
    }
    try {
      final bytes = await _readBytes(response, request._media.maxBytes, check);
      final sample = await request._decode(bytes, token, check);
      check();
      return ModelProbeResult(
        sample.matches ? '内置短样本通过。' : '模型已返回文本，回复未通过本次短样本核对。',
        httpStatus: HttpStatus.ok,
        authentication: ModelProbeState.passed,
        model: ModelProbeState.passed,
        capability: sample.matches
            ? ModelProbeState.passed
            : ModelProbeState.failed,
        usage: sample.usage,
        audioDuration: sample.audioDuration,
      );
    } on FormatException {
      check();
      return _invalidReply();
    }
  }

  Future<ModelProbeResult> _rejected(
    HttpPayload response,
    ModelProbeRequest request,
    void Function() check,
  ) async {
    final status = response.response.statusCode;
    var modelMissing = false;
    if (status == HttpStatus.notFound &&
        request._service.protocol == ModelServiceProtocol.openAiCompatible) {
      try {
        final bytes = await _readBytes(response, 8192, check);
        final error = jsonDecode(utf8.decode(bytes));
        if (error case {'error': {'code': 'model_not_found'}}) {
          modelMissing = true;
        }
      } on FormatException {
        check();
      }
    } else {
      await response.body.take(0).drain<void>();
    }
    check();
    return ModelProbeResult(
      switch (status) {
        >= 300 && < 400 => '服务返回重定向，请核对配置的地址。',
        401 => '服务未通过认证，请检查 API 密钥。',
        403 => '服务拒绝访问，请核对密钥权限、资源区域或配额。',
        404 when modelMissing => '服务明确报告找不到所选模型。',
        404 => '服务未找到配置的接口或模型，请分别核对。',
        429 => '服务已限流或达到配额。',
        _ => '服务拒绝本次样本请求（HTTP $status）。',
      },
      httpStatus: status,
      authentication: status == HttpStatus.unauthorized
          ? ModelProbeState.failed
          : ModelProbeState.unverified,
      model: modelMissing ? ModelProbeState.failed : ModelProbeState.unverified,
    );
  }

  static Future<Uint8List> _readBytes(
    HttpPayload response,
    int limit,
    void Function() check,
  ) async {
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.body) {
      check();
      if (bytes.length + chunk.length > limit) {
        throw const FormatException('模型样本响应超过大小限制');
      }
      bytes.add(chunk);
    }
    check();
    return bytes.takeBytes();
  }

  static ModelProbeResult _invalidReply() => const ModelProbeResult(
    '服务返回了响应，样本的格式或内容不符合当前协议。',
    httpStatus: HttpStatus.ok,
    capability: ModelProbeState.failed,
  );

  static ModelProbeResult _interrupted(int? status) => ModelProbeResult(
    status == null ? '未收到 HTTPS 响应，请核对网络、证书和地址。' : '未能读完本次样本响应。',
    httpStatus: status,
  );
}
