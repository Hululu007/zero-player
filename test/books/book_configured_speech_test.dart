import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/core/network/request_trace.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/application/book_configured_speech.dart';
import 'package:zero_player/features/books/application/book_model_authorization.dart';
import 'package:zero_player/features/books/application/book_model_transport.dart';
import 'package:zero_player/features/books/application/book_speech_request.dart';
import 'package:zero_player/features/books/application/reader_local_speech.dart';
import 'package:zero_player/features/books/application/reader_offline_speech.dart';
import 'package:zero_player/features/books/data/book_assistant_usage_store.dart';
import 'package:zero_player/features/books/data/book_store.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_assistant.dart';
import 'package:zero_player/features/books/domain/book_text_version.dart';
import 'package:zero_player/features/settings/data/model_scene_bindings.dart';
import 'package:zero_player/features/settings/data/model_service_store.dart';
import 'package:zero_player/features/supervision/application/external_sharing_policy.dart';
import 'package:zero_player/features/supervision/application/supervision_controller.dart';
import 'package:zero_player/features/supervision/domain/supervision_rules.dart';

import '../../test_support/local_voice_fixture.dart';
import '../../test_support/model_http_fixture.dart';
import '../../test_support/model_service_fixture.dart';
import '../../test_support/supervision_fixture.dart';

const _line = '海面平静🙂。';
const _closing = '双桅船靠岸。';
const _selected = '$_line $_line $_closing';
const _defaultVoice = (id: 'alloy', custom: false);
final _endpoint = Uri.https('speech-fixture.example:8443', '/compat/v1/');

void main() {
  test(
    'reviewed speech payload and chunked PCM use the bounded protocol',
    _format,
  );
  test(
    'grapheme boundaries are retained when a long sentence becomes short clips',
    _graphemes,
  );
  test(
    'a spoken window stops at the planned clip and resumes at its UTF-16 end',
    () {
      const first = '先说🙂。';
      const second = '再读👩🏽‍🚀。';
      const third = '补读末句。';
      const title = '章名\n\n';
      const body = '$title$first$second$third';
      final end = ConfiguredSpeechSelection.windowEnd(
        body,
        title.length,
        maxParts: 2,
        chunkLength: 24,
      );
      expect(body.substring(title.length, end), '$first$second');
      expect(body.substring(end), third);
      expect(
        ConfiguredSpeechSelection.windowEnd(
          body,
          end,
          maxParts: 2,
          chunkLength: 24,
        ),
        body.length,
      );
    },
  );
  test(
    'approved speech reuses cache after restart and changes voice identity',
    _replay,
  );
  test(
    'speech uses the same per-service budget and guards stale preview estimates',
    _budgetAndClear,
  );
  test(
    'revocation cancels a partial speech stream and publishes no audio',
    _receiving,
  );
  test(
    'Azure Speech writes checked SSML and discards a WAV stream after revocation',
    _receivingAzure,
  );
  test(
    'partial playback cannot publish cache after a revocation during save validation',
    _saving,
  );
  test(
    'private scope and supervision gate model synthesis and cache replay',
    _permissions,
  );
  test(
    'one approved request is shared even when there is no space for the cache',
    _noSpace,
  );
  test(
    'metered speech reuses a verified rendition cache and stops when it changes',
    _alignedOnMetered,
  );
}

