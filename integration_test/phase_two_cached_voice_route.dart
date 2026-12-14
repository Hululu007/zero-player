part of 'phase_two_local_voice_test.dart';

Future<void> _cachedSpeechLeavesReader(WidgetTester tester) async {
  final root = await (await getTemporaryDirectory()).createTemp(
    'model-cache-away-',
  );
  final synthesized = <String>[];
  final services = await AppServices.create(
    dataDirectory: root,
    modelSpeechSynthesis: (request, _, token) async* {
      token.check();
      synthesized.add((jsonDecode(request.body) as Map)['input'] as String);
      yield sampleSpeechPcm(milliseconds: 7800);
    },
  );
  final counters = PerformanceCounters.enabled;
  try {
    final (book, chapter) = await _configureNativeVoice(services);
    await _mountVoiceShelf(tester, services);
    final speech = services.readerSpeech;
    PerformanceCounters.enabled = true;
    final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;
    await _primeSpeechParts(services, book, chapter, [_modelFirst]);
    expect(synthesized, [_modelFirst]);
    await _openVoiceBook(tester, book);
    await _openNativeSpeechRequest(tester);
    expect(find.text('2 段 · 已缓存 1 段'), findsOneWidget);
    debugPrint('ZP_ANDROID_SPEECH CACHE_PARTIAL_PREVIEW');
    await _tapSpeechText(tester, '确认并朗读');
    await _playing(tester, speech);
    await _leaveCachedVoice(tester, speech);
    await _deviceSpeechStage(
      tester,
      'CACHE_MISSING',
      () =>
          speech.status == ReaderSpeechStatus.idle &&
          speech.interruption == ReaderSpeechInterruption.cachedClipMissing,
    );
    debugPrint('ZP_ANDROID_SPEECH CACHE_MISSING_STOPPED');
    expect(synthesized, [_modelFirst]);
    await _until(
      tester,
      () => find.text('这一句没有可用的离线语音，请回阅读器继续').evaluate().length == 1,
    );

    await _primeSpeechParts(services, book, chapter, [_modelNext]);
    await _startVoiceFromDetail(tester);
    final range = await _replayCachedSelection(tester, speech);
    await _leaveCachedVoice(tester, speech);
    await _deviceSpeechStage(
      tester,
      'CACHE_HOME',
      () =>
          !_deviceSpeechVisible(tester) &&
          speech.playing &&
          speech.range?.start == range.start + _modelFirst.length,
    );
    await _deviceSpeechStage(
      tester,
      'CACHE_BACKGROUND_NEXT',
      () =>
          speech.status == ReaderSpeechStatus.idle &&
          speech.interruption == ReaderSpeechInterruption.audioFocus,
    );
    await _deviceSpeechStage(
      tester,
      'CACHE_FOCUS_STOPPED',
      () => _deviceSpeechVisible(tester),
    );
    expect(speech.range, isNull);
    expect(synthesized, [_modelFirst, _modelNext]);

    await _startVoiceFromDetail(tester);
    await _replayCachedSelection(tester, speech);
    final saved = speech.range;
    await _tapSpeech(tester, '暂停朗读');
    await _leaveCachedVoice(tester, speech, paused: true);
    expect(speech.range, saved);
    await _tapSpeech(tester, '继续朗读');
    await _until(tester, () => speech.playing);
    expect(speech.range, saved);
    final consent = services.externalSharingPolicy.consents.single;
    await services.externalSharingPolicy.setConsent(consent, false);
    await _until(tester, () => speech.status == ReaderSpeechStatus.idle);
    expect(speech.interruption, ReaderSpeechInterruption.access);
    expect(speech.range, isNull);
    expect(synthesized, [_modelFirst, _modelNext]);
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, requests);
    debugPrint('ZP_ANDROID_SPEECH CACHE_REVOKED');
  } finally {
    PerformanceCounters.enabled = counters;
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _primeSpeechParts(
  AppServices services,
  Book book,
  BookChapter chapter,
  List<String> sentences,
) async {
  final books = services.books;
  final token = CancellationToken();
  final reader = BookReadingSnapshotReader(books);
  final snapshot = await reader.readLocal(book, chapter, token);
  final start = snapshot.body.lastIndexOf(_modelSelection);
  final anchor = snapshot.anchor(start, start + _modelSelection.length);
  final authorization = BookModelAuthorization(
    defaults: ModelSceneBindings(services.modelServices),
    policy: services.externalSharingPolicy,
    store: books.store,
    book: book,
    selection: anchor,
    checkScope: token.check,
    validateSource: () => reader.selectLocal(
      book,
      chapter,
      token,
      displayVersion: anchor.displayVersion,
      start: start,
      end: start + _modelSelection.length,
    ),
  );
  var plan = await authorization.inspect(ModelScene.speech);
  if (plan.permission == ExternalSharingDecision.consentRequired) {
    await authorization.confirm(plan, supervised: false);
    plan = await authorization.inspect(ModelScene.speech);
  }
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
  final audio = await selection.start(preview, token);
  try {
    for (final sentence in sentences) {
      await audio.prepare(sentence, token);
    }
  } finally {
    await audio.close();
  }
}

Future<TextRange> _replayCachedSelection(
  WidgetTester tester,
  ReaderOfflineSpeech speech,
) async {
  final range = await _openNativeSpeechRequest(tester);
  expect(find.text('2 段 · 已缓存 2 段'), findsOneWidget);
  await _tapSpeechText(tester, '播放缓存');
  await _playing(tester, speech);
  return range;
}

Future<void> _leaveCachedVoice(
  WidgetTester tester,
  ReaderOfflineSpeech speech, {
  bool paused = false,
}) async {
  await _tapSpeech(tester, '离页继续朗读');
  await _until(
    tester,
    () => speech.active && _miniStop.evaluate().isNotEmpty,
    failure: () => find
        .descendant(of: find.byType(SnackBar), matching: find.byType(Text))
        .evaluate()
        .map((item) => (item.widget as Text).data)
        .nonNulls
        .where((message) => message.contains('离页朗读') || message.contains('已变化'))
        .firstOrNull,
  );
  expect(
    speech.status,
    paused ? ReaderSpeechStatus.paused : ReaderSpeechStatus.playing,
  );
}

Future<void> _cachedAdoptedSpeechLeavesReader(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('adopted-cache-away-');
  final synthesized = <String>[];
  final services = await AppServices.create(
    dataDirectory: root,
    modelSpeechSynthesis: (request, _, token) async* {
      token.check();
      synthesized.add((jsonDecode(request.body) as Map)['input'] as String);
      yield sampleSpeechPcm(milliseconds: 4600);
    },
  );
  try {
    final (book, chapter) = await _configureNativeVoice(
      services,
      body: _bilingualOriginal,
    );
    await _adoptSpeechFixture(services, book, chapter, _bilingualTranslated);
    await _mountVoiceShelf(tester, services);
    await _openVoiceBook(tester, book);
    final speech = services.readerSpeech;
    await _openNativeAdoptedTranslations(tester);
    await _tapSpeechText(tester, '双语朗读');
    await _tapSpeechText(tester, '原译按段交替');
    await _openBilingualVoiceRequest(tester, alternating: true);
    await _tapSpeechText(tester, '确认并朗读');
    await _playing(tester, speech);
    await _until(
      tester,
      () => speech.hasPrevious && speech.status == ReaderSpeechStatus.playing,
    );
    await _until(tester, () => speech.status == ReaderSpeechStatus.idle);
    expect(synthesized, [_bilingualOriginal, _bilingualTranslated]);

    await _openBilingualVoiceRequest(tester, alternating: true);
    expect(find.text('2 段 · 已缓存 2 段'), findsOneWidget);
    await _tapSpeechText(tester, '播放缓存');
    await _playing(tester, speech);
    await _leaveCachedVoice(tester, speech);
    expect(find.text('开始朗读').hitTestable(), findsNothing);
    await _adoptSpeechFixture(services, book, chapter, '小船正要靠岸。');
    await _until(tester, () => speech.status == ReaderSpeechStatus.idle);
    expect(speech.interruption, ReaderSpeechInterruption.access);
    expect(speech.range, isNull);
    expect(synthesized, [_bilingualOriginal, _bilingualTranslated]);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    await root.delete(recursive: true);
  }
}
