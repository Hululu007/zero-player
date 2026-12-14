import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/settings/data/model_service_store.dart';

import 'model_tls_fixture.dart';

/// Two HTTPS catalog pages and a single fixed text sample on the same origin.
final class CatalogProbeFixture {
  CatalogProbeFixture(this.protocol);
  final ModelServiceProtocol protocol;
  bool get gemini => protocol == ModelServiceProtocol.gemini;
  String get model => gemini ? 'fixture-gemini' : 'fixture-messages';
  static const key = 'native-model-probe-fixture';
  static const sample = '请只回复 OK 两个字母。';
  late final base = Uri.https('models.example', gemini ? '/v1beta' : '/v1');
  late final page = Uri.parse('$base/models');
  late final next = page.replace(
    queryParameters: gemini
        ? {'pageToken': 'fixture+/='}
        : {'after_id': 'fixture-other'},
  );
  late final endpoint = Uri.parse(
    gemini ? '$page/$model:generateContent' : '$base/messages',
  );
  final requests = <Uri>[];
  Future<ModelTlsFixture> bind() =>
      ModelTlsFixture.bind(endpoint, _handle, pageEndpoints: [page, next]);

  Future<void> _handle(HttpRequest request) async {
    final address = request.requestedUri;
    requests.add(address);
    final headers = request.headers;
    expectSync(headers.value(gemini ? 'x-goog-api-key' : 'x-api-key'), key);
    expectSync(headers.value('authorization'), isNull);
    if (!gemini) expectSync(headers.value('anthropic-version'), '2023-06-01');
    final body = await utf8.decoder.bind(request).join();
    expectSync(body, isNot(contains(key)));
    Object response;
    if (address == endpoint) {
      expectSync(request.method, 'POST');
      expectSync(requests, [page, next, endpoint]);
      response = _sampleReply(jsonDecode(body) as Map);
    } else {
      expectSync(request.method, 'GET');
      expectSync(body, isEmpty);
      expectSync(address, anyOf(page, next));
      response = _catalog(address == page);
    }
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(response));
    await request.response.close();
  }

  Object _catalog(bool first) {
    final name = first ? 'fixture-other' : model;
    if (gemini) {
      return {
        'models': [
          {
            'name': 'models/$name',
            'supportedGenerationMethods': ['generateContent'],
          },
          if (first)
            {
              'name': 'models/fixture-embedding',
              'supportedGenerationMethods': ['embedContent'],
            },
        ],
        if (first) 'nextPageToken': 'fixture+/=',
      };
    }
    return {
      'data': [
        {'id': name},
      ],
      'has_more': first,
      if (first) 'last_id': name,
    };
  }

  Object _sampleReply(Map body) {
    if (gemini) {
      expectSync(body['generationConfig']['maxOutputTokens'], 128);
      expectSync(body['contents'], [
        {
          'role': 'user',
          'parts': [
            {'text': sample},
          ],
        },
      ]);
      return {
        'candidates': [
          {
            'finishReason': 'STOP',
            'content': {
              'role': 'model',
              'parts': [
                {'text': 'OK'},
              ],
            },
          },
        ],
        'usageMetadata': {'promptTokenCount': 9, 'candidatesTokenCount': 1},
      };
    }
    expectSync(body['model'], model);
    expectSync(body['max_tokens'], 128);
    expectSync(body['stream'], isFalse);
    expectSync(body['messages'], [
      {'role': 'user', 'content': sample},
    ]);
    return {
      'role': 'assistant',
      'type': 'message',
      'stop_reason': 'end_turn',
      'content': [
        {'type': 'text', 'text': 'OK'},
      ],
      'usage': {'input_tokens': 9, 'output_tokens': 1},
    };
  }
}