Future<void> _alignedOnMetered() async {
  final fixture = await _Fixture.start();
  await fixture.consent();
  var metered = true;
  var checks = 0;
  var calls = 0;
  var version = 'edition-1';
  final assistant = BookConfiguredSpeech(
    fixture.cache,
    synthesize: (_, _, token) {
      token.check();
      calls++;
      return Stream.value(sampleSpeechPcm());
    },
  );
  Future<ConfiguredSpeechSelection> open() async {
    final expected = version;
    final authorization = BookModelAuthorization.alignedSpeech(
      defaults: fixture.defaults,
      policy: fixture.policy,
      store: fixture.store,
      book: fixture.book,
      speechText: (text: _line, displayVersion: expected),
      checkScope: () {},
      validateSource: () async {
        if (expected != version) {
          throw const FormatException('Rendition has changed');
        }
      },
    );
    await expectLater(
      authorization.inspect(ModelScene.translation),
      throwsFormatException,
    );
    return assistant.open(
      authorization,
      await authorization.inspect(ModelScene.speech),
      (_) {},
      canDispatch: () async {
        checks++;
        return !metered;
      },
    );
  }

  final selection = await open();
  final preview = await _preview(selection);
  final playback = await fixture.play(selection, preview);
  await expectLater(
    playback.prepare(_line, CancellationToken()),
    throwsFormatException,
  );
  expect(calls, 0);
  expect((await _preview(selection)).usage.requests, 0);
  metered = false;
  await playback.prepare(_line, CancellationToken());
  expect(calls, 1);
  await playback.close();

  metered = true;
  final priorChecks = checks;
  final cached = await _preview(selection);
  expect(cached.newRequests, 0);
  final replay = await fixture.play(selection, cached);
  await replay.prepare(_line, CancellationToken());
  expect(calls, 1);
  expect(checks, priorChecks);
  final revoked = Completer<void>();
  replay.lifetime.listen(revoked.complete);
  version = 'edition-2';
  await fixture.store.write('books_rendition_fixture', version);
  await revoked.future.timeout(const Duration(seconds: 5));
  expect(replay.allowed(), isFalse);
  await expectLater(
    replay.prepare(_line, CancellationToken()),
    throwsA(isA<RequestCancelled>()),
  );
  final updated = await open();
  expect((await _preview(updated)).newRequests, 1);
}

Future<void> _format() async {
  final request = OpenAiSpeechRequest(
    address: _endpoint,
    model: 'fixture',
    text: _line,
    voice: (id: 'voice_owned_1', custom: true),
    speed: 1.25,
    instructions: '清楚地朗读。',
  );
  expect(
    request.endpoint,
    Uri.https('speech-fixture.example:8443', '/compat/v1/audio/speech'),
  );
  expect(jsonDecode(request.body), {
    'model': 'fixture',
    'input': _line,
    'voice': {'id': 'voice_owned_1'},
    'speed': 1.25,
    'response_format': 'pcm',
    'stream_format': 'audio',
    'instructions': '清楚地朗读。',
  });
  expect(request.byteLength, utf8.encode(request.body).length);
  final complete = OpenAiSpeechRequest(
    address: request.endpoint,
    model: 'tts-1',
    text: _line,
    voice: _defaultVoice,
    speed: 1,
    instructions: '',
  );
  expect(complete.endpoint, request.endpoint);
  expect(
    (jsonDecode(complete.body) as Map).containsKey('instructions'),
    isFalse,
  );
  expect(
    () => OpenAiSpeechRequest(
      address: _endpoint,
      model: 'tts-1-hd',
      text: _line,
      voice: _defaultVoice,
      speed: 1,
      instructions: '旧服务不支持',
    ),
    throwsFormatException,
  );
  expect(
    () => OpenAiSpeechRequest(
      address: _endpoint.replace(query: 'key=private'),
      model: 'fixture',
      text: _line,
      voice: _defaultVoice,
      speed: 1,
      instructions: '',
    ),
    throwsFormatException,
  );

  final pcm = sampleSpeechPcm();
  final rendered = await request.readClip(
    Stream.fromIterable([
      Uint8List.sublistView(pcm, 0, 11),
      Uint8List.sublistView(pcm, 11),
    ]),
    CancellationToken(),
    () {},
  );
  expect(rendered.bytes, sampleSpeechWave(rate: 24000));
  expect(rendered.duration, const Duration(milliseconds: 700));
  for (final data in [
    Uint8List(0),
    Uint8List(3),
    Uint8List(ReaderSpeechClip.maxBytes),
  ]) {
    await expectLater(
      request.readClip(Stream.value(data), CancellationToken(), () {}),
      throwsFormatException,
    );
  }
}

