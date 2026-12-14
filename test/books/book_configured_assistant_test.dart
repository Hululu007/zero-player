import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/core/network/request_trace.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/application/book_model_authorization.dart';
import 'package:zero_player/features/books/application/book_prompt_templates.dart';
import 'package:zero_player/features/books/application/book_reading_assistant.dart';
import 'package:zero_player/features/books/application/book_translation_glossary.dart';
import 'package:zero_player/features/books/application/book_model_transport.dart';
import 'package:zero_player/features/books/application/book_text_model_request.dart';
import 'package:zero_player/features/books/data/book_store.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_assistant.dart';
import 'package:zero_player/features/books/domain/book_prompt_template.dart';
import 'package:zero_player/features/books/domain/book_question_answer.dart';
import 'package:zero_player/features/books/domain/book_text_version.dart';
import 'package:zero_player/features/settings/data/model_scene_bindings.dart';
import 'package:zero_player/features/settings/data/model_service_store.dart';
import 'package:zero_player/features/supervision/application/external_sharing_policy.dart';
import 'package:zero_player/features/supervision/application/supervision_controller.dart';
import 'package:zero_player/features/supervision/domain/supervision_rules.dart';

import '../../test_support/book_assistant_fixture.dart';
import '../../test_support/model_http_fixture.dart';
import '../../test_support/model_service_fixture.dart';
import '../../test_support/model_tls_fixture.dart';
import '../../test_support/supervision_fixture.dart';

part 'book_configured_question_cases.dart';

void main() {
  test(
    'request and reply use the bounded Chat Completions format',
    _wireFormat,
  );
  test(
    'a preview confirms one exact request and saved results need no new call',
    _confirmedRequest,
  );
  test(
    'question history is opt-in and bound to a separately cached request',
    _citedQuestionHistory,
  );
  test(
    'an unresolvable answer is never saved as a cited reply',
    _unresolvedQuestionReply,
  );
  test(
    'a change in a secondary chapter invalidates reviewed requests and cache replay',
    _crossChapterQuestionVersions,
  );
  test(
    'runtime repeats the grant and exact selection checks after preview',
    _scopeChanges,
  );
  test(
    'an in-flight request is cancelled by revocation and a late reply is ignored',
    _revokeWhileRunning,
  );
  test(
    'restored pending request retains the original template, glossary and request ID',
    _resumeAfterReopen,
  );
  test(
    'an unavailable provider cannot consume quota or create pending work',
    _previewWithoutProvider,
  );
  test(
    'a binding changed away and back invalidates the old approved preview',
    _bindingChanges,
  );
  test(
    'cancelling while revalidating for publication leaves only the pending record',
    _cancelBeforeSave,
  );
  for (final protocol in [
    ModelServiceProtocol.openAiCompatible,
    ModelServiceProtocol.messages,
    ModelServiceProtocol.gemini,
  ]) {
    test(
      '${protocol.label} sends reviewed JSON once and omits it from traces',
      () => _sendReviewedJson(protocol),
    );
  }
  test(
    'the writer checks dispatch again after opening an HTTPS connection',
    _checkBeforeUpload,
  );
  test(
    'a redirect cannot send an approved payload to any other address',
    _refuseRedirect,
  );
  test(
    'revoking consent aborts a receiving HTTPS response and preserves pending work',
    () => _cancelHttpResponse(ModelServiceProtocol.gemini),
  );
  test(
    'Azure sends only the reviewed characters and persists the original language pair after revocation',
    () => _cancelHttpResponse(ModelServiceProtocol.azureTranslator),
  );
  test(
    'a confirmed selection uses real loopback TLS and can be read back offline',
    _confirmedTls,
  );
  test(
    'an untrusted loopback TLS certificate receives no request',
    _untrustedTls,
  );
  test(
    'an HTTP redirect over TLS cannot reach a second origin',
    _redirectOverTls,
  );
  test(
    'revoking consent closes the TLS connection and leaves only pending work',
    _revokeTlsResponse,
  );
}

