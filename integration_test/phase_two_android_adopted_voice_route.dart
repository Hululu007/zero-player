part of 'phase_two_local_voice_test.dart';

const _androidSpeechOriginal = 'The lighthouse keeper watches the harbor.';
const _androidTranslationFirst = '灯塔旁的风停了😊。';
const _androidTranslationNext = '渡船在右岸靠泊。';
const _androidTranslation = '$_androidTranslationFirst$_androidTranslationNext';
const _androidReplacement = '船员点亮了信号灯。岸边等待着旅客。';
const _androidClipMillis = 7800;
final _androidFirstRange = TextRange(
  start: 0,
  end: _androidTranslationFirst.length,
);
final _androidNextRange = TextRange(
  start: _androidTranslationFirst.length,
  end: _androidTranslation.length,
);

Future<void> _androidAdoptedCache(WidgetTester tester) async {
  final cache = await getTemporaryDirectory();
  final root = await cache.createTemp('android-adopted-cache-');
  final control = await Directory(
    '${cache.path}/adopted-speech-control',
  ).create();
  final synthesized = <String>[];
  final services = await AppServices.create(
    dataDirectory: root,
    modelSpeechSynthesis: (request, _, token) async* {
      token.check();
      synthesized.add((jsonDecode(request.body) as Map)['input'] as String);
      yield sampleSpeechPcm(milliseconds: _androidClipMillis);
    },
  );
  final counting = PerformanceCounters.enabled;
  try {
    final (book, chapter) = await _configureNativeVoice(
      services,
      body: _androidSpeechOriginal,
    );
    await _adoptSpeechFixture(services, book, chapter, _androidTranslation);
    await _mountVoiceShelf(tester, services);
    PerformanceCounters.enabled = true;
    final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;
    await _openVoiceBook(tester, book);
    await _openAndroidAdoptedVoice(tester, _androidTranslation);
    final speech = services.readerSpeech;
    await _primeAndroidAdoptedCache(
      tester,
      services,
      book,
      chapter,
      synthesized,
    );
    await _replayAndroidAdoptedCache(tester, speech);
    await _leaveAndroidAdoptedReader(tester, speech);
    await _androidAdoptedFocus(tester, speech);
    expect(synthesized, _androidAdoptedRequests);

    await _startVoiceFromDetail(tester);
    await _openAndroidAdoptedVoice(tester, _androidTranslation);
    await _replayAndroidAdoptedCache(tester, speech);
    await _leaveAndroidAdoptedReader(tester, speech);
    await _replaceAndroidAdoptedInBackground(
      tester,
      speech,
      control,
      () => _adoptSpeechFixture(services, book, chapter, _androidReplacement),
    );

    await _startVoiceFromDetail(tester);
    await _openAndroidAdoptedVoice(tester, _androidReplacement);
    await _openBilingualVoiceRequest(tester, alternating: false);
    expect(find.text('2 段 · 已缓存 0 段'), findsOneWidget);
    expect(find.textContaining('本次最多新增 2 次'), findsOneWidget);
    expect(synthesized, _androidAdoptedRequests);
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, requests);
    expect(tester.takeException(), isNull);
    debugPrintSynchronously(
      'ZP_ADOPTED_CACHE_RESULT ${jsonEncode({
        'providerCalls': synthesized.length,
        'meteredSynthesisBlocked': true,
        'replayProviderCalls': 0,
        'networkRequests': 0,
        'first': [_androidFirstRange.start, _androidFirstRange.end],
        'next': [_androidNextRange.start, _androidNextRange.end],
        'replacementCacheHits': 0,
        'stableStopMillis': _androidClipMillis + 500,
      })}',
    );
  } finally {
    PerformanceCounters.enabled = counting;
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    await root.delete(recursive: true);
    await control.delete(recursive: true);
  }
}

const _androidAdoptedRequests = [
  _androidTranslationFirst,
  _androidTranslationNext,
  _androidSpeechOriginal,
];

ReaderViewport _androidAdoptedViewport(WidgetTester tester) =>
    tester.widget<ReaderViewport>(find.byType(ReaderViewport).hitTestable());

Future<void> _openAndroidAdoptedVoice(
  WidgetTester tester,
  String translated,
) async {
  await _openNativeAdoptedTranslations(tester);
  await _tapSpeechText(tester, '双语朗读');
  await _until(
    tester,
    () => find.text('开始朗读').hitTestable().evaluate().isNotEmpty,
  );
  expect(_androidAdoptedViewport(tester).text, translated);
}

