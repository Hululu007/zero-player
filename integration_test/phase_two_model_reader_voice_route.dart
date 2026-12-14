part of 'phase_two_local_voice_test.dart';

const _branchVoiceFirst = '铜铃敲响了🙂。';
const _branchVoiceSecond = '守门人跟着声响走去。';
const _branchVoiceText = '$_branchVoiceFirst\n\n$_branchVoiceSecond';
const _branchVoiceNext = '旧船停到了岸边。';
const _branchVoiceName = '铜铃版本';

void _registerModelReaderVoiceTests() {
  testWidgets(
    'a native work edition reads its adopted text and confirms chapter handoffs',
    (tester) => _runModelReaderVoice(tester, _readWorkEditionWithModel),
    skip: !Platform.isWindows && !Platform.isAndroid,
  );
  testWidgets(
    'the native reader offers the next model speech window from the verified end',
    (tester) => _runModelReaderVoice(tester, _readModelWindows),
    skip: !Platform.isWindows && !Platform.isAndroid,
  );
}

Future<void> _runModelReaderVoice(
  WidgetTester tester,
  Future<void> Function(WidgetTester) scenario,
) async {
  if (!Platform.isAndroid) return scenario(tester);
  const platform = MethodChannel('zero_player/platform');
  final messenger = tester.binding.defaultBinaryMessenger;
  final useInput = !tester.testTextInput.isRegistered;
  if (useInput) tester.testTextInput.register();
  messenger.setMockMessageHandler(platform.name, (message) async {
    if (message != null &&
        platform.codec.decodeMethodCall(message).method == 'isMetered') {
      return platform.codec.encodeSuccessEnvelope(false);
    }
    return messenger.delegate.send(platform.name, message);
  });
  try {
    await scenario(tester);
  } finally {
    messenger.setMockMessageHandler(platform.name, null);
    if (useInput) tester.testTextInput.unregister();
  }
}

Future<void> _readWorkEditionWithModel(WidgetTester tester) async {
  const protocol = ModelServiceProtocol.openAiCompatible;
  final http = _nativeVoiceHttp(protocol, milliseconds: 2100);
  await http.run(() async {
    final root = await (await getTemporaryDirectory()).createTemp(
      'work-edition-voice-',
    );
    final services = await AppServices.create(dataDirectory: root);
    final counters = PerformanceCounters.enabled;
    try {
      const original = '船停在栈桥旁。';
      final (book, chapters) = await _seedNativeVoiceChapters(services, [
        original,
        _branchVoiceNext,
      ]);
      await _setNativeVoiceModel(services);
      final first = chapters.first;
      final token = CancellationToken();
      final snapshot = await BookReadingSnapshotReader(
        services.books,
      ).readLocal(book, first, token);
      await BookChapterVariants(
        services.books,
        book,
        first,
      ).adoptOriginalWorkDraft(
        anchor: snapshot.anchor(0, snapshot.body.length),
        draft: _branchVoiceText,
        name: _branchVoiceName,
        token: token,
      );
      await _mountVoiceShelf(tester, services);
      await _tapSpeechText(tester, book.title);
      await _tapSpeechText(tester, '阅读分支');
      await _tapSpeechText(tester, _branchVoiceName);
      await _tapSpeechText(tester, '版本 1');
      await _tapSpeechText(tester, '阅读此版本');
      final speech = services.readerSpeech;
      await _until(
        tester,
        () =>
            _modelReaderViewport(tester)?.text.contains(_branchVoiceText) ==
            true,
      );
      PerformanceCounters.enabled = true;
      final before = PerformanceCounters.snapshot()['network.started'] ?? 0;

      await _startNarration(tester);
      await _tapSpeechText(tester, 'AI 朗读当前位置');
      await _previewReaderModelVoice(tester, setSpeed: true);
      expect(http.opened, isEmpty);
      expect(find.text('2 段 · 已缓存 0 段'), findsOneWidget);
      await _tapSpeechText(tester, '确认并朗读');
      await _playing(tester, speech);
      await _expectReaderModelHighlight(tester, speech, _branchVoiceFirst);
      await _until(
        tester,
        () =>
            http.sent.length == 2 &&
            speech.status == ReaderSpeechStatus.playing &&
            speech.hasPrevious,
      );
      await _expectReaderModelHighlight(tester, speech, _branchVoiceSecond);
      await _checkWorkVoiceChapterTurn(tester, speech, http, protocol);
      await _revokeWorkVoicePlayback(tester, speech, services, http);
      _expectReaderModelSpeed(http.sent);
      expect(
        PerformanceCounters.snapshot()['network.started'] ?? 0,
        before + 3,
      );
      final raw = await BookReadingSnapshotReader(
        services.books,
      ).readLocal(book, first, CancellationToken());
      expect(raw.body, original);
      debugPrintSynchronously(
        'ZP_MODEL_WORK_READER_VOICE_VERIFIED requests=3 replay=0',
      );
    } finally {
      PerformanceCounters.enabled = counters;
      await tester.pumpWidget(const SizedBox.shrink());
      await services.close();
      await root.delete(recursive: true);
    }
  });
}