Future<void> _sendReviewedJson(ModelServiceProtocol protocol) async {
  final f = await _Fixture.start(protocol: protocol);
  await f.grant(ModelScene.translation);
  final endpoint = Uri.https('models.example', switch (protocol) {
    ModelServiceProtocol.openAiCompatible => '/v1/chat/completions',
    ModelServiceProtocol.messages => '/v1/messages',
    ModelServiceProtocol.gemini => '/v1/models/fixture-model:generateContent',
    _ => throw ArgumentError.value(protocol),
  });
  final http = ModelHttpFixture(
    endpoint,
    (_) => _jsonReply('合成夹具译文', protocol: protocol),
  );
  var secretsOpened = 0;
  final selection = await f.open(
    _withTransport(f, http, onDecrypt: () => secretsOpened++),
  );
  final draft = await selection.preview('英语', CancellationToken());
  expect(draft.sendsToService && selection.canExecute, isTrue);
  expect(secretsOpened, 0);
  expect(http.opened, isEmpty);
  final trace = <Map<String, Object?>>[];
  final result = await traceRequests(
    trace,
    () => selection.execute(draft, CancellationToken()),
  );
  expect(result.result.text, '合成夹具译文');
  expect(result.tokens, (input: 31, output: 7));
  expect(secretsOpened, 1);
  expect(http.opened, [endpoint]);
  final call = http.sent.single;
  expect(call.followsRedirects, isFalse);
  expect(
    {
      for (final key in [
        'authorization',
        'x-api-key',
        'x-goog-api-key',
        'anthropic-version',
      ])
        if (call.headers.containsKey(key)) key: call.headers[key],
    },
    switch (protocol) {
      ModelServiceProtocol.openAiCompatible => {
        'authorization': 'Bearer $fixtureModelSecret',
      },
      ModelServiceProtocol.messages => {
        'x-api-key': fixtureModelSecret,
        'anthropic-version': '2023-06-01',
      },
      ModelServiceProtocol.gemini => {'x-goog-api-key': fixtureModelSecret},
      _ => throw ArgumentError.value(protocol),
    },
  );
  expect(call.bytes, utf8.encode(draft.request.jsonBody));
  expect(trace, isEmpty);
  final saved = await selection.preview('英语', CancellationToken());
  expect(saved.usage.requests, 1);
  expect(
    (await selection.execute(saved, CancellationToken())).result.text,
    result.result.text,
  );
  expect(http.sent, hasLength(1));
  expect(secretsOpened, 1);
}

Future<void> _checkBeforeUpload() async {
  final f = await _Fixture.start();
  await f.grant(ModelScene.translation);
  var canUseNetwork = true;
  final http = ModelHttpFixture(
    OpenAiChatRequest.endpointFor(f.profile.endpoint),
    (_) => _jsonReply('不应发送的请求'),
    connected: () async => canUseNetwork = false,
  );
  final selection = await f.open(_withTransport(f, http));
  final draft = await selection.preview('英语', CancellationToken());
  await expectLater(
    selection.execute(
      draft,
      CancellationToken(),
      canDispatch: () async => canUseNetwork,
    ),
    throwsFormatException,
  );
  expect(http.opened, hasLength(1));
  expect(http.writtenBytes, 0);
  expect(http.sent, isEmpty);
  expect(http.aborted, 1);
}

Future<void> _refuseRedirect() async {
  final f = await _Fixture.start();
  await f.grant(ModelScene.translation);
  final endpoint = OpenAiChatRequest.endpointFor(f.profile.endpoint);
  final http = ModelHttpFixture(
    endpoint,
    (_) => (
      status: 307,
      headers: {'location': 'https://unapproved.example/other'},
      body: Stream.value(utf8.encode('synthetic remote detail')),
    ),
  );
  final selection = await f.open(_withTransport(f, http));
  final draft = await selection.preview('英语', CancellationToken());
  await expectLater(
    selection.execute(draft, CancellationToken()),
    throwsA(
      isA<FormatException>().having(
        (error) => error.message,
        'message',
        contains('重定向'),
      ),
    ),
  );
  expect(http.opened, [endpoint]);
  expect(http.sent.single.followsRedirects, isFalse);
  expect(http.aborted, 1);
  expect(
    await f.taskValues(),
    everyElement(isNot(contains('synthetic remote detail'))),
  );
}

