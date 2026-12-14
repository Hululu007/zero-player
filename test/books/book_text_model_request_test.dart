import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/application/book_text_model_request.dart';
import 'package:zero_player/features/settings/data/model_service_store.dart';

void main() {
  test(
    'Messages previews its exact endpoint, system prompt and token budget',
    _messagesRequest,
  );
  test(
    'Gemini pins the model in the method path without a key parameter',
    _geminiRequest,
  );
  test('text protocols share the same request and reply size limits', _limits);
  test(
    'Messages reads ordered visible blocks and counts cache usage',
    _messagesReply,
  );
  test(
    'Gemini reads the final candidate and counts generated thoughts',
    _geminiReply,
  );
  test(
    'truncated, refused and tool replies cannot become saved text',
    _incompleteReplies,
  );
}

void _messagesRequest() {
  final origin = Uri.https('messages.example:8443');
  final base = Uri.https(origin.authority, '/gateway/v1/');
  final expected = Uri.https(origin.authority, '/gateway/v1/messages');
  expect(
    BookMessagesRequest.endpointFor(origin),
    Uri.https(origin.authority, '/v1/messages'),
  );
  final request = BookMessagesRequest(
    address: base,
    model: 'fixture-messages',
    prompt: '只读这一句🙂。',
    completionTokens: 650,
  );
  expect(request.endpoint, expected);
  expect(BookMessagesRequest.endpointFor(expected), expected);
  final body = jsonDecode(request.jsonBody) as Map;
  expect(
    body.keys,
    unorderedEquals(['model', 'system', 'messages', 'max_tokens', 'stream']),
  );
  expect(body['model'], 'fixture-messages');
  expect(body['system'], isA<String>());
  expect(body['messages'], [
    {'role': 'user', 'content': '只读这一句🙂。'},
  ]);
  expect(body['max_tokens'], 650);
  expect(body['stream'], isFalse);
  expect(request.byteLength, utf8.encode(request.jsonBody).length);
}

void _geminiRequest() {
  final base = Uri.https('gemini.example', '/proxy/v1beta/');
  final expected = Uri.parse(
    'https://gemini.example/proxy/v1beta/models/fixture-gemini:generateContent',
  );
  const selected = '岸边有一盏灯🙂。';
  final request = BookGeminiRequest(
    address: base,
    model: 'models/fixture-gemini',
    prompt: selected,
    completionTokens: 950,
  );
  expect(request.endpoint, expected);
  expect(request.endpoint.hasQuery, isFalse);
  expect(BookGeminiRequest.endpointFor(expected, 'fixture-gemini'), expected);
  expect(
    BookGeminiRequest.endpointFor(
      Uri.https('gemini.example'),
      'fixture-gemini',
    ).path,
    '/v1beta/models/fixture-gemini:generateContent',
  );
  expect(
    () => BookGeminiRequest.endpointFor(expected, 'different-model'),
    throwsFormatException,
  );
  expect(
    () => BookGeminiRequest.endpointFor(base, '../sample'),
    throwsFormatException,
  );
  final body = jsonDecode(request.jsonBody) as Map;
  expect(
    body.keys,
    unorderedEquals(['systemInstruction', 'contents', 'generationConfig']),
  );
  expect(body['contents'], [
    {
      'role': 'user',
      'parts': [
        {'text': selected},
      ],
    },
  ]);
  expect(body['generationConfig'], {
    'candidateCount': 1,
    'maxOutputTokens': 950,
  });
  expect(request.byteLength, utf8.encode(request.jsonBody).length);
}