Future<void> _checkWorkVoiceChapterTurn(
  WidgetTester tester,
  ReaderOfflineSpeech speech,
  ModelHttpFixture http,
  ModelServiceProtocol protocol,
) async {
  await _tapSpeech(tester, '暂停朗读');
  await _until(tester, () => speech.status == ReaderSpeechStatus.paused);
  await _tapSpeech(tester, '朗读下一章');
  await _previewReaderModelVoice(tester);
  expect(_modelReaderViewport(tester)?.text, contains(_branchVoiceNext));
  _expectNativeVoiceRequests(http.sent, protocol, [
    _branchVoiceFirst,
    _branchVoiceSecond,
  ]);
  await _tapSpeechText(tester, '确认并朗读');
  await _until(tester, () => speech.status == ReaderSpeechStatus.paused);
  expect(http.sent, hasLength(2));
  await _tapSpeech(tester, '继续朗读');
  await _playing(tester, speech);
  await _expectReaderModelHighlight(tester, speech, _branchVoiceNext);
  _expectNativeVoiceRequests(http.sent, protocol, [
    _branchVoiceFirst,
    _branchVoiceSecond,
    _branchVoiceNext,
  ]);
  await _tapSpeech(tester, '朗读上一章');
  await _previewReaderModelVoice(tester);
  expect(find.text('2 段 · 已缓存 2 段'), findsOneWidget);
  await _tapSpeechText(tester, '播放缓存');
  await _playing(tester, speech);
  await _expectReaderModelHighlight(tester, speech, _branchVoiceFirst);
  expect(http.sent, hasLength(3));
}

Future<void> _revokeWorkVoicePlayback(
  WidgetTester tester,
  ReaderOfflineSpeech speech,
  AppServices services,
  ModelHttpFixture http,
) async {
  final consent = services.externalSharingPolicy.consents.single;
  expect(consent.purpose, ExternalSharingPurpose.speech);
  await services.externalSharingPolicy.setConsent(consent, false);
  await _until(tester, () => speech.status == ReaderSpeechStatus.idle);
  await tester.pump();
  expect(_modelReaderViewport(tester)?.highlight, isNull);
  expect(speech.range, isNull);
  expect(http.sent, hasLength(3));
}

Future<void> _readModelWindows(WidgetTester tester) async {
  const protocol = ModelServiceProtocol.openAiCompatible;
  final http = _nativeVoiceHttp(protocol, milliseconds: 230);
  await http.run(() async {
    final root = await (await getTemporaryDirectory()).createTemp(
      'reader-voice-window-',
    );
    final services = await AppServices.create(dataDirectory: root);
    try {
      const repeated = '再听到铜铃🙂。';
      const tail = '末尾有未朗读的正文。';
      final (book, chapter) = await _configureNativeVoice(
        services,
        body: repeated * 12 + '\n\n$tail',
      );
      await _mountReader(tester, services, book, chapter);
      await _startNarration(tester);
      await _tapSpeechText(tester, 'AI 朗读当前位置');
      await _previewReaderModelVoice(tester, setSpeed: true);
      expect(find.text('12 段 · 已缓存 0 段'), findsOneWidget);
      expect(http.opened, isEmpty);
      await _tapSpeechText(tester, '确认并朗读');
      final next = find.text('AI 朗读下一段').hitTestable();
      await _until(
        tester,
        () => next.evaluate().length == 1,
        failure: () => services.readerSpeech.status == ReaderSpeechStatus.failed
            ? services.readerSpeech.message
            : null,
      );
      await tester.tap(next);
      await tester.pump();
      await _previewReaderModelVoice(tester);
      _expectNativeVoiceRequests(http.sent, protocol, [repeated]);
      expect(find.text('1 段 · 已缓存 0 段'), findsOneWidget);
      await _tapSpeechText(tester, '确认并朗读');
      await _until(tester, () => http.sent.length == 2);
      _expectNativeVoiceRequests(http.sent, protocol, [repeated, tail]);
      _expectReaderModelSpeed(http.sent);
      await _until(
        tester,
        () => services.readerSpeech.status == ReaderSpeechStatus.idle,
      );
      expect(find.text('AI 朗读下一段'), findsNothing);
      debugPrintSynchronously(
        'ZP_MODEL_READER_VOICE_WINDOW_VERIFIED parts=12+1 requests=1+1',
      );
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await services.close();
      await root.delete(recursive: true);
    }
  });
}

Future<void> _previewReaderModelVoice(
  WidgetTester tester, {
  bool setSpeed = false,
}) async {
  final consent = find.text('同意此用途').hitTestable();
  final prepare = find.text('准备模型请求').hitTestable();
  await _until(
    tester,
    () => consent.evaluate().isNotEmpty || prepare.evaluate().isNotEmpty,
  );
  if (consent.evaluate().isNotEmpty) await tester.tap(consent);
  await _tapSpeechText(tester, '准备模型请求');
  final speed = find.widgetWithText(TextField, '合成语速');
  await _until(tester, () => speed.evaluate().length == 1);
  if (setSpeed) {
    await tester.ensureVisible(speed);
    await tester.enterText(speed, '1.25');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
  }
  expect(tester.widget<TextField>(speed).controller!.text, '1.25');
  await _tapSpeechText(tester, '预览语音请求');
  await _until(
    tester,
    () => find.textContaining('本次最多新增').evaluate().isNotEmpty,
  );
}

void _expectReaderModelSpeed(List<ModelFixtureCall> calls) {
  expect(
    calls.map((call) => (jsonDecode(utf8.decode(call.bytes)) as Map)['speed']),
    everyElement(1.25),
  );
}

ReaderViewport? _modelReaderViewport(WidgetTester tester) =>
    tester.widgetList<ReaderViewport>(find.byType(ReaderViewport)).firstOrNull;

Future<void> _expectReaderModelHighlight(
  WidgetTester tester,
  ReaderOfflineSpeech speech,
  String sentence,
) async {
  await _until(
    tester,
    () =>
        speech.range != null &&
        _modelReaderViewport(tester)?.highlight == speech.range,
  );
  final view = _modelReaderViewport(tester)!;
  final range = speech.range!;
  expect(view.text.substring(range.start, range.end), sentence);
  expect(view.highlight, range);
}