Future<void> _cancelHttpResponse(ModelServiceProtocol protocol) async {
  final online = protocol == ModelServiceProtocol.azureTranslator;
  final scene = online ? ModelScene.onlineTranslation : ModelScene.translation;
  final f = await _Fixture.start(
    protocol: protocol,
    region: online ? 'EastUS2' : null,
  );
  final consent = await f.grant(scene);
  final listening = Completer<void>();
  final cancelled = Completer<void>();
  final body = StreamController<List<int>>(
    onListen: listening.complete,
    onCancel: cancelled.complete,
  );
  final http = ModelHttpFixture(
    online
        ? Uri.parse(
            'https://models.example/v1/translate?api-version=3.0&from=zh-Hans&to=en',
          )
        : Uri.https(
            'models.example',
            '/v1/models/fixture-model:generateContent',
          ),
    (_) => (
      status: 200,
      headers: {'content-type': 'application/json'},
      body: body.stream,
    ),
  );
  final selection = await f.open(_withTransport(f, http), scene: scene);
  final target = online ? 'en' : '英语';
  final source = online ? 'ZH-hans' : null;
  final draft = await selection.preview(
    target,
    CancellationToken(),
    sourceLanguage: source,
  );
  expect(http.opened, isEmpty);
  try {
    final pending = expectLater(
      selection.execute(draft, CancellationToken()),
      throwsA(isA<RequestCancelled>()),
    );
    await listening.future.timeout(const Duration(seconds: 5));
    body.add(utf8.encode(online ? '[{"translations":[' : '{"candidates":['));
    await f.policy.setConsent(consent, false);
    await pending;
    await cancelled.future.timeout(const Duration(seconds: 5));
    expect(http.aborted, 1);
    expect(http.sent, hasLength(1));
    if (online) {
      final sent = http.sent.single;
      expect(sent.headers['ocp-apim-subscription-region'], 'eastus2');
      expect(sent.headers['ocp-apim-subscription-key'], fixtureModelSecret);
      expect(sent.headers[HttpHeaders.authorizationHeader], isNull);
      expect(utf8.decode(sent.bytes), draft.request.jsonBody);
      expect(jsonDecode(draft.request.jsonBody), [
        {'Text': _Fixture.quote},
      ]);
    }
  } finally {
    if (listening.isCompleted) await body.close();
  }
  await f.grant(scene);
  final reopened = await f.open(_withTransport(f, http), scene: scene);
  final saved = await reopened.preview(
    target,
    CancellationToken(),
    sourceLanguage: source,
  );
  expect(saved.state, BookConfiguredRequestState.pending);
  expect(saved.request.jsonBody, draft.request.jsonBody);
  expect(saved.usage.requests, 1);
  if (online) {
    expect(saved.usage.characters, _Fixture.quote.length);
    expect(saved.sourceLanguage, 'zh-Hans');
    final detected = await reopened.preview('en', CancellationToken());
    expect(detected.state, BookConfiguredRequestState.newRequest);
    expect(
      detected.request.endpoint.queryParameters.containsKey('from'),
      isFalse,
    );
  }
}

ModelFixtureResponse _jsonReply(
  String text, {
  ModelServiceProtocol protocol = ModelServiceProtocol.openAiCompatible,
}) => (
  status: 200,
  headers: {'content-type': 'application/json; charset=utf-8'},
  body: Stream.value(utf8.encode(bookTextReplyFixture(protocol, text))),
);

Future<void> _confirmedTls() async {
  final f = await _Fixture.start();
  await f.grant(ModelScene.translation);
  final endpoint = OpenAiChatRequest.endpointFor(f.profile.endpoint);
  final bodies = <String>[];
  const translation = 'The fixture fleet is in sight.';
  final tls = await ModelTlsFixture.bind(endpoint, (request) async {
    expect(request.method, 'POST');
    expect(request.requestedUri, endpoint);
    expect(
      request.headers.value(HttpHeaders.authorizationHeader),
      'Bearer $fixtureModelSecret',
    );
    bodies.add(await utf8.decoder.bind(request).join());
    request.response.headers.contentType = ContentType.json;
    request.response.write(chatCompletionFixture(translation));
    await request.response.close();
  });
  addTearDown(tls.close);
  final selection = await f.open(_withMediaClient(f, tls.client()));
  final draft = await selection.preview('英语', CancellationToken());
  expect(tls.attempts, isEmpty);
  final trace = <Map<String, Object?>>[];
  final reply = await traceRequests(
    trace,
    () => selection.execute(draft, CancellationToken()),
  );
  expect(reply.result.text, translation);
  expect(trace, isEmpty);
  expect(bodies, [draft.request.jsonBody]);
  expect(bodies.single, isNot(contains(_Fixture.passage)));
  final saved = await selection.preview('英语', CancellationToken());
  expect(saved.state, BookConfiguredRequestState.saved);
  expect(saved.usage.requests, 1);
  expect(
    (await selection.execute(saved, CancellationToken())).result.text,
    translation,
  );
  expect(tls.attempts, [endpoint]);
  expect(bodies, hasLength(1));
  expect(tls.listenerErrors, isEmpty);
}