void _graphemes() {
  const combined = '👩‍🔬';
  final text = '${'甲' * 78}$combined。e\u0301！';
  final ranges = readerSpeechRanges(
    text,
    0,
    text.length,
    maxChunkLength: ConfiguredSpeechSelection.maxChunkLength,
  );
  expect(ranges.map((range) => text.substring(range.start, range.end)), [
    '甲' * 78,
    '$combined。',
    'e\u0301！',
  ]);
}

Future<void> _replay() async {
  final root = await Directory.systemTemp.createTemp('configured-speech-');
  addTearDown(() => root.delete(recursive: true));
  final file = File('${root.path}/books.sqlite');
  final fixture = await _Fixture.start(file: file);
  await fixture.consent();
  final sent = <OpenAiSpeechRequest>[];
  final service = BookConfiguredSpeech(
    fixture.cache,
    synthesize: (request, _, token) {
      token.check();
      sent.add(request);
      return Stream.value(sampleSpeechPcm());
    },
  );
  final selection = await fixture.open(service);
  final draft = await _preview(selection);
  expect(draft.partCount, 3);
  expect(draft.newRequests, 2);
  expect(draft.cachedParts, 0);
  expect(draft.usage.requests, 0);
  expect(draft.requests.map((item) => jsonDecode(item.body)['input']), [
    _line,
    _closing,
  ]);
  expect(sent, isEmpty);
  expect(
    draft.requests.every(
      (request) => !request.body.contains(fixtureModelSecret),
    ),
    isTrue,
  );
  final playback = await fixture.play(selection, draft);
  await playback.prepare(_line, CancellationToken());
  await playback.prepare(_line, CancellationToken());
  expect(identical(sent.single, draft.requests.first), isTrue);
  await playback.prepare(_closing, CancellationToken());
  expect(sent, hasLength(2));
  await expectLater(
    playback.prepare('不在选区。', CancellationToken()),
    throwsFormatException,
  );
  await playback.close();
  await fixture.close();

  final reopened = await _Fixture.start(file: file, existing: true);
  final cached = await reopened.open(BookConfiguredSpeech(reopened.cache));
  final preserved = await _preview(cached);
  expect(preserved.newRequests, 0);
  expect(preserved.cachedParts, 3);
  expect(preserved.usage.requests, 2);
  expect(preserved.usage.characters, draft.characters);
  final replay = await reopened.play(cached, preserved);
  expect(
    (await replay.prepare(_line, CancellationToken())).bytes,
    sampleSpeechWave(rate: 24000),
  );
  expect(sent, hasLength(2));
  final different = await _preview(cached, speed: 1.2);
  expect(different.newRequests, 2);
  await expectLater(reopened.play(cached, different), throwsFormatException);
}

Future<void> _budgetAndClear() async {
  final fixture = await _Fixture.start();
  await fixture.consent();
  final usage = BookAssistantUsageStore(
    fixture.store,
    'model-${fixture.profile.id}',
    const BookAssistantBudget(),
  );
  await fixture.db.atomic(() => usage.reserve(12, limitMessage: 'fixture'));
  var calls = 0;
  final selection = await fixture.open(
    BookConfiguredSpeech(
      fixture.cache,
      synthesize: (_, _, _) {
        calls++;
        return Stream.value(sampleSpeechPcm());
      },
    ),
  );
  final initial = await _preview(selection);
  expect(initial.usage.requests, 1);
  await selection.setLimits(
    initial,
    const BookAssistantBudget(requests: 2, characters: 48000),
    CancellationToken(),
  );
  final denied = await _preview(selection);
  expect(denied.withinBudget, isFalse);
  await expectLater(fixture.play(selection, denied), throwsFormatException);
  expect(calls, 0);
  await selection.setLimits(
    denied,
    const BookAssistantBudget(requests: 3, characters: 48000),
    CancellationToken(),
  );
  final permitted = await fixture.play(selection, await _preview(selection));
  await permitted.prepare(_line, CancellationToken());
  await permitted.prepare(_closing, CancellationToken());
  final cached = await _preview(selection);
  expect(cached.newRequests, 0);
  expect(cached.usage.requests, 3);
  await fixture.cache.clearBook(fixture.book, () {});
  final stale = await fixture.play(selection, cached);
  await expectLater(
    stale.prepare(_line, CancellationToken()),
    throwsFormatException,
  );
  expect(calls, 2);
}