void _limits() {
  final endpoint = Uri.https('text.example', '/v1');
  for (final build in [
    OpenAiChatRequest.new,
    BookMessagesRequest.new,
    BookGeminiRequest.new,
  ]) {
    BookTextModelRequest request(
      String prompt, {
      Uri? address,
      int tokens = 1024,
    }) => build(
      address: address ?? endpoint,
      model: 'fixture-model',
      prompt: prompt,
      completionTokens: tokens,
    );
    expect(() => request('🙂' * 17_000), throwsFormatException);
    expect(() => request('text', tokens: 4097), throwsFormatException);
    expect(
      () => request('text', address: endpoint.replace(query: 'key=fixture')),
      throwsFormatException,
    );
    expect(
      () => request(
        'ok',
      ).readReply(' ' * (BookTextModelRequest.maxReplyBytes + 1)),
      throwsFormatException,
    );
  }
}

void _messagesReply() {
  final request = _request(ModelServiceProtocol.messages);
  final raw = _messageReply([
    {'type': 'text', 'text': '岸边'},
    {'type': 'thinking', 'thinking': '合成思考夹具'},
    {'type': 'redacted_thinking', 'data': '合成签名夹具'},
    {'type': 'text', 'text': '有一盏灯。'},
  ]);
  expect(request.readReply(raw), (
    content: '岸边有一盏灯。',
    tokens: (input: 31, output: 7),
  ));
}

void _geminiReply() {
  final request = _request(ModelServiceProtocol.gemini);
  final raw = _geminiResponse([
    {'text': '合成思考夹具', 'thought': true},
    {'text': '岸边'},
    {'text': '有一盏灯。', 'thoughtSignature': '合成签名夹具'},
  ]);
  expect(request.readReply(raw), (
    content: '岸边有一盏灯。',
    tokens: (input: 31, output: 7),
  ));
}

void _incompleteReplies() {
  final messages = _request(ModelServiceProtocol.messages);
  final gemini = _request(ModelServiceProtocol.gemini);
  for (final reason in ['max_tokens', 'tool_use', 'refusal', 'pause_turn']) {
    expect(
      () => messages.readReply(
        _messageReply([
          {'type': 'text', 'text': '片段'},
        ], reason: reason),
      ),
      throwsFormatException,
    );
  }
  for (final reason in ['MAX_TOKENS', 'SAFETY', 'UNEXPECTED_TOOL_CALL', '']) {
    expect(
      () => gemini.readReply(
        _geminiResponse([
          {'text': '片段'},
        ], reason: reason),
      ),
      throwsFormatException,
    );
  }
  expect(
    () => messages.readReply(
      _messageReply([
        {'type': 'text', 'text': '片段'},
        {'type': 'tool_use', 'name': 'fixture'},
      ]),
    ),
    throwsFormatException,
  );
  expect(
    () => gemini.readReply(
      _geminiResponse([
        {
          'text': '片段',
          'functionCall': {'name': 'fixture'},
        },
      ]),
    ),
    throwsFormatException,
  );
  expect(
    () => gemini.readReply('{"promptFeedback":{"blockReason":"SAFETY"}}'),
    throwsFormatException,
  );
}

BookTextModelRequest _request(ModelServiceProtocol protocol) =>
    BookTextModelRequest.forService(
      (
        id: 'fixture',
        revision: 1,
        label: '夹具',
        protocol: protocol,
        endpoint: Uri.https('text.example', '/v1'),
        model: 'fixture',
        region: null,
      ),
      '岸边有一盏灯。',
      completionTokens: 1024,
    );

String _messageReply(
  List<Map<String, Object?>> content, {
  String reason = 'end_turn',
}) => jsonEncode({
  'role': 'assistant',
  'type': 'message',
  'stop_reason': reason,
  'content': content,
  'usage': {
    'input_tokens': 23,
    'output_tokens': 7,
    'cache_read_input_tokens': 5,
    'cache_creation_input_tokens': 3,
  },
});

String _geminiResponse(
  List<Map<String, Object?>> parts, {
  String reason = 'STOP',
}) => jsonEncode({
  'candidates': [
    {
      'finishReason': reason,
      'content': {'role': 'model', 'parts': parts},
    },
  ],
  'usageMetadata': {
    'promptTokenCount': 31,
    'cachedContentTokenCount': 5,
    'candidatesTokenCount': 4,
    'thoughtsTokenCount': 3,
  },
});