Future<void> _untrustedTls() async {
  final f = await _Fixture.start();
  await f.grant(ModelScene.translation);
  final endpoint = OpenAiChatRequest.endpointFor(f.profile.endpoint);
  var received = 0;
  final tls = await ModelTlsFixture.bind(endpoint, (request) async {
    received++;
    await request.response.close();
  }, trustFixture: false);
  addTearDown(tls.close);
  final selection = await f.open(_withMediaClient(f, tls.client()));
  final draft = await selection.preview('英语', CancellationToken());
  await expectLater(
    selection.execute(draft, CancellationToken()),
    throwsA(
      isA<FormatException>().having(
        (error) => error.message,
        'message',
        contains('HTTPS'),
      ),
    ),
  );
  expect(tls.attempts, [endpoint]);
  expect(received, 0);
}

Future<void> _redirectOverTls() async {
  final f = await _Fixture.start();
  await f.grant(ModelScene.translation);
  final endpoint = OpenAiChatRequest.endpointFor(f.profile.endpoint);
  final bodies = <String>[];
  final tls = await ModelTlsFixture.bind(endpoint, (request) async {
    bodies.add(await utf8.decoder.bind(request).join());
    request.response.statusCode = HttpStatus.temporaryRedirect;
    request.response.headers.set(
      HttpHeaders.locationHeader,
      'https://unapproved.example/other',
    );
    await request.response.close();
  });
  addTearDown(tls.close);
  final selection = await f.open(_withMediaClient(f, tls.client()));
  final draft = await selection.preview('英语', CancellationToken());
  await expectLater(
    selection.execute(draft, CancellationToken()),
    throwsA(
      isA<FormatException>().having(
        (error) => error.message,
        'message',
        contains('重定向'),
      ),
    ),
  );
  expect(tls.attempts, [endpoint]);
  expect(bodies, [draft.request.jsonBody]);
}

Future<void> _revokeTlsResponse() async {
  final f = await _Fixture.start();
  final consent = await f.grant(ModelScene.translation);
  final endpoint = OpenAiChatRequest.endpointFor(f.profile.endpoint);
  final started = Completer<void>();
  final disconnected = Completer<void>();
  final allowLateReply = Completer<void>();
  final ended = Completer<void>();
  final fullReply = utf8.encode(chatCompletionFixture('合成迟到译文'));
  final tls = await ModelTlsFixture.bind(endpoint, (request) async {
    await request.drain<void>();
    final socket = await request.response.detachSocket(writeHeaders: false);
    try {
      socket.listen(
        (_) {},
        onDone: disconnected.complete,
        onError: (Object _) => disconnected.complete(),
        cancelOnError: true,
      );
      socket.write(
        'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n'
        'Content-Length: ${fullReply.length}\r\n\r\n',
      );
      socket.add(fullReply.sublist(0, 10));
      await socket.flush();
      started.complete();
      await allowLateReply.future;
      socket.add(fullReply.sublist(10));
      await socket.flush();
    } on IOException {
      if (!disconnected.isCompleted) rethrow;
    } finally {
      socket.destroy();
      ended.complete();
    }
  });
  addTearDown(tls.close);
  final assistant = _withMediaClient(f, tls.client());
  final selection = await f.open(assistant);
  final draft = await selection.preview('英语', CancellationToken());
  try {
    final pending = expectLater(
      selection.execute(draft, CancellationToken()),
      throwsA(isA<RequestCancelled>()),
    );
    await started.future.timeout(const Duration(seconds: 5));
    await f.policy.setConsent(consent, false);
    await pending.timeout(const Duration(seconds: 5));
    await disconnected.future.timeout(const Duration(seconds: 5));
  } finally {
    allowLateReply.complete();
  }
  await ended.future.timeout(const Duration(seconds: 5));
  expect(tls.attempts, [endpoint]);
  await f.grant(ModelScene.translation);
  final reopened = await f.open(assistant);
  final saved = await reopened.preview('英语', CancellationToken());
  expect(saved.state, BookConfiguredRequestState.pending);
  expect(saved.request.jsonBody, draft.request.jsonBody);
  expect(saved.request.endpoint, draft.request.endpoint);
  expect(saved.usage.requests, 1);
  expect(await f.taskValues(), everyElement(isNot(contains('合成迟到译文'))));
}