Future<void> _receiving() async {
  final fixture = await _Fixture.start();
  final target = await fixture.consent();
  final attached = Completer<void>();
  final detached = Completer<void>();
  final audio = StreamController<Uint8List>(
    onListen: attached.complete,
    onCancel: detached.complete,
  );
  addTearDown(audio.close);
  late CancellationToken sender;
  final assistant = BookConfiguredSpeech(
    fixture.cache,
    synthesize: (_, _, token) {
      sender = token;
      return audio.stream;
    },
  );
  final scope = await fixture.open(assistant);
  final run = await fixture.play(scope, await _preview(scope));
  final waiting = expectLater(
    run.prepare(_line, CancellationToken()),
    throwsA(isA<RequestCancelled>()),
  );
  await attached.future.timeout(const Duration(seconds: 5));
  audio.add(Uint8List.fromList([1, 2, 3, 4]));
  await Future<void>.delayed(Duration.zero);
  await fixture.policy.setConsent(target, false);
  await waiting;
  await detached.future.timeout(const Duration(seconds: 5));
  expect(sender.isCancelled, isTrue);
  expect(run.lifetime.isCancelled, isTrue);
  expect(await fixture.records(), isEmpty);
  await fixture.consent();
  final fresh = await _preview(await fixture.open(assistant));
  expect(fresh.newRequests, 2);
  expect(fresh.usage.requests, 1);
}

Future<void> _receivingAzure() async {
  final fixture = await _Fixture.start(
    protocol: ModelServiceProtocol.azureSpeech,
  );
  final target = await fixture.consent();
  final attached = Completer<void>();
  final detached = Completer<void>();
  final audio = StreamController<List<int>>(
    onListen: attached.complete,
    onCancel: detached.complete,
  );
  final http = ModelHttpFixture(
    _endpoint,
    (_) => (
      status: HttpStatus.ok,
      headers: {HttpHeaders.contentTypeHeader: 'audio/wav'},
      body: audio.stream,
    ),
  );
  var decrypted = 0;
  final keys = ModelServiceStore(
    fixture.db,
    authorize: () {},
    transform: (bytes, {required seal}) async {
      if (!seal) decrypted++;
      return Uint8List.fromList(bytes);
    },
  );
  final trace = <Map<String, Object?>>[];
  final transport = BookModelTransport(keys, http.run(MediaHttpClient.new));
  addTearDown(transport.close);
  final assistant = BookConfiguredSpeech(fixture.cache, transport: transport);
  final scope = await fixture.open(assistant);
  final preview = await scope.preview(
    voice: (id: scope.defaultVoiceId, custom: false),
    speed: 1,
    instructions: '',
    token: CancellationToken(),
  );
  expect(preview.newRequests, 2);
  expect(http.opened, isEmpty);
  expect(decrypted, 0);
  final play = await fixture.play(scope, preview);
  try {
    final pending = expectLater(
      traceRequests(trace, () => play.prepare(_line, CancellationToken())),
      throwsA(isA<RequestCancelled>()),
    );
    await attached.future.timeout(const Duration(seconds: 5));
    final sent = http.sent.single;
    expect(utf8.decode(sent.bytes), preview.requests.first.body);
    expect(sent.headers['ocp-apim-subscription-key'], fixtureModelSecret);
    expect(sent.headers[HttpHeaders.authorizationHeader], isNull);
    expect(sent.headers[HttpHeaders.contentTypeHeader], 'application/ssml+xml');
    expect(
      sent.headers['x-microsoft-outputformat'],
      'riff-24khz-16bit-mono-pcm',
    );
    expect(sent.followsRedirects, isFalse);
    expect(decrypted, 1);
    audio.add(sampleSpeechWave(rate: 24000).sublist(0, 45));
    await Future<void>.delayed(Duration.zero);
    await fixture.policy.setConsent(target, false);
    await pending;
    await detached.future.timeout(const Duration(seconds: 5));
    expect(http.aborted, 1);
    expect(await fixture.records(), isEmpty);
    expect(trace, isEmpty);
  } finally {
    if (attached.isCompleted) await audio.close();
  }
}

