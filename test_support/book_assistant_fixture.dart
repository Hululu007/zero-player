import 'dart:convert';

import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/domain/book_assistant.dart';
import 'package:zero_player/features/settings/data/model_service_store.dart';

final class FakeBookAssistantProvider implements LocalBookAssistantProvider {
  FakeBookAssistantProvider(this.run);
  final Future<String> Function(BookAssistantPrompt, CancellationToken) run;

  @override
  String get id => 'selection-fixture';
  @override
  String get label => '本机测试夹具';
  @override
  Future<String> complete(
    BookAssistantPrompt prompt,
    CancellationToken token,
  ) => run(prompt, token);
}

String chatCompletionFixture(
  String text, {
  String finishReason = 'stop',
  int inputTokens = 31,
  int outputTokens = 7,
}) => jsonEncode({
  'choices': [
    {
      'index': 0,
      'message': {'role': 'assistant', 'content': text},
      'finish_reason': finishReason,
    },
  ],
  'usage': {'prompt_tokens': inputTokens, 'completion_tokens': outputTokens},
});

String citedQuestionFixture(
  List<Map<String, Object>> claims, {
  List<String> followUps = const [],
}) => jsonEncode({'claims': claims, 'followUps': followUps});

String bookTextReplyFixture(ModelServiceProtocol protocol, String text) =>
    switch (protocol) {
      ModelServiceProtocol.openAiCompatible => chatCompletionFixture(text),
      ModelServiceProtocol.messages => jsonEncode({
        'type': 'message',
        'role': 'assistant',
        'stop_reason': 'end_turn',
        'content': [
          {'type': 'text', 'text': text},
        ],
        'usage': {
          'input_tokens': 23,
          'cache_read_input_tokens': 5,
          'cache_creation_input_tokens': 3,
          'output_tokens': 7,
        },
      }),
      ModelServiceProtocol.gemini => jsonEncode({
        'candidates': [
          {
            'finishReason': 'STOP',
            'content': {
              'role': 'model',
              'parts': [
                {'text': text},
              ],
            },
          },
        ],
        'usageMetadata': {
          'promptTokenCount': 31,
          'candidatesTokenCount': 4,
          'thoughtsTokenCount': 3,
        },
      }),
      _ => throw ArgumentError.value(protocol, 'protocol'),
    };