BookConfiguredAssistant _withTransport(
  _Fixture fixture,
  ModelHttpFixture http, {
  void Function()? onDecrypt,
}) => _withMediaClient(
  fixture,
  http.run(MediaHttpClient.new),
  onDecrypt: onDecrypt,
);

BookConfiguredAssistant _withMediaClient(
  _Fixture fixture,
  MediaHttpClient http, {
  void Function()? onDecrypt,
}) {
  final keys = ModelServiceStore(
    fixture.db,
    authorize: () {},
    transform: (bytes, {required seal}) async {
      if (!seal) onDecrypt?.call();
      return Uint8List.fromList(bytes);
    },
  );
  final transport = BookModelTransport(keys, http);
  addTearDown(transport.close);
  return BookConfiguredAssistant(transport: transport);
}

void _wireFormat() {
  final endpoint = Uri.parse('https://models.example:8443/gateway/v1/');
  final request = OpenAiChatRequest(
    address: endpoint,
    model: 'fake',
    prompt: '正文🙂',
  );
  expect(
    request.endpoint,
    Uri.parse('https://models.example:8443/gateway/v1/chat/completions'),
  );
  final body = jsonDecode(request.jsonBody) as Map;
  expect(
    body.keys,
    unorderedEquals(['model', 'messages', 'stream', 'max_completion_tokens']),
  );
  expect(body['stream'], isFalse);
  expect(
    body['max_completion_tokens'],
    BookTextModelRequest.selectionTokenLimit,
  );
  expect((body['messages'] as List).last, {'role': 'user', 'content': '正文🙂'});
  expect(request.byteLength, utf8.encode(request.jsonBody).length);
  expect(request.characters, request.jsonBody.length);
  final same = OpenAiChatRequest(
    address: request.endpoint,
    model: 'fake',
    prompt: '正文🙂',
  );
  expect(same.endpoint, request.endpoint);
  expect(
    () => OpenAiChatRequest(
      address: endpoint.replace(query: 'key=hidden'),
      model: 'fake',
      prompt: 'x',
    ),
    throwsFormatException,
  );
  expect(
    () => OpenAiChatRequest(
      address: endpoint,
      model: 'fake',
      prompt: '🙂' * 17000,
    ),
    throwsFormatException,
  );
  expect(readOpenAiChatCompletion(chatCompletionFixture('回答')), (
    content: '回答',
    tokens: (input: 31, output: 7),
  ));
  for (final reason in ['length', 'content_filter', 'tool_calls', 'unknown']) {
    expect(
      () => readOpenAiChatCompletion(
        chatCompletionFixture('部分输出', finishReason: reason),
      ),
      throwsFormatException,
    );
  }
  expect(() => readOpenAiChatCompletion('{broken'), throwsFormatException);
}

Future<void> _confirmedRequest() async {
  final fixture = await _Fixture.start();
  var calls = 0;
  late OpenAiChatRequest transmitted;
  final assistant = BookConfiguredAssistant(
    completeLocally: (request, id, token) async {
      calls++;
      transmitted = request;
      return chatCompletionFixture('The ship is in sight.');
    },
  );
  await fixture.grant(ModelScene.translation);
  final selection = await fixture.open(assistant);
  await selection.setLimits(
    const BookAssistantBudget(requests: 1, characters: 1500),
    CancellationToken(),
  );
  final draft = await selection.preview('英语', CancellationToken());
  expect(draft.state, BookConfiguredRequestState.newRequest);
  expect(draft.usage.requests, 0);
  expect(draft.withinBudget, isTrue);
  expect(draft.request.jsonBody, contains(_Fixture.quote));
  expect(draft.request.jsonBody, isNot(contains(_Fixture.passage)));
  expect(draft.request.jsonBody, isNot(contains(fixtureModelSecret)));
  expect(calls, 0);

  final reply = await selection.execute(draft, CancellationToken());
  expect(identical(transmitted, draft.request), isTrue);
  expect(reply.result.text, 'The ship is in sight.');
  expect(reply.result.citation, isNull);
  expect(reply.tokens, (input: 31, output: 7));
  final reopened = await fixture.open(assistant);
  final saved = await reopened.preview('英语', CancellationToken());
  expect(saved.state, BookConfiguredRequestState.saved);
  expect(saved.requests, 0);
  expect(saved.usage.requests, 1);
  expect(saved.usage.characters, draft.request.characters);
  expect(
    (await reopened.execute(saved, CancellationToken())).tokens,
    reply.tokens,
  );
  final separate = await reopened.preview('法语', CancellationToken());
  expect(separate.withinBudget, isFalse);
  await expectLater(
    reopened.execute(separate, CancellationToken()),
    throwsFormatException,
  );
  expect(calls, 1);
}