Future<void> _saving() async {
  final fixture = await _Fixture.start();
  await fixture.consent();
  final entered = Completer<void>();
  final release = Completer<void>();
  var reads = 0;
  final service = BookConfiguredSpeech(
    fixture.cache,
    synthesize: (_, _, _) {
      fixture.revalidate = () async {
        if (++reads == 2) {
          entered.complete();
          await release.future;
        }
        return fixture.anchor;
      };
      return Stream.value(sampleSpeechPcm());
    },
  );
  final scope = await fixture.open(service);
  final playback = await fixture.play(scope, await _preview(scope));
  final waiting = expectLater(
    playback.prepare(_line, CancellationToken()),
    throwsA(isA<RequestCancelled>()),
  );
  await entered.future.timeout(const Duration(seconds: 5));
  playback.lifetime.cancel();
  release.complete();
  await waiting;
  expect(await fixture.records(), isEmpty);
}

Future<void> _permissions() async {
  final fixture = await _Fixture.start();
  final guard = fixture.guard;
  await guard.saveCredentials(
    await guard.prepareCredentials('speech-guardian-fixture'),
  );
  final assistant = BookConfiguredSpeech(
    fixture.cache,
    synthesize: (_, _, _) => Stream.value(sampleSpeechPcm()),
  );
  var plan = await fixture.authorization.inspect(ModelScene.speech);
  expect(plan.permission, ExternalSharingDecision.supervisionApprovalRequired);
  expect(assistant.supports(plan), isFalse);
  await guard.execute(
    SensitiveOperation.supervision,
    () => fixture.authorization.confirm(plan, supervised: true),
    password: 'speech-guardian-fixture',
  );
  plan = await fixture.authorization.inspect(ModelScene.speech);
  expect(plan.permission, ExternalSharingDecision.consentRequired);
  await fixture.authorization.confirm(plan, supervised: false);
  final scope = await fixture.open(assistant);
  final playback = await fixture.play(scope, await _preview(scope));
  await playback.prepare(_line, CancellationToken());
  await fixture.store.saveBook(fixture.book, favorite: true);
  await fixture.store.vault.create('speech-library-fixture');
  await fixture.store.moveToVault(fixture.book);
  fixture.store.vault.lock();
  expect(playback.allowed(), isFalse);
  expect(await fixture.records(), isEmpty);
  await expectLater(
    playback.prepare(_line, CancellationToken()),
    throwsA(isA<RequestCancelled>()),
  );
  expect(
    (await fixture.authorization.inspect(ModelScene.speech)).permission,
    ExternalSharingDecision.privateBookLocked,
  );
}

Future<void> _noSpace() async {
  final fixture = await _Fixture.start(capacity: 0);
  await fixture.consent();
  final entered = Completer<void>();
  final audio = StreamController<Uint8List>(onListen: entered.complete);
  addTearDown(audio.close);
  var calls = 0;
  final scope = await fixture.open(
    BookConfiguredSpeech(
      fixture.cache,
      synthesize: (_, _, _) {
        calls++;
        return audio.stream;
      },
    ),
  );
  final playback = await fixture.play(scope, await _preview(scope));
  final first = playback.prepare(_line, CancellationToken());
  await entered.future.timeout(const Duration(seconds: 5));
  final second = playback.prepare(_line, CancellationToken());
  audio.add(sampleSpeechPcm());
  await audio.close();
  expect((await first).duration, (await second).duration);
  await playback.prepare(_line, CancellationToken());
  expect(calls, 1);
  expect(await fixture.records(), isEmpty);
  expect((await _preview(scope)).newRequests, 2);
}

