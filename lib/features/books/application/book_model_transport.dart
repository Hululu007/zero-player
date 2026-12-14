import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../../core/network/cancellation_token.dart';
import '../../../core/network/header_policy.dart';
import '../../../core/network/media_http_client.dart';
import '../../../core/network/request_scheduler.dart';
import '../../../core/network/request_trace.dart';
import '../../settings/application/model_service_wire.dart';
import '../../settings/data/model_scene_bindings.dart';
import '../../settings/data/model_service_store.dart';
import 'book_model_authorization.dart';
import 'book_speech_request.dart';
import 'book_text_model_request.dart';

typedef BookModelDispatch = ({
  BookModelAuthorization authorization,
  BookModelPreflight plan,
  void Function() check,
  Future<void> Function() checkBudgetAndNetwork,
});

/// Sends the reviewed payload to the service bound to the reading action.
final class BookModelTransport {
  const BookModelTransport(this._models, this._http);

  final ModelServiceStore _models;
  final MediaHttpClient _http;

  Future<String> complete(
    BookTextModelRequest request,
    BookModelDispatch scope,
    CancellationToken token,
  ) async {
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in _post(
      request.endpoint,
      request.jsonBody,
      scope,
      token,
      protocol: request.protocol,
      model: request.model,
      resolveEndpoint: request.boundEndpoint,
      media: ModelServiceMedia.json,
    )) {
      bytes.add(chunk);
    }
    try {
      return utf8.decode(bytes.takeBytes());
    } on FormatException {
      throw const FormatException('模型回复不是有效的 UTF-8 文本');
    }
  }

  Stream<Uint8List> synthesize(
    BookSpeechRequest request,
    BookModelDispatch scope,
    CancellationToken token,
  ) => _post(
    request.endpoint,
    request.body,
    scope,
    token,
    protocol: request.protocol,
    model: request.model,
    resolveEndpoint: BookSpeechRequest.endpointFor,
    media: switch (request) {
      OpenAiSpeechRequest() => ModelServiceMedia.pcm,
      AzureSpeechRequest() => ModelServiceMedia.wave,
    },
  ).map(Uint8List.fromList);

  Stream<List<int>> _post(
    Uri endpoint,
    String body,
    BookModelDispatch scope,
    CancellationToken caller, {
    required ModelServiceProtocol protocol,
    required String model,
    required Uri Function(ModelService) resolveEndpoint,
    required ModelServiceMedia media,
  }) async* {
    final (:authorization, :plan, :check, :checkBudgetAndNetwork) = scope;
    final service = plan.binding?.service;
    final speech = media != ModelServiceMedia.json;
    if (!identical(_models.db, authorization.store.db) ||
        service == null ||
        service.protocol != protocol ||
        service.model != model ||
        !plan.scene.supports(protocol) ||
        (plan.scene == ModelScene.speech) != speech ||
        endpoint.scheme != 'https' ||
        endpoint != resolveEndpoint(service)) {
      throw const FormatException('请求目的地或用途与已确认的模型配置不同');
    }

    final token = CancellationToken();
    final unlink = caller.listen(token.cancel);
    final deadline = Timer(const Duration(seconds: 30), token.cancel);
    void require() {
      token.check();
      authorization.checkAllowed(plan);
      check();
    }

    Future<void> requireDispatch() async {
      require();
      await authorization.validateAllowed(plan);
      await checkBudgetAndNetwork();
      await authorization.validateBinding(plan);
      require();
    }

    try {
      await requireDispatch();
      final headers = await _headers(service, media, require);
      final payload = await withoutRequestTrace(
        () => _http.open(
          endpoint,
          method: 'POST',
          body: utf8.encode(body),
          policy: HeaderPolicy({endpoint: headers}),
          cancellation: token,
          priority: currentRequestPriority,
          followRedirects: false,
          beforeSend: requireDispatch,
        ),
      );
      var accepted = false;
      try {
        require();
        _checkResponse(payload.response, media, protocol);
        accepted = true;
      } finally {
        if (!accepted) await payload.body.take(0).drain<void>();
      }
      var received = 0;
      await for (final chunk in payload.body) {
        require();
        received += chunk.length;
        if (received > media.maxBytes) {
          throw const FormatException('模型回复超过大小限制');
        }
        yield chunk;
      }
      require();
    } on RequestCancelled {
      caller.check();
      throw const FormatException('模型请求超时，请重新核对后重试');
    } on FormatException {
      rethrow;
    } on Exception {
      caller.check();
      throw const FormatException('无法完成模型 HTTPS 请求，请检查服务后重新核对');
    } finally {
      deadline.cancel();
      unlink();
    }
  }

  Future<Map<String, String>> _headers(
    ModelService service,
    ModelServiceMedia media,
    void Function() require,
  ) async {
    final secret = await _models.readSecret(service);
    try {
      require();
      return media.requestHeaders(service, secret);
    } finally {
      secret.fillRange(0, secret.length, 0);
    }
  }

  static void _checkResponse(
    HttpClientResponse response,
    ModelServiceMedia media,
    ModelServiceProtocol protocol,
  ) {
    final status = response.statusCode;
    if (status != HttpStatus.ok) {
      throw FormatException(switch (status) {
        >= 300 && < 400 => '模型服务返回了重定向，请核对服务地址',
        403 when protocol == ModelServiceProtocol.azureTranslator =>
          '在线翻译服务拒绝请求，请检查资源区域、权限或配额',
        401 || 403 => '模型服务拒绝了密钥或权限',
        429 when protocol == ModelServiceProtocol.azureTranslator =>
          '在线翻译服务已限流或达到配额，请稍后重新核对',
        429 => '模型服务已限流，请稍后重新核对',
        _ => '模型服务返回状态 $status',
      });
    }
    media.validateResponse(response);
  }

  void close() => _http.close();
}
