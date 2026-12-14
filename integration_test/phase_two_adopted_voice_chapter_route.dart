part of 'phase_two_local_voice_test.dart';

const _firstAdoptedOriginal =
    'The lighthouse keeper checked the ferry lights from the northern pier 🙂.';
const _secondAdoptedOriginal =
    'The river watch followed the lanterns from the eastern shore to the ferry 🙂.';
const _firstAdoptedTranslation = 'The keeper watched the lights from the pier.';
const _secondAdoptedTranslation = 'The current translation follows the ferry.';

Future<void> _systemAdoptedChapterTurn(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('adopted-sapi-chapters-');
  final services = await AppServices.create(dataDirectory: root);
  final counting = PerformanceCounters.enabled;
  try {
    final (book, chapters) = await _seedAdoptedSpeechChapters(services);
    PerformanceCounters.enabled = true;
    final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;
    await _openNativeAdoptedSpeech(tester, services, book, chapters);
    expect(_visibleSpeechView(tester).text, _firstAdoptedTranslation);
    await _tapSpeechText(tester, '原译按段交替');
    await _tapSpeechText(tester, '开始朗读');
    final speech = services.readerSpeech;
    final first = '$_firstAdoptedOriginal\n\n$_firstAdoptedTranslation';
    final second = '$_secondAdoptedOriginal\n\n$_secondAdoptedTranslation';
    await _expectAdoptedSpeech(tester, speech, first, _firstAdoptedOriginal);
    await _tapSpeech(tester, '暂停朗读');
    await _until(tester, () => speech.status == ReaderSpeechStatus.paused);
    await _tapSpeech(tester, '定时停止');
    await _tapSpeechText(tester, '15 分钟后');
    final stopAt = speech.stopAt;
    expect(stopAt, isNotNull);

    await _tapSpeech(tester, '朗读下一章');
    await _expectAdoptedSpeech(
      tester,
      speech,
      second,
      _secondAdoptedOriginal,
      status: ReaderSpeechStatus.paused,
    );
    expect(speech.stopAt, stopAt);
    expect(find.text('已采用译文').hitTestable(), findsNothing);
    await _tapSpeech(tester, '继续朗读');
    await _expectAdoptedSpeech(tester, speech, second, _secondAdoptedOriginal);
    await _tapSpeech(tester, '朗读上一章');
    await _expectAdoptedSpeech(tester, speech, first, _firstAdoptedOriginal);
    expect(speech.stopAt, stopAt);
    await _tapSpeech(tester, '朗读下一章');
    await _expectAdoptedSpeech(tester, speech, second, _secondAdoptedOriginal);
    await _tapSpeech(tester, '朗读下一章');
    await _until(
      tester,
      () => find.text('此章当前正文没有该语言的可读已采用译文').evaluate().isNotEmpty,
    );
    expect(speech.status, ReaderSpeechStatus.idle);
    expect(speech.stopAt, isNull);
    expect(_visibleSpeechView(tester).text, contains(_secondAdoptedOriginal));
    expect(
      _visibleSpeechView(tester).text,
      isNot(contains(_secondAdoptedTranslation)),
    );
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, requests);
  } finally {
    PerformanceCounters.enabled = counting;
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<(Book, List<BookChapter>)> _seedAdoptedSpeechChapters(
  AppServices services,
) async {
  final (book, chapters) = await _seedNativeVoiceChapters(services, [
    _firstAdoptedOriginal,
    _secondAdoptedOriginal,
    'The prior third chapter.',
  ]);
  const language = '英语';
  await _adoptSpeechFixture(
    services,
    book,
    chapters.first,
    _firstAdoptedTranslation,
    language: language,
  );
  await _adoptSpeechFixture(
    services,
    book,
    chapters[1],
    'The earlier translation.',
    language: language,
  );
  await _adoptSpeechFixture(
    services,
    book,
    chapters[1],
    _secondAdoptedTranslation,
    language: language,
  );
  await _adoptSpeechFixture(
    services,
    book,
    chapters.last,
    'It refers to the old body.',
    language: language,
  );
  await _saveNativeVoiceText(
    services,
    book,
    chapters.last,
    'The updated third chapter.',
  );
  return (book, chapters);
}

Future<void> _configuredAdoptedChapterTurn(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('adopted-model-chapters-');
  final sent = <Object?>[];
  final services = await AppServices.create(
    dataDirectory: root,
    modelSpeechSynthesis: (request, _, token) {
      token.check();
      sent.add(jsonDecode(request.body)['input']);
      return Stream.value(sampleSpeechPcm(milliseconds: 3800));
    },
  );
  final counting = PerformanceCounters.enabled;
  const first = '第一章译文。';
  const second = '第二章译文🙂。';
  try {
    final (book, chapters) = await _seedNativeVoiceChapters(services, [
      _firstAdoptedOriginal,
      _secondAdoptedOriginal,
    ]);
    await _setNativeVoiceModel(services);
    await _adoptSpeechFixture(services, book, chapters.first, first);
    await _adoptSpeechFixture(services, book, chapters.last, second);
    PerformanceCounters.enabled = true;
    final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;
    await _openNativeAdoptedSpeech(tester, services, book, chapters);
    await _openBilingualVoiceRequest(tester, alternating: false);
    await _tapSpeechText(tester, '确认并朗读');
    final speech = services.readerSpeech;
    await _expectAdoptedSpeech(tester, speech, first, first);
    expect(sent, [first]);
    await _tapSpeech(tester, '朗读下一章');
    await _until(
      tester,
      () =>
          find.text(chapters.last.title).hitTestable().evaluate().isNotEmpty &&
          find.text('开始朗读').hitTestable().evaluate().isNotEmpty &&
          _visibleSpeechView(tester).text == second,
    );
    expect(_visibleSpeechView(tester).text, second);
    expect(speech.status, ReaderSpeechStatus.idle);
    expect(sent, [first]);

    await _openBilingualVoiceRequest(tester, alternating: false);
    expect(find.text('1 段 · 已缓存 0 段'), findsOneWidget);
    expect(sent, [first]);
    await _tapSpeechText(tester, '确认并朗读');
    await _expectAdoptedSpeech(tester, speech, second, second);
    expect(sent, [first, second]);
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, requests);
  } finally {
    PerformanceCounters.enabled = counting;
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _openNativeAdoptedSpeech(
  WidgetTester tester,
  AppServices services,
  Book book,
  List<BookChapter> chapters,
) async {
  await _mountReader(
    tester,
    services,
    book,
    chapters.first,
    chapters: chapters,
  );
  await _openNativeAdoptedTranslations(tester);
  await _tapSpeechText(tester, '双语朗读');
  await _until(
    tester,
    () => find.text('开始朗读').hitTestable().evaluate().isNotEmpty,
  );
}

ReaderViewport _visibleSpeechView(WidgetTester tester) => tester
    .widget<ReaderViewport>(find.byType(ReaderViewport).hitTestable().last);

Future<void> _expectAdoptedSpeech(
  WidgetTester tester,
  ReaderOfflineSpeech speech,
  String body,
  String spoken, {
  ReaderSpeechStatus status = ReaderSpeechStatus.playing,
}) => _until(
  tester,
  () {
    if (speech.status != status) return false;
    final views = find.byType(ReaderViewport).hitTestable().evaluate();
    if (views.isEmpty) return false;
    final view = views.last.widget as ReaderViewport;
    final range = speech.range;
    return view.text == body &&
        range != null &&
        view.highlight == range &&
        range.end <= body.length &&
        body.substring(range.start, range.end) == spoken;
  },
  failure: () =>
      speech.status == ReaderSpeechStatus.failed ? speech.message : null,
);
