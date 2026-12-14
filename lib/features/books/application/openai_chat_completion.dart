part of 'book_text_model_request.dart';

/// Wire format used by the selection request preview and its in-process fixture.
/// The body contains only the prompt and protocol fields, without credentials.
final class OpenAiChatRequest extends BookTextModelRequest {
  factory OpenAiChatRequest({
    required Uri address,
    required String model,
    required String prompt,
    int completionTokens = BookTextModelRequest.selectionTokenLimit,
    ModelReasoningEffort reasoning = ModelReasoningEffort.automatic,
  }) {
    _validateTextRequest(address, model, prompt, completionTokens);
    final body = jsonEncode({
      'model': model,
      'messages': [
        {'role': 'system', 'content': _readingInstruction},
        {'role': 'user', 'content': prompt},
      ],
      'stream': false,
      'max_completion_tokens': completionTokens,
      'reasoning_effort': ?reasoning.wire,
    });
    return OpenAiChatRequest._(
      endpointFor(address),
      model,
      body,
      completionTokens,
    );
  }

  OpenAiChatRequest._(Uri endpoint, String model, String body, int tokens)
    : super._(
        ModelServiceProtocol.openAiCompatible,
        endpoint,
        model,
        body,
        tokens,
      );

  static const version = 'openai-chat-selection-v1';

  @override
  BookTextModelReply readReply(String response) =>
      readOpenAiChatCompletion(response);

  static Uri endpointFor(Uri address) {
    final segments = _endpointSegments(address);
    if (segments.length >= 2 &&
        segments[segments.length - 2] == 'chat' &&
        segments.last == 'completions') {
      return address;
    }
    return address.replace(pathSegments: [...segments, 'chat', 'completions']);
  }
}

BookTextModelReply readOpenAiChatCompletion(String response) {
  final body = _readModelTextResponse(response);
  if (body case {'choices': [final Map choice]}) {
    if (choice['finish_reason'] == 'length') {
      throw _outputLimit;
    }
    if (choice['finish_reason'] == 'content_filter') {
      throw _blockedReply;
    }
    if (choice case {
      'finish_reason': 'stop',
      'message': {'role': 'assistant', 'content': final String text},
    } when text.trim().isNotEmpty) {
      final message = choice['message'] as Map;
      final calls = message['tool_calls'];
      if (message['refusal'] == null &&
          message['function_call'] == null &&
          (calls == null || calls is List && calls.isEmpty)) {
        return (content: text.trim(), tokens: _openAiUsage(body['usage']));
      }
    }
  }
  throw _invalidReply;
}

ModelTokenUsage? _openAiUsage(Object? raw) => switch (raw) {
  {'prompt_tokens': final int input, 'completion_tokens': final int output}
      when input >= 0 && output >= 0 =>
    (input: input, output: output),
  _ => null,
};