Future<ConfiguredSpeechPreview> _preview(
  ConfiguredSpeechSelection selection, {
  double speed = 1,
}) => selection.preview(
  voice: _defaultVoice,
  speed: speed,
  instructions: '',
  token: CancellationToken(),
);

final class _Fixture {
  _Fixture(this.db, this.capacity);
  final AppDatabase db;
  final int capacity;
  final book = Book(
    'speech-source',
    BookKind.text,
    '语音样书',
    '',
    Uri.https('novel-fixture.example', '/1'),
  );
  final anchor = VersionChapter(
    baseId: 'base',
    chapterId: 'chapter',
    revision: 'original',
    displayPolicyVersion: 'normal',
    paragraphs: const [VersionParagraph('p', '未选前文。$_selected 未选后文。')],
  ).anchor('p', '未选前文。'.length, '未选前文。$_selected'.length);
  late final store = BookStore(db);
  late final cache = ReaderSpeechCache(store, maxStoredBytes: capacity);
  late final guard = SupervisionController(db, hasher: TestCredentialHasher());
  late final policy = ExternalSharingPolicy(guard);
  late final services = fixtureModelStore(db);
  late final defaults = ModelSceneBindings(services);
  late final ModelService profile;
  Future<VersionAnchor> Function()? revalidate;
  bool _closed = false;
  late final authorization = BookModelAuthorization(
    defaults: defaults,
    policy: policy,
    store: store,
    book: book,
    selection: anchor,
    checkScope: () {},
    validateSource: () async => await revalidate?.call() ?? anchor,
  );

  static Future<_Fixture> start({
    File? file,
    bool existing = false,
    int capacity = 16 << 20,
    ModelServiceProtocol protocol = ModelServiceProtocol.openAiCompatible,
  }) async {
    final fixture = _Fixture(
      file == null ? AppDatabase.memory() : AppDatabase(file),
      capacity,
    );
    addTearDown(fixture.close);
    await fixture.guard.load();
    await fixture.policy.load();
    if (existing) {
      fixture.profile = (await fixture.services.list()).single;
    } else {
      fixture.profile = await saveFixtureModel(
        fixture.services,
        label: '语音夹具',
        endpoint: _endpoint,
        protocol: protocol,
        model: protocol == ModelServiceProtocol.azureSpeech
            ? 'zh-CN-XiaoxiaoNeural'
            : 'fixture-model',
      );
      await fixture.defaults.assign(
        scene: ModelScene.speech,
        previous: await fixture.defaults.load(() {}),
        mode: ModelBindingMode.service,
        service: fixture.profile,
        check: () {},
      );
    }
    return fixture;
  }

  Future<ExternalSharingTarget> consent() async {
    final plan = await authorization.inspect(ModelScene.speech);
    await authorization.confirm(plan, supervised: false);
    return plan.target!;
  }

  Future<ConfiguredSpeechSelection> open(
    BookConfiguredSpeech assistant,
  ) async => assistant.open(
    authorization,
    await authorization.inspect(ModelScene.speech),
    (_) {},
  );

  Future<ConfiguredSpeechPlayback> play(
    ConfiguredSpeechSelection scope,
    ConfiguredSpeechPreview preview,
  ) async {
    final lifetime = CancellationToken();
    final playback = await scope.start(preview, lifetime);
    addTearDown(playback.close);
    return playback;
  }

  Future<List<Map<String, Object?>>> records() =>
      db.rows("SELECT key FROM app_meta WHERE key GLOB 'books_speech_clip:*'");

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await policy.close();
    store.vault.dispose();
    await guard.close();
    await db.close();
  }
}