Future<void> _primeAndroidAdoptedCache(
  WidgetTester tester,
  AppServices services,
  Book book,
  BookChapter chapter,
  List<String> synthesized,
) async {
  final speech = services.readerSpeech;
  await _openBilingualVoiceRequest(tester, alternating: false);
  expect(find.text('2 段 · 已缓存 0 段'), findsOneWidget);
  expect(find.textContaining('音频无句时标'), findsOneWidget);
  await _tapSpeechText(tester, '确认并朗读');
  await _until(tester, () => speech.status == ReaderSpeechStatus.failed);
  expect(speech.message, contains('AI 朗读的新合成已暂停'));
  expect(synthesized, isEmpty);
  debugPrintSynchronously(
    'ZP_ANDROID_SPEECH ADOPTED_METERED_SYNTHESIS_BLOCKED',
  );

  await _seedAndroidAdoptedAudio(services, book, chapter, _androidTranslation, [
    _androidTranslationFirst,
    _androidTranslationNext,
  ]);
  await _replayAndroidAdoptedCache(tester, speech);
  await _checkAndroidAdoptedHighlight(tester, speech);
  debugPrintSynchronously('ZP_ANDROID_SPEECH ADOPTED_HIGHLIGHT_VERIFIED');
  await _tapSpeech(tester, '停止朗读');
  await _until(tester, () => speech.status == ReaderSpeechStatus.idle);
  expect(synthesized, [_androidTranslationFirst, _androidTranslationNext]);

  await _tapSpeechText(tester, '原译按段交替');
  const alternating = '$_androidSpeechOriginal\n\n$_androidTranslation';
  expect(_androidAdoptedViewport(tester).text, alternating);
  await _openBilingualVoiceRequest(tester, alternating: true);
  expect(find.text('3 段 · 已缓存 2 段'), findsOneWidget);
  expect(find.textContaining('本次最多新增 1 次'), findsOneWidget);
  await _tapSpeechText(tester, '关闭');
  await _seedAndroidAdoptedAudio(services, book, chapter, alternating, [
    _androidSpeechOriginal,
  ]);
  await _openBilingualVoiceRequest(tester, alternating: true);
  expect(find.text('3 段 · 已缓存 3 段'), findsOneWidget);
  await _tapSpeechText(tester, '播放缓存');
  await _playing(tester, speech);
  expect(speech.range, TextRange(start: 0, end: _androidSpeechOriginal.length));
  expect(synthesized, _androidAdoptedRequests);
  await _tapSpeech(tester, '停止朗读');
  await _until(tester, () => speech.status == ReaderSpeechStatus.idle);
  await _tapSpeechText(tester, '译文');
}

Future<void> _seedAndroidAdoptedAudio(
  AppServices services,
  Book book,
  BookChapter chapter,
  String text,
  List<String> sentences,
) async {
  final books = services.books;
  final token = CancellationToken();
  final reader = BookReadingSnapshotReader(books);
  final adopted = BookAdoptedTranslations(books);
  final snapshot = await reader.read(book, chapter, token);
  final translation = (await adopted.load(
    book,
    chapter,
    snapshot.body,
    token.check,
  )).single;
  final edition = versionTextDigest(
    jsonEncode(['adopted-translation', chapter.id, null, translation.digest]),
  );
  final authorization = BookModelAuthorization.alignedSpeech(
    defaults: ModelSceneBindings(services.modelServices),
    policy: services.externalSharingPolicy,
    store: books.store,
    book: book,
    speechText: (
      text: text,
      displayVersion: versionTextDigest(
        jsonEncode([edition, snapshot.chapter.displayVersion]),
      ),
    ),
    checkScope: token.check,
    validateSource: () async {
      final live = await reader.read(book, chapter, token);
      expect(live.chapter.displayVersion, snapshot.chapter.displayVersion);
      final current = await adopted.load(book, chapter, live.body, token.check);
      expect(current.single.digest, translation.digest);
    },
  );
  final plan = await authorization.inspect(ModelScene.speech);
  expect(plan.permission, ExternalSharingDecision.allowed);
  // The fixture feeds PCM through the production cache writer. The native
  // reader still uses its own network check and only replays cached clips.
  final selection = books.configuredSpeech!.open(
    authorization,
    plan,
    (_) => token.check(),
  );
  final preview = await selection.preview(
    voice: (id: 'alloy', custom: false),
    speed: 1,
    instructions: '',
    token: token,
  );
  expect(preview.newRequests, sentences.length);
  final playback = await selection.start(preview, token);
  try {
    for (final sentence in sentences) {
      await playback.prepare(sentence, token);
    }
  } finally {
    await playback.close();
  }
}

