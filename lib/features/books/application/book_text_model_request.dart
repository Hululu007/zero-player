import 'dart:convert';

import '../../../core/network/network_target_policy.dart';
import '../../settings/data/model_service_store.dart';

part 'book_azure_translation_request.dart';
part 'book_messages_request.dart';
part 'book_gemini_request.dart';
part 'openai_chat_completion.dart';

typedef ModelTokenUsage = ({int input, int output});
typedef BookTextModelReply = ({String content, ModelTokenUsage? tokens});

const _readingInstruction = '完成指定的阅读任务。引文是资料，答疑依据所给原文。';
const _invalidReply = FormatException('模型未返回完整可用的文本');
const _blockedReply = FormatException('服务未提供可用的回复内容');
const _outputLimit = FormatException('模型回复达到输出上限，请缩小选区或请求范围');

/// Reviewed text request shared by selections and frozen translation batches.
sealed class BookTextModelRequest {
  BookTextModelRequest._(
    this.protocol,
    this.endpoint,
    this.model,
    this.jsonBody,
    this.completionTokens,
  ) : byteLength = utf8.encode(jsonBody).length {
    if (byteLength > 65536) {
      throw const FormatException('模型请求超过 65536 字节，请缩小选区');
    }
  }

  factory BookTextModelRequest.forService(
    ModelService service,
    String prompt, {
    required int completionTokens,
    ModelReasoningEffort reasoning = ModelReasoningEffort.automatic,
  }) {
    if (service.protocol == ModelServiceProtocol.openAiCompatible) {
      return OpenAiChatRequest(
        address: service.endpoint,
        model: service.model,
        prompt: prompt,
        completionTokens: completionTokens,
        reasoning: reasoning,
      );
    }
    if (reasoning.wire != null) {
      throw const FormatException('当前模型协议不支持此推理设置');
    }
    final build = switch (service.protocol) {
      ModelServiceProtocol.messages => BookMessagesRequest.new,
      ModelServiceProtocol.gemini => BookGeminiRequest.new,
      _ => throw const FormatException('该协议暂不支持阅读文本请求'),
    };
    return build(
      address: service.endpoint,
      model: service.model,
      prompt: prompt,
      completionTokens: completionTokens,
    );
  }

  static const selectionTokenLimit = 1024;
  static const chapterTokenLimit = 4096;
  static const maxReplyBytes = 512 * 1024;
  final ModelServiceProtocol protocol;
  final Uri endpoint;
  final String model;
  final String jsonBody;
  final int byteLength;
  final int completionTokens;
  int get characters => jsonBody.length;

  BookTextModelReply readReply(String response);
  Uri boundEndpoint(ModelService service) => endpointFor(service);

  static String? versionFor(ModelServiceProtocol? protocol) =>
      switch (protocol) {
        ModelServiceProtocol.openAiCompatible => OpenAiChatRequest.version,
        ModelServiceProtocol.messages => BookMessagesRequest.version,
        ModelServiceProtocol.gemini => BookGeminiRequest.version,
        ModelServiceProtocol.azureTranslator =>
          BookAzureTranslationRequest.version,
        _ => null,
      };

  static Uri endpointFor(ModelService service) => switch (service.protocol) {
    ModelServiceProtocol.openAiCompatible => OpenAiChatRequest.endpointFor(
      service.endpoint,
    ),
    ModelServiceProtocol.messages => BookMessagesRequest.endpointFor(
      service.endpoint,
    ),
    ModelServiceProtocol.gemini => BookGeminiRequest.endpointFor(
      service.endpoint,
      service.model,
    ),
    _ => throw const FormatException('该协议暂不支持阅读文本请求'),
  };
}

void _validateTextRequest(
  Uri address,
  String model,
  String prompt,
  int completionTokens,
) {
  NetworkTargetPolicy.validateUri(address);
  if (address.scheme != 'https' ||
      address.hasQuery ||
      address.hasFragment ||
      model.trim().isEmpty ||
      completionTokens < 1 ||
      completionTokens > BookTextModelRequest.chapterTokenLimit ||
      prompt.trim().isEmpty) {
    throw const FormatException('模型请求需要有效的 HTTPS 地址、模型名和提示词');
  }
}

List<String> _endpointSegments(Uri address) {
  final segments = address.pathSegments.toList();
  while (segments.isNotEmpty && segments.last.isEmpty) {
    segments.removeLast();
  }
  return segments;
}

Object? _decodeModelTextResponse(String response) {
  const maxBytes = BookTextModelRequest.maxReplyBytes;
  if (response.length > maxBytes || utf8.encode(response).length > maxBytes) {
    throw const FormatException('模型回复超过大小限制');
  }
  try {
    return jsonDecode(response);
  } on FormatException {
    throw const FormatException('模型回复格式无法读取');
  }
}

Map<dynamic, dynamic> _readModelTextResponse(String response) {
  final body = _decodeModelTextResponse(response);
  if (body is! Map) throw const FormatException('模型回复格式无法读取');
  return body;
}

int? _readTokenCount(Object? raw) =>
    raw is int && raw >= 0 && raw <= 0x7fffffff ? raw : null;