Future<void> _scopeChanges() async {
  final fixture = await _Fixture.start();
  final guardian = await fixture.guard.prepareCredentials(
    'guardian-test-password',
  );
  await fixture.guard.saveCredentials(guardian);
  var calls = 0;
  final assistant = BookConfiguredAssistant(
    completeLocally: (_, _, _) async {
      calls++;
      return chatCompletionFixture('从原文可知，读者已看到船队。');
    },
  );
  const scene = ModelScene.question;
  var plan = await fixture.authorization.inspect(scene);
  expect(plan.permission, ExternalSharingDecision.supervisionApprovalRequired);
  expect(
    () => assistant.open(fixture.authorization, plan, (_) {}),
    throwsFormatException,
  );
  await fixture.guard.execute(
    SensitiveOperation.supervision,
    () => fixture.authorization.confirm(plan, supervised: true),
    password: 'guardian-test-password',
  );
  plan = await fixture.authorization.inspect(scene);
  expect(plan.permission, ExternalSharingDecision.consentRequired);
  await fixture.authorization.confirm(plan, supervised: false);
  final selection = await fixture.open(assistant, scene: scene);
  final draft = await selection.preview('看到了什么？', CancellationToken());
  fixture.visible = fixture.chapter.anchor(
    'p',
    _Fixture.passage.indexOf(_Fixture.quote),
    _Fixture.passage.indexOf(_Fixture.quote) + _Fixture.quote.length,
  );
  await expectLater(
    selection.execute(draft, CancellationToken()),
    throwsFormatException,
  );
  expect(calls, 0);
  fixture.visible = null;
  final answer = await selection.execute(draft, CancellationToken());
  expect(
    answer.result.citation!.start,
    _Fixture.passage.lastIndexOf(_Fixture.quote),
  );
  await fixture.guard.execute(
    SensitiveOperation.supervision,
    () => fixture.policy.setSupervisedApproval(plan.target!, false),
    password: 'guardian-test-password',
  );
  await expectLater(
    selection.preview('看到了什么？', CancellationToken()),
    throwsFormatException,
  );
  expect(calls, 1);
}

Future<void> _revokeWhileRunning() async {
  final fixture = await _Fixture.start();
  final target = await fixture.grant(ModelScene.translation);
  final entered = Completer<CancellationToken>();
  final response = Completer<String>();
  final assistant = BookConfiguredAssistant(
    completeLocally: (_, _, token) {
      entered.complete(token);
      return response.future;
    },
  );
  final selection = await fixture.open(assistant);
  final draft = await selection.preview('英语', CancellationToken());
  final execution = expectLater(
    selection.execute(draft, CancellationToken()),
    throwsA(isA<RequestCancelled>()),
  );
  final dispatched = await entered.future.timeout(const Duration(seconds: 8));
  await expectLater(
    selection.execute(draft, CancellationToken()),
    throwsFormatException,
  );
  await fixture.policy.setConsent(target, false);
  await execution;
  expect(dispatched.isCancelled, isTrue);
  response.complete(chatCompletionFixture('迟到模型答复'));
  await expectLater(
    selection.preview('英语', CancellationToken()),
    throwsFormatException,
  );
  await fixture.grant(ModelScene.translation);
  final current = await fixture.open(assistant);
  final pending = await current.preview('英语', CancellationToken());
  expect(pending.state, BookConfiguredRequestState.pending);
  expect(pending.usage.requests, 1);
  expect(await fixture.taskValues(), everyElement(isNot(contains('迟到模型答复'))));
}

