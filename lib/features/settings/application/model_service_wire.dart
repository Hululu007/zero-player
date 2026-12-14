import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../books/application/book_speech_request.dart';
import '../../books/application/book_text_model_request.dart';
import '../data/model_service_store.dart';

/// Shared headers for the configured protocol. The caller owns the key bytes.
Map<String, String> modelServiceCredentials(
  ModelServiceProtocol protocol,
  Uint8List secret, {
  String? region,
}) {
  if (secret.isEmpty ||
      secret.length > 4096 ||
      secret.any((byte) => byte < 33 || byte > 126)) {
    throw const FormatException('模型 API 密钥格式无效，请重新绑定');
  }
  final key = ascii.decode(secret);
  return switch (protocol) {
    ModelServiceProtocol.openAiCompatible => {
      HttpHeaders.authorizationHeader: 'Bearer $key',
    },
    ModelServiceProtocol.messages => {
      'x-api-key': key,
      'anthropic-version': BookMessagesRequest.apiVersion,
    },
    ModelServiceProtocol.gemini => {'x-goog-api-key': key},
    ModelServiceProtocol.azureSpeech => {
      'ocp-apim-subscription-key': key,
      'x-microsoft-outputformat': AzureSpeechRequest.outputFormat,
      HttpHeaders.userAgentHeader: 'Zero Player',
    },
    ModelServiceProtocol.azureTranslator => {
      'ocp-apim-subscription-key': key,
      if (region != null && region.isNotEmpty)
        'ocp-apim-subscription-region': region,
    },
  };
}

enum ModelServiceMedia {
  json('application/json', 'application/json', {
    'application/json',
  }, BookTextModelRequest.maxReplyBytes),
  pcm(
    'application/json',
    'audio/pcm, application/octet-stream',
    {'audio/pcm', 'audio/x-pcm', 'audio/raw', 'application/octet-stream'},
    BookSpeechRequest.pcmReplyLimit,
  ),
  wave(
    'application/ssml+xml',
    'audio/wav, audio/x-wav, application/octet-stream',
    {
      'audio/wav',
      'audio/x-wav',
      'audio/wave',
      'audio/vnd.wave',
      'application/octet-stream',
    },
    BookSpeechRequest.waveReplyLimit,
  );

  const ModelServiceMedia(
    this.requestType,
    this.accept,
    this.responseTypes,
    this.maxBytes,
  );
  final String requestType;
  final String accept;
  final Set<String> responseTypes;
  final int maxBytes;

  Map<String, String> requestHeaders(ModelService service, Uint8List secret) =>
      {
        ...modelServiceCredentials(
          service.protocol,
          secret,
          region: service.region,
        ),
        HttpHeaders.contentTypeHeader: requestType,
        HttpHeaders.acceptHeader: accept,
      };

  void validateResponse(HttpClientResponse response, {int? byteLimit}) {
    final headers = response.headers;
    final type = headers
        .value(HttpHeaders.contentTypeHeader)
        ?.split(';')
        .first
        .trim()
        .toLowerCase();
    final encoding = headers.value(HttpHeaders.contentEncodingHeader);
    if ((encoding != null && encoding.toLowerCase() != 'identity') ||
        !responseTypes.contains(type)) {
      throw const FormatException('模型响应类型与已确认的请求不符');
    }
    final size = int.tryParse(
      headers.value(HttpHeaders.contentLengthHeader) ?? '',
    );
    if (size != null && size > (byteLimit ?? maxBytes)) {
      throw const FormatException('模型回复超过大小限制');
    }
  }
}
