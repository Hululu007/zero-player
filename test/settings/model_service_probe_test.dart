import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/core/network/request_trace.dart';
import 'package:zero_player/features/settings/application/model_service_probe.dart';
import 'package:zero_player/features/settings/data/model_service_store.dart';

import '../../test_support/local_voice_fixture.dart';
import '../../test_support/model_http_fixture.dart';
import '../../test_support/model_tls_fixture.dart';

const _key = 'synthetic-probe-key';
final _secret = Uint8List.fromList(ascii.encode(_key));
final _base = Uri.https('models.example', '/v1');

void main() {
  for (final (protocol, capability, path, credential) in [
    (
      ModelServiceProtocol.openAiCompatible,
      ModelProbeCapability.text,
      '/v1/chat/completions',
      HttpHeaders.authorizationHeader,
    ),
    (
      ModelServiceProtocol.openAiCompatible,
      ModelProbeCapability.speech,
      '/v1/audio/speech',
      HttpHeaders.authorizationHeader,
    ),
    (
      ModelServiceProtocol.messages,
      ModelProbeCapability.text,
      '/v1/messages',
      'x-api-key',
    ),
    (
      ModelServiceProtocol.gemini,
      ModelProbeCapability.text,
      '/v1/models/probe-model:generateContent',
      'x-goog-api-key',
    ),
    (
      ModelServiceProtocol.azureSpeech,
      ModelProbeCapability.speech,
      '/cognitiveservices/v1',
      'ocp-apim-subscription-key',
    ),
    (
      ModelServiceProtocol.azureTranslator,
      ModelProbeCapability.translation,
      '/v1/translate',
      'ocp-apim-subscription-key',
    ),
  ]) {
    test(
      '${protocol.name} ${capability.name} uses the approved wire request',
      () async {
        await _checkSample(protocol, capability, path, credential);
      },
    );
  }
  test(
    'probe classifies HTTPS, authentication and capability separately',
    _classifications,
  );
  test('probe never follows a redirect', _noRedirect);
  test(
    'a revoked credential stops the sample before any bytes are sent',
    _beforeSend,
  );
  test(
    'cancellation drops a sample response already being received',
    _cancelStreaming,
  );
}

Future<void> _checkSample(
  ModelServiceProtocol protocol,
  ModelProbeCapability capability,
  String path,
  String credential,
) async {
  final speech = capability == ModelProbeCapability.speech;
  final azure = protocol == ModelServiceProtocol.azureSpeech;
  final translator = protocol == ModelServiceProtocol.azureTranslator;
  final sample = ModelProbeRequest(
    protocol: protocol,
    capability: capability,
    address: azure
        ? Uri.https('models.example', '/cognitiveservices/v1')
        : _base,
    model: azure ? 'zh-CN-XiaoxiaoNeural' : 'probe-model',
    region: translator ? 'EastUS2' : null,
  );
  final endpoint = Uri.https(
    'models.example',
    path,
    translator ? {'api-version': '3.0', 'from': 'en', 'to': 'zh-Hans'} : null,
  );
  expect(sample.endpoint, endpoint);
  expect(
    sample.completionTokens,
    capability == ModelProbeCapability.text ? 128 : 0,
  );
  final traces = <Map<String, Object?>>[];
  final bodies = <String>[];
  var credentialChecks = 0;
  final fixture = await ModelTlsFixture.bind(endpoint, (request) async {
    expect(request.method, 'POST');
    expect(request.requestedUri, endpoint);
    expect(
      request.headers.value(credential),
      credential == HttpHeaders.authorizationHeader ? 'Bearer $_key' : _key,
    );
    expect(
      request.headers.value('anthropic-version'),
      protocol == ModelServiceProtocol.messages ? '2023-06-01' : null,
    );
    expect(
      request.headers.value('ocp-apim-subscription-region'),
      translator ? 'eastus2' : null,
    );
    expect(
      request.headers.contentType?.mimeType,
      azure ? 'application/ssml+xml' : 'application/json',
    );
    bodies.add(await utf8.decoder.bind(request).join());
    if (speech) {
      request.response.headers.contentType = ContentType(
        'audio',
        azure ? 'wav' : 'pcm',
      );
      request.response.add(
        azure ? sampleSpeechWave(rate: 24000) : sampleSpeechPcm(),
      );
    } else {
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode(_textReply(protocol)));
    }
    await request.response.close();
  });
  addTearDown(fixture.close);

  final result = await traceRequests(
    traces,
    () => ModelServiceProbe(client: fixture.client).run(
      sample,
      _secret,
      CancellationToken(),
      require: () {},
      verifyCredential: () async => credentialChecks++,
    ),
  );
  expect(fixture.attempts, [endpoint]);
  expect(fixture.listenerErrors, isEmpty);
  expect(credentialChecks, 1);
  expect(bodies, [sample.payload]);
  expect(bodies.single, contains(sample.sample));
  expect(bodies.single, isNot(contains(_key)));
  expect(traces, isEmpty);
  expect(result.httpStatus, HttpStatus.ok);
  expect(result.authentication, ModelProbeState.passed);
  expect(result.model, ModelProbeState.passed);
  expect(result.capability, ModelProbeState.passed);
  expect(result.usage, speech || translator ? null : (input: 9, output: 1));
  expect(
    result.audioDuration,
    speech ? const Duration(milliseconds: 700) : null,
  );
}