Future<void> _resumeAfterReopen() async {
  final directory = await Directory.systemTemp.createTemp(
    'zero-configured-model-',
  );
  addTearDown(() => directory.delete(recursive: true));
  final file = File('${directory.path}${Platform.pathSeparator}library.sqlite');
  final first = await _Fixture.start(file: file);
  await first.grant(ModelScene.translation);
  await first.updateRules('首版翻译指令', 'first fleet');
  final seen = <(String, String)>[];
  final assistant = BookConfiguredAssistant(
    completeLocally: (request, id, _) async {
      seen.add((id, request.jsonBody));
      return chatCompletionFixture(
        'The fleet was seen.',
        finishReason: seen.length == 1 ? 'length' : 'stop',
      );
    },
  );
  final selection = await first.open(assistant);
  final draft = await selection.preview('英语', CancellationToken());
  await expectLater(
    selection.execute(draft, CancellationToken()),
    throwsFormatException,
  );
  expect(draft.request.jsonBody, contains('首版翻译指令'));
  expect(draft.request.jsonBody, contains('first fleet'));
  await first.updateRules('新版翻译指令', 'changed fleet');
  await first.close();

  final reopened = await _Fixture.start(file: file, existing: true);
  final resumed = await reopened.open(assistant);
  final pending = await resumed.preview('英语', CancellationToken());
  expect(pending.state, BookConfiguredRequestState.pending);
  expect(pending.usage.requests, 1);
  expect(pending.request.jsonBody, draft.request.jsonBody);
  expect(pending.request.endpoint, draft.request.endpoint);
  expect(
    (await resumed.execute(pending, CancellationToken())).result.text,
    'The fleet was seen.',
  );
  expect(seen, [seen.first, seen.first]);
  final next = await resumed.preview('英语', CancellationToken());
  expect(next.state, BookConfiguredRequestState.newRequest);
  expect(next.usage.requests, 2);
  expect(next.request.jsonBody, contains('新版翻译指令'));
  expect(next.request.jsonBody, contains('changed fleet'));
}

Future<void> _previewWithoutProvider() async {
  final fixture = await _Fixture.start();
  await fixture.grant(ModelScene.translation);
  final selection = await fixture.open(BookConfiguredAssistant());
  final draft = await selection.preview('英语', CancellationToken());
  expect(selection.canExecute, isFalse);
  await expectLater(
    selection.execute(draft, CancellationToken()),
    throwsFormatException,
  );
  expect(
    (await selection.preview('英语', CancellationToken())).usage.requests,
    0,
  );
  expect(await fixture.taskValues(), isEmpty);
}

Future<void> _bindingChanges() async {
  final fixture = await _Fixture.start();
  await fixture.grant(ModelScene.translation);
  var requests = 0;
  final assistant = BookConfiguredAssistant(
    completeLocally: (_, _, _) async {
      requests++;
      return chatCompletionFixture('完成');
    },
  );
  final selection = await fixture.open(assistant);
  final draft = await selection.preview('英语', CancellationToken());
  await fixture.selectService(ModelScene.translation, null);
  await fixture.selectService(ModelScene.translation, fixture.profile);
  await expectLater(
    selection.execute(draft, CancellationToken()),
    throwsFormatException,
  );
  expect(requests, 0);
  final refreshed = await fixture.open(assistant);
  final current = await refreshed.preview('英语', CancellationToken());
  expect(current.usage.requests, 0);
  await fixture.store.saveBook(fixture.book, favorite: true);
  await fixture.store.vault.create('configured-model-vault');
  await fixture.store.moveToVault(fixture.book);
  fixture.store.vault.lock();
  await expectLater(
    refreshed.execute(current, CancellationToken()),
    throwsFormatException,
  );
  expect(requests, 0);
}

Future<void> _cancelBeforeSave() async {
  final fixture = await _Fixture.start();
  await fixture.grant(ModelScene.translation);
  final saving = Completer<void>();
  final release = Completer<void>();
  final assistant = BookConfiguredAssistant(
    completeLocally: (_, _, _) async {
      fixture.sourceCheck = () async {
        if (!saving.isCompleted) saving.complete();
        await release.future;
      };
      return chatCompletionFixture('暂停时还未保存的答复');
    },
  );
  final selection = await fixture.open(assistant);
  final draft = await selection.preview('英语', CancellationToken());
  final token = CancellationToken();
  final execution = expectLater(
    selection.execute(draft, token),
    throwsA(isA<RequestCancelled>()),
  );
  await saving.future.timeout(const Duration(seconds: 8));
  token.cancel();
  release.complete();
  await execution;
  expect(
    await fixture.taskValues(),
    everyElement(isNot(contains('暂停时还未保存的答复'))),
  );
  fixture.sourceCheck = null;
  expect(
    (await selection.preview('英语', CancellationToken())).state,
    BookConfiguredRequestState.pending,
  );
}

