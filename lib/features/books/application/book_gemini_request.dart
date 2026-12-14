part of 'book_text_model_request.dart';

final class BookGeminiRequest extends BookTextModelRequest {
  factory BookGeminiRequest({
    required Uri address,
    required String model,
    required String prompt,
    int completionTokens = BookTextModelRequest.selectionTokenLimit,
  }) {
    _validateTextRequest(address, model, prompt, completionTokens);
    return BookGeminiRequest._(
      endpointFor(address, model),
      model,
      jsonEncode({
        'systemInstruction': {
          'parts': [
            {'text': _readingInstruction},
          ],
        },
        'contents': [
          {
            'role': 'user',
            'parts': [
              {'text': prompt},
            ],
          },
        ],
        'generationConfig': {
          'candidateCount': 1,
          'maxOutputTokens': completionTokens,
        },
      }),
      completionTokens,
    );
  }

  BookGeminiRequest._(Uri endpoint, String model, String body, int tokens)
    : super._(ModelServiceProtocol.gemini, endpoint, model, body, tokens);

  static const version = 'gemini-generate-content-selection-v1';
  static final _modelId = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,159}$');
  static const _textPartFields = {
    'text',
    'thought',
    'thoughtSignature',
    'partMetadata',
  };

  static Uri endpointFor(Uri address, String configuredModel) {
    final model = configuredModel.startsWith('models/')
        ? configuredModel.substring('models/'.length)
        : configuredModel;
    if (!_modelId.hasMatch(model)) {
      throw const FormatException('Gemini 模型名称无效');
    }
    final action = '$model:generateContent';
    final path = _endpointSegments(address);
    if (path.length >= 2 && path[path.length - 2] == 'models') {
      if (path.last != action && path.last != model) {
        throw const FormatException('Gemini 地址的模型或方法与配置不一致');
      }
      path.removeLast();
    }
    return address.replace(
      pathSegments: [
        if (path.isEmpty) 'v1beta',
        ...path,
        if (path.lastOrNull != 'models') 'models',
        action,
      ],
    );
  }

  @override
  BookTextModelReply readReply(String response) {
    final body = _readModelTextResponse(response);
    if (body['promptFeedback'] case {
      'blockReason': final String reason,
    } when reason != 'BLOCK_REASON_UNSPECIFIED') {
      throw _blockedReply;
    }
    if (body case {'candidates': [final Map candidate]}) {
      switch (candidate['finishReason']) {
        case 'MAX_TOKENS':
          throw _outputLimit;
        case 'SAFETY' ||
            'RECITATION' ||
            'BLOCKLIST' ||
            'PROHIBITED_CONTENT' ||
            'SPII':
          throw _blockedReply;
      }
      if (candidate case {
        'finishReason': 'STOP',
        'content': {'parts': final List parts},
      }) {
        final role = candidate['content']['role'];
        if (role != null && role != 'model') throw _invalidReply;
        final content = _finalText(parts);
        return (content: content, tokens: _geminiUsage(body['usageMetadata']));
      }
    }
    throw _invalidReply;
  }

  static String _finalText(List parts) {
    final text = StringBuffer();
    for (final part in parts) {
      if (part is! Map || !part.keys.every(_textPartFields.contains)) {
        throw _invalidReply;
      }
      final thought = part['thought'];
      if (thought != null && thought is! bool) throw _invalidReply;
      if (part['text'] case final String value) {
        if (thought != true) text.write(value);
      } else if (part['text'] != null || part['thoughtSignature'] is! String) {
        throw _invalidReply;
      }
    }
    final content = text.toString().trim();
    if (content.isEmpty) throw _invalidReply;
    return content;
  }
}

ModelTokenUsage? _geminiUsage(Object? raw) {
  if (raw is! Map) return null;
  final prompt = _readTokenCount(raw['promptTokenCount']);
  final tools = _readTokenCount(raw['toolUsePromptTokenCount'] ?? 0);
  final candidates = _readTokenCount(raw['candidatesTokenCount']);
  final thoughts = _readTokenCount(raw['thoughtsTokenCount'] ?? 0);
  if (prompt == null ||
      tools == null ||
      candidates == null ||
      thoughts == null) {
    return null;
  }
  return (input: prompt + tools, output: candidates + thoughts);
}
