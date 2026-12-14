part of 'phase_two_local_voice_test.dart';

const _deviceSpeechOne =
    'The lighthouse keeper watched the last ferry cross the wide river and pass the old northern pier '
    'before the captain turned toward the dark island and slowly brought the heavy boat alongside '
    'the stone landing where several passengers were waiting to disembark.';
const _deviceSpeechTwo =
    'The keeper checked every light on the eastern shore before walking back to the ferry station '
    'where the engineer and his assistant were putting away the last pieces of equipment after '
    'a long afternoon spent repairing the wooden steps beside the water.';
const _deviceSpeechThree =
    'In the early morning the passengers would return to the river and cross again in the quiet ferry.';

Future<void> _androidSpeechBackground(WidgetTester tester) async {
  final root = await (await getTemporaryDirectory()).createTemp(
    'android-speech-away-',
  );
  final services = await AppServices.create(dataDirectory: root);
  final counters = PerformanceCounters.enabled;
  try {
    final (book, _) = await _seedNativeVoiceBook(
      services,
      body: '$_deviceSpeechOne $_deviceSpeechTwo $_deviceSpeechThree',
    );
    await _mountVoiceShelf(tester, services);
    PerformanceCounters.enabled = true;
    final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;
    final speech = services.readerSpeech;
    await _androidOpenSpeech(tester, book, speech);
    await _deviceSpeechStage(
      tester,
      'DEFAULT_HOME',
      () =>
          !_deviceSpeechVisible(tester) &&
          speech.status == ReaderSpeechStatus.idle,
    );
    await _deviceSpeechStage(
      tester,
      'DEFAULT_STOPPED',
      () => _deviceSpeechVisible(tester),
    );
    await _popVoicePage(tester, find.byType(BookReaderPage));
    await _popVoicePage(tester, find.byType(BookDetailPage));

    await _androidFocusAndSentence(tester, book, speech);
    await _popVoicePage(tester, find.byType(BookDetailPage));

    await _androidDetachedVoice(tester, book, speech);
    await _deviceSpeechStage(
      tester,
      'SCREEN_OFF',
      () =>
          speech.status == ReaderSpeechStatus.idle &&
          speech.interruption == ReaderSpeechInterruption.deviceLock,
      describe: () =>
          'Speech ${speech.status.name}, ${speech.interruption?.name}',
    );
    await _deviceSpeechStage(
      tester,
      'SCREEN_STOPPED',
      () => _deviceSpeechVisible(tester),
    );
    expect(speech.active, isFalse);
    expect(speech.range, isNull);
    await _popVoicePage(tester, find.byType(BookDetailPage));

    await _androidDetachedVoice(tester, book, speech);
    await _deviceSpeechStage(
      tester,
      'MEDIA_STOP',
      () => speech.status == ReaderSpeechStatus.idle,
      describe: () =>
          'Speech ${speech.status.name}, ${speech.interruption?.name}',
    );
    expect(speech.interruption, isNull);
    await _deviceSpeechStage(
      tester,
      'MEDIA_STOPPED',
      () => _deviceSpeechVisible(tester),
    );
    await _popVoicePage(tester, find.byType(BookDetailPage));

    await _androidDetachedVoice(tester, book, speech);
    await services.settings.update({'networkNovelsEnabled': false});
    await _until(tester, () => speech.status == ReaderSpeechStatus.idle);
    expect(speech.interruption, ReaderSpeechInterruption.access);
    expect(speech.range, isNull);
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, requests);
    debugPrint('ZP_ANDROID_SPEECH POLICY_STOPPED');
  } finally {
    PerformanceCounters.enabled = counters;
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
  }
}

Future<void> _androidFocusAndSentence(
  WidgetTester tester,
  Book book,
  ReaderOfflineSpeech speech,
) async {
  await _androidDetachedVoice(tester, book, speech);
  final first = speech.range!;
  await _tapSpeech(tester, '暂停朗读');
  await _until(tester, () => speech.status == ReaderSpeechStatus.paused);
  expect(speech.range, first);
  await _tapSpeech(tester, '继续朗读');
  await _until(tester, () => speech.playing);
  final resumed = speech.range!;
  await _deviceSpeechStage(
    tester,
    'ARMED_HOME',
    () =>
        !_deviceSpeechVisible(tester) &&
        speech.playing &&
        (speech.range?.start ?? -1) > resumed.start,
    timeout: const Duration(seconds: 35),
  );
  await _deviceSpeechStage(
    tester,
    'BACKGROUND_NEXT',
    () =>
        speech.status == ReaderSpeechStatus.idle &&
        speech.interruption == ReaderSpeechInterruption.audioFocus,
  );
  expect(speech.range, isNull);
  await _deviceSpeechStage(
    tester,
    'FOCUS_STOPPED',
    () => _deviceSpeechVisible(tester),
  );
}

Future<void> _androidOpenSpeech(
  WidgetTester tester,
  Book book,
  ReaderOfflineSpeech speech,
) async {
  await _openVoiceBook(tester, book);
  await _startNarration(tester);
  await _playing(tester, speech);
}

Future<void> _androidDetachedVoice(
  WidgetTester tester,
  Book book,
  ReaderOfflineSpeech speech,
) async {
  await _androidOpenSpeech(tester, book, speech);
  await _tapSpeech(tester, '离页继续朗读');
  await _until(tester, () => speech.playing && _miniStop.evaluate().isNotEmpty);
  expect(find.byType(BookReaderPage).hitTestable(), findsNothing);
}

bool _deviceSpeechVisible(WidgetTester tester) =>
    tester.binding.lifecycleState == AppLifecycleState.resumed;

Future<void> _deviceSpeechStage(
  WidgetTester tester,
  String name,
  bool Function() reached, {
  Duration timeout = const Duration(seconds: 18),
  String Function()? describe,
}) async {
  debugPrint('ZP_ANDROID_SPEECH $name');
  await tester.runAsync(() async {
    final until = DateTime.now().add(timeout);
    while (!reached() && DateTime.now().isBefore(until)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  });
  expect(
    reached(),
    isTrue,
    reason: 'Android speech stage $name. ${describe?.call() ?? ''}',
  );
  if (_deviceSpeechVisible(tester)) await tester.pump();
}