Object _textReply(ModelServiceProtocol protocol, [String reply = 'OK']) =>
    switch (protocol) {
      ModelServiceProtocol.messages => {
        'role': 'assistant',
        'type': 'message',
        'stop_reason': 'end_turn',
        'content': [
          {'type': 'text', 'text': reply},
        ],
        'usage': {'input_tokens': 9, 'output_tokens': 1},
      },
      ModelServiceProtocol.gemini => {
        'candidates': [
          {
            'finishReason': 'STOP',
            'content': {
              'role': 'model',
              'parts': [
                {'text': reply},
              ],
            },
          },
        ],
        'usageMetadata': {'promptTokenCount': 9, 'candidatesTokenCount': 1},
      },
      ModelServiceProtocol.azureTranslator => [
        {
          'translations': [
            {'to': 'zh-Hans', 'text': '灯亮着。'},
          ],
        },
      ],
      _ => {
        'choices': [
          {
            'finish_reason': 'stop',
            'message': {'role': 'assistant', 'content': reply},
          },
        ],
        'usage': {'prompt_tokens': 9, 'completion_tokens': 1},
      },
    };

ModelProbeRequest _textSample() => ModelProbeRequest(
  protocol: ModelServiceProtocol.openAiCompatible,
  capability: ModelProbeCapability.text,
  address: _base,
  model: 'probe-model',
);

Future<void> _classifications() async {
  const no = ModelProbeState.failed;
  const unknown = ModelProbeState.unverified;
  const yes = ModelProbeState.passed;
  final sample = _textSample();
  for (final (code, type, body, evidence) in [
    (401, 'application/json', '{"error":{}}', (no, unknown, unknown)),
    (403, 'application/json', '{"error":{}}', (unknown, unknown, unknown)),
    (
      404,
      'application/json',
      '{"error":{"code":"model_not_found"}}',
      (unknown, no, unknown),
    ),
    (404, 'text/html', '<html />', (unknown, unknown, unknown)),
    (200, 'text/html', '<html />', (unknown, unknown, no)),
    (200, 'application/json', '{"choices":[]}', (unknown, unknown, no)),
    (
      200,
      'application/json',
      jsonEncode(_textReply(ModelServiceProtocol.openAiCompatible, '另外的文本')),
      (yes, yes, no),
    ),
  ]) {
    final fixture = ModelHttpFixture(
      sample.endpoint,
      (_) => (
        status: code,
        headers: {HttpHeaders.contentTypeHeader: type},
        body: Stream.value(utf8.encode(body)),
      ),
    );
    final probe = ModelServiceProbe(
      client: () => fixture.run(MediaHttpClient.new),
    );
    final result = await probe.run(
      sample,
      _secret,
      CancellationToken(),
      require: () {},
    );
    expect(result.httpStatus, code);
    expect((result.authentication, result.model, result.capability), evidence);
    expect(fixture.sent, hasLength(1));
  }
}

Future<void> _noRedirect() async {
  final sample = _textSample();
  final tls = await ModelTlsFixture.bind(sample.endpoint, (request) async {
    await request.drain<void>();
    request.response.statusCode = HttpStatus.temporaryRedirect;
    request.response.headers.set(
      HttpHeaders.locationHeader,
      'https://another.example/v1',
    );
    await request.response.close();
  });
  addTearDown(tls.close);
  final result = await ModelServiceProbe(
    client: tls.client,
  ).run(sample, _secret, CancellationToken(), require: () {});
  expect(result.httpStatus, HttpStatus.temporaryRedirect);
  expect(result.authentication, ModelProbeState.unverified);
  expect(result.capability, ModelProbeState.unverified);
  expect(tls.attempts, [sample.endpoint]);
}

Future<void> _beforeSend() async {
  final sample = _textSample();
  final fixture = ModelHttpFixture(
    sample.endpoint,
    (_) => throw StateError('sent'),
  );
  final probe = ModelServiceProbe(
    client: () => fixture.run(MediaHttpClient.new),
  );
  final token = CancellationToken();
  await expectLater(
    probe.run(
      sample,
      _secret,
      token,
      require: () {},
      verifyCredential: () async {
        token.cancel();
      },
    ),
    throwsA(isA<RequestCancelled>()),
  );
  expect(fixture.sent, isEmpty);
  expect(fixture.writtenBytes, 0);
}

Future<void> _cancelStreaming() async {
  final sample = _textSample();
  final received = Completer<void>();
  final stream = StreamController<List<int>>(onListen: received.complete);
  final fixture = ModelHttpFixture(
    sample.endpoint,
    (_) => (
      status: 200,
      headers: {HttpHeaders.contentTypeHeader: 'application/json'},
      body: stream.stream,
    ),
  );
  final probe = ModelServiceProbe(
    client: () => fixture.run(MediaHttpClient.new),
  );
  final token = CancellationToken();
  final result = expectLater(
    probe.run(sample, _secret, token, require: () {}),
    throwsA(isA<RequestCancelled>()),
  );
  await received.future;
  stream.add(utf8.encode('{"choices":['));
  token.cancel();
  await result;
  await stream.close();
  expect(fixture.aborted, 1);
}