final class _Fixture {
  _Fixture(this.db);

  static const quote = '看到船队🙂';
  static const passage = '第一次$quote，第二次$quote。';
  final AppDatabase db;
  final book = Book(
    'fixture',
    BookKind.text,
    '未发送书名',
    '',
    Uri.https('novel.example', '/one'),
  );
  final chapter = VersionChapter(
    baseId: 'novel-base',
    chapterId: 'chapter-1',
    revision: 'source',
    displayPolicyVersion: 'default',
    paragraphs: const [VersionParagraph('p', passage)],
  );
  late final guard = SupervisionController(db, hasher: TestCredentialHasher());
  late final policy = ExternalSharingPolicy(guard);
  late final store = BookStore(db);
  late final services = fixtureModelStore(db);
  late final bindings = ModelSceneBindings(services);
  late final ModelService profile;
  late final VersionAnchor selection = chapter.anchor(
    'p',
    passage.lastIndexOf(quote),
    passage.lastIndexOf(quote) + quote.length,
  );
  VersionAnchor? visible;
  Future<void> Function()? sourceCheck;
  bool _closed = false;

  late final authorization = BookModelAuthorization(
    defaults: bindings,
    policy: policy,
    store: store,
    book: book,
    selection: selection,
    checkScope: () {},
    validateSource: () async {
      await sourceCheck?.call();
      return visible ?? selection;
    },
  );

  static Future<_Fixture> start({
    File? file,
    bool existing = false,
    ModelServiceProtocol protocol = ModelServiceProtocol.openAiCompatible,
    String? region,
  }) async {
    final fixture = _Fixture(
      file == null ? AppDatabase.memory() : AppDatabase(file),
    );
    addTearDown(fixture.close);
    await fixture.policy.load();
    if (existing) {
      fixture.profile = (await fixture.services.list()).single;
    } else {
      fixture.profile = await saveFixtureModel(
        fixture.services,
        label: '配置夹具',
        endpoint: Uri.https('models.example', '/v1'),
        protocol: protocol,
        region: region,
      );
      for (final scene in [
        ModelScene.translation,
        ModelScene.question,
        ModelScene.onlineTranslation,
      ].where((scene) => scene.supports(protocol))) {
        await fixture.selectService(scene, fixture.profile);
      }
    }
    return fixture;
  }

  Future<void> selectService(ModelScene scene, ModelService? service) async =>
      bindings.assign(
        scene: scene,
        previous: await bindings.load(() {}),
        mode: service == null
            ? ModelBindingMode.local
            : ModelBindingMode.service,
        service: service,
        check: () {},
      );

  Future<ExternalSharingTarget> grant(ModelScene scene) async {
    final checked = await authorization.inspect(scene);
    await authorization.confirm(checked, supervised: false);
    return checked.target!;
  }

  Future<BookConfiguredSelection> open(
    BookConfiguredAssistant assistant, {
    ModelScene scene = ModelScene.translation,
  }) async =>
      assistant.open(authorization, await authorization.inspect(scene), (_) {});

  Future<void> updateRules(String instructions, String term) async {
    const purpose = BookAssistantPurpose.translation;
    final templates = BookPromptTemplates.forBook(store, book);
    await templates.save(
      template: BookPromptTemplate(
        purpose: purpose,
        name: instructions,
        placement: BookPromptPlacement.append,
        instructions: instructions,
      ),
      previous: await templates.load(purpose, () {}),
      check: () {},
    );
    final terms = BookTranslationGlossary(store);
    await terms.save(
      book: book,
      previous: await terms.load(book, () {}),
      terms: [
        BookGlossaryTerm(source: '船队', language: '英语', translation: term),
      ],
      check: () {},
    );
  }

  Future<List<String>> taskValues() async => (await db.rows(
    'SELECT value FROM app_meta WHERE key GLOB ?',
    ['books_assistant:${book.id}:*'],
  )).map((row) => row['value'] as String).toList();

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await policy.close();
    store.vault.dispose();
    await guard.close();
    await db.close();
  }
}
