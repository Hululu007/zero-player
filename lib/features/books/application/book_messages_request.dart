part of 'book_text_model_request.dart';

final class BookMessagesRequest extends BookTextModelRequest {
  factory BookMessagesRequest({
    required Uri address,
    required String model,
    required String prompt,
    int completionTokens = BookTextModelRequest.selectionTokenLimit,
  }) {
    _validateTextRequest(address, model, prompt, completionTokens);
    return BookMessagesRequest._(
      endpointFor(address),
      model,
      jsonEncode({
        'model': model,
        'system': _readingInstruction,
        'messages': [
          {'role': 'user', 'content': prompt},
        ],
        'max_tokens': completionTokens,
        'stream': false,
      }),
      completionTokens,
    );
  }

  BookMessagesRequest._(Uri endpoint, String model, String body, int tokens)
    : super._(ModelServiceProtocol.messages, endpoint, model, body, tokens);

  static const apiVersion = '2023-06-01';
  static const version = 'messages-$apiVersion-selection-v1';

  static Uri endpointFor(Uri address) {
    final path = _endpointSegments(address);
    if (path.lastOrNull == 'messages') return address;
    return address.replace(
      pathSegments: [if (path.isEmpty) 'v1', ...path, 'messages'],
    );
  }

  @override
  BookTextModelReply readReply(String response) {
    final body = _readModelTextResponse(response);
    if (body['stop_reason'] == 'max_tokens' ||
        body['stop_reason'] == 'model_context_window_exceeded') {
      throw _outputLimit;
    }
    if (body['stop_reason'] == 'refusal') throw _blockedReply;
    if (body case {
      'type': 'message',
      'role': 'assistant',
      'stop_reason': 'end_turn',
      'content': final List blocks,
    }) {
      final text = StringBuffer();
      for (final block in blocks) {
        switch (block) {
          case {'type': 'text', 'text': final String value}:
            text.write(value);
          case {'type': 'thinking' || 'redacted_thinking'}:
            break;
          default:
            throw _invalidReply;
        }
      }
      final content = text.toString().trim();
      if (content.isNotEmpty) {
        return (content: content, tokens: _messagesUsage(body['usage']));
      }
    }
    throw _invalidReply;
  }
}

ModelTokenUsage? _messagesUsage(Object? raw) {
  if (raw is! Map) return null;
  final input = _readTokenCount(raw['input_tokens']);
  final output = _readTokenCount(raw['output_tokens']);
  final cached = _readTokenCount(raw['cache_read_input_tokens'] ?? 0);
  final created = _readTokenCount(raw['cache_creation_input_tokens'] ?? 0);
  if (input == null || output == null || cached == null || created == null) {
    return null;
  }
  return (input: input + cached + created, output: output);
}
