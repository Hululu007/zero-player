part of 'phase_two_local_voice_test.dart';

Future<void> _androidSpeechAvailability(WidgetTester tester) async {
  final inventory = await OfflineSpeechInventory.query();
  expect(
    inventory.status,
    anyOf(OfflineSpeechStatus.available, OfflineSpeechStatus.noOfflineVoices),
  );
  final languages = {
    for (final voice in inventory.voices) voice.language.split('-').first,
  };
  const samples = {
    'ja': 'ここの川には小さな船があります。',
    'ko': '강을 건너는 작은 배가 있습니다.',
    'zh': '沿着河岸有一座小灯塔。',
    'ru': 'На другой стороне реки стоял маяк.',
    'en': _deviceSpeechOne,
  };
  final missing = samples.keys
      .where((code) => !languages.contains(code))
      .firstOrNull;
  final baselineMessage = switch (inventory.status) {
    OfflineSpeechStatus.noOfflineVoices => '设备没有已安装的离线音色',
    _ when missing != null => '设备缺少 $missing 离线音色',
    _ => null,
  };

  final root = await (await getTemporaryDirectory()).createTemp(
    'voice-availability-',
  );
  final services = await AppServices.create(dataDirectory: root);
  final counters = PerformanceCounters.enabled;
  PerformanceCounters.enabled = true;
  try {
    final (book, _) = await _seedNativeVoiceBook(
      services,
      body: samples[missing] ?? _deviceSpeechOne,
    );
    await _mountVoiceShelf(tester, services);
    final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;
    await _openVoiceBook(tester, book);
    final speech = services.readerSpeech;
    await _startNarration(tester);
    if (baselineMessage == null) {
      await _playing(tester, speech);
    } else {
      await _expectUnavailableSpeech(tester, speech, baselineMessage);
    }
    await _tapSpeech(tester, '停止朗读');
    await _until(tester, () => speech.status == ReaderSpeechStatus.idle);
    debugPrintSynchronously(
      'ZP_VOICE_AVAILABILITY_DISABLE_ENGINE status=${inventory.status.name} voices=${inventory.voices.length} missing=${missing ?? "none"}',
    );
    await _awaitMissingEngine(tester);
    if (find.byTooltip('从当前位置朗读').hitTestable().evaluate().isEmpty) {
      await _tapSpeech(tester, '阅读菜单');
    }
    await _tapSpeech(tester, '从当前位置朗读');
    await _expectUnavailableSpeech(tester, speech, '设备没有可用的系统语音引擎');
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, requests);
    expect(tester.takeException(), isNull);
    debugPrintSynchronously(
      'ZP_VOICE_AVAILABILITY_VERIFIED noEngine=true requestDelta=0',
    );
  } finally {
    PerformanceCounters.enabled = counters;
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _expectUnavailableSpeech(
  WidgetTester tester,
  ReaderOfflineSpeech speech,
  String message,
) async {
  await _until(tester, () => speech.status == ReaderSpeechStatus.failed);
  await _until(
    tester,
    () => find.text(message).hitTestable().evaluate().length == 1,
  );
  expect(speech.playing, isFalse);
  expect(speech.range, isNull);
}

Future<void> _awaitMissingEngine(WidgetTester tester) async {
  final limit = Stopwatch()..start();
  while (limit.elapsed < const Duration(seconds: 60)) {
    final inventory = await OfflineSpeechInventory.query();
    if (inventory.status == OfflineSpeechStatus.noEngine) return;
    await tester.pump(const Duration(milliseconds: 200));
    await Future<void>.delayed(const Duration(milliseconds: 400));
  }
  fail('The dedicated emulator did not reach the no-engine state');
}