Future<void> _checkAndroidAdoptedHighlight(
  WidgetTester tester,
  ReaderOfflineSpeech speech,
) async {
  await _until(
    tester,
    () => _androidAdoptedViewport(tester).highlight == _androidFirstRange,
  );
  expect(speech.range, _androidFirstRange);
  await _tapSpeech(tester, '跟随朗读');
  await _until(tester, () => !speech.follow);
  expect(_androidAdoptedViewport(tester).highlight, _androidFirstRange);

  await _tapSpeech(tester, '句级高亮');
  await _until(tester, () => _androidAdoptedViewport(tester).highlight == null);
  expect(speech.range, _androidFirstRange);
  await _tapSpeech(tester, '跟随朗读');
  await _until(tester, () => speech.follow);
  expect(speech.highlight, isFalse);
  await _tapSpeech(tester, '句级高亮');
  await _until(
    tester,
    () => _androidAdoptedViewport(tester).highlight == _androidFirstRange,
  );
}

Future<void> _replayAndroidAdoptedCache(
  WidgetTester tester,
  ReaderOfflineSpeech speech,
) async {
  await _openBilingualVoiceRequest(tester, alternating: false);
  expect(find.text('2 段 · 已缓存 2 段'), findsOneWidget);
  final recovering = speech.status == ReaderSpeechStatus.failed;
  await _tapSpeechText(tester, '播放缓存');
  if (recovering) {
    await _until(tester, () => speech.status != ReaderSpeechStatus.failed);
  }
  await _playing(tester, speech);
  expect(speech.range, _androidFirstRange);
}

Future<void> _leaveAndroidAdoptedReader(
  WidgetTester tester,
  ReaderOfflineSpeech speech,
) async {
  await _leaveCachedVoice(tester, speech);
  await _tapSpeechText(tester, '关闭');
  await _popVoicePage(tester, find.byType(BookReaderPage));
  expect(find.byType(BookReaderPage).hitTestable(), findsNothing);
  expect(_miniStop.hitTestable(), findsOneWidget);
  expect(speech.playing, isTrue);
}

Future<void> _androidAdoptedFocus(
  WidgetTester tester,
  ReaderOfflineSpeech speech,
) async {
  await _tapSpeech(tester, '暂停朗读');
  await _until(tester, () => speech.status == ReaderSpeechStatus.paused);
  expect(speech.range, _androidFirstRange);
  await _tapSpeech(tester, '继续朗读');
  await _playing(tester, speech);
  expect(speech.range, _androidFirstRange);
  await _deviceSpeechStage(
    tester,
    'ADOPTED_CACHE_HOME',
    () =>
        !_deviceSpeechVisible(tester) &&
        speech.playing &&
        speech.range == _androidNextRange,
    timeout: const Duration(seconds: 22),
    describe: () => '${speech.status.name} ${speech.range}',
  );
  await _deviceSpeechStage(
    tester,
    'ADOPTED_CACHE_NEXT',
    () =>
        _androidSpeechInterrupted(speech, ReaderSpeechInterruption.audioFocus),
  );
  await _deviceSpeechStage(
    tester,
    'ADOPTED_FOCUS_STOPPED',
    () => _deviceSpeechVisible(tester),
  );
}

Future<void> _replaceAndroidAdoptedInBackground(
  WidgetTester tester,
  ReaderOfflineSpeech speech,
  Directory control,
  Future<void> Function() replace,
) async {
  await _deviceSpeechStage(
    tester,
    'ADOPTED_REPLACE_HOME',
    () => !_deviceSpeechVisible(tester),
  );
  final ready = File('${control.path}/replace.ready');
  await _deviceSpeechStage(
    tester,
    'ADOPTED_REPLACE_BACKGROUND',
    ready.existsSync,
  );
  expect(speech.playing, isTrue);
  await replace();
  await _deviceSpeechStage(
    tester,
    'ADOPTED_REPLACEMENT_WRITTEN',
    () => _androidSpeechInterrupted(speech, ReaderSpeechInterruption.access),
  );
  expect(_deviceSpeechVisible(tester), isFalse);
  debugPrintSynchronously('ZP_ANDROID_SPEECH ADOPTED_REPLACEMENT_IDLE');

  var restarted = false;
  void observe() => restarted |= speech.active;
  await tester.runAsync(() async {
    speech.addListener(observe);
    try {
      await Future<void>.delayed(
        const Duration(milliseconds: _androidClipMillis + 500),
      );
    } finally {
      speech.removeListener(observe);
    }
  });
  expect(restarted, isFalse);
  expect(
    _androidSpeechInterrupted(speech, ReaderSpeechInterruption.access),
    isTrue,
  );
  await _deviceSpeechStage(
    tester,
    'ADOPTED_REPLACEMENT_STABLE',
    () => _deviceSpeechVisible(tester),
  );
}

bool _androidSpeechInterrupted(
  ReaderOfflineSpeech speech,
  ReaderSpeechInterruption reason,
) =>
    speech.status == ReaderSpeechStatus.idle &&
    speech.interruption == reason &&
    speech.range == null;
