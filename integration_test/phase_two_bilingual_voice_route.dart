part of 'phase_two_local_voice_test.dart';

const _bilingualLead = 'The boat is by the pier';
const _bilingualOriginal = '$_bilingualLead🙂.';
const _bilingualTranslated = '小船靠近了。';
const _earlierTranslation = '港口的灯亮了。';
const _bilingualBody = '$_bilingualOriginal\n\n$_bilingualOriginal';

Future<void> _configuredBilingualSpeech(WidgetTester tester) {
  const protocol = ModelServiceProtocol.azureSpeech;
  final http = _nativeVoiceHttp(protocol, milliseconds: 1900);
  return http.run(() => _checkBilingualSpeech(tester, http, protocol));
}

Future<void> _checkBilingualSpeech(
  WidgetTester tester,
  ModelHttpFixture http,
  ModelServiceProtocol protocol,
) async {
  final root = await Directory.systemTemp.createTemp('bilingual-voice-native-');
  final calls = http.sent;
  final services = await AppServices.create(dataDirectory: root);
  final previous = PerformanceCounters.enabled;
  try {
    final (book, chapter) = await _configureNativeVoice(
      services,
      body: _bilingualBody,
      protocol: protocol,
    );
    await _adoptSpeechFixture(services, book, chapter, _bilingualTranslated);
    await _openSelectedBilingualSpeech(tester, services, book, chapter);
    ReaderViewport view() =>
        tester.widget<ReaderViewport>(find.byType(ReaderViewport).last);
    expect(view().text, '$_earlierTranslation\n\n$_bilingualTranslated');
    final speech = services.readerSpeech;
    PerformanceCounters.enabled = true;
    final before = PerformanceCounters.snapshot()['network.started'] ?? 0;
    await _openBilingualVoiceRequest(tester, alternating: false);
    expect(find.text('1 段 · 已缓存 0 段'), findsOneWidget);
    expect(http.opened, isEmpty);
    await _tapSpeechText(tester, '确认并朗读');
    await _playing(tester, speech);
    _expectNativeVoiceRequests(calls, protocol, [_bilingualTranslated]);
    final secondTarget = _earlierTranslation.length + 2;
    expect(
      speech.range,
      TextRange(
        start: secondTarget,
        end: secondTarget + _bilingualTranslated.length,
      ),
    );
    await _until(tester, () => speech.status == ReaderSpeechStatus.idle);

    await _tapSpeechText(tester, '原译按段交替');
    const prefix = '$_bilingualOriginal\n\n$_earlierTranslation\n\n';
    expect(view().text, '$prefix$_bilingualOriginal\n\n$_bilingualTranslated');
    await _openBilingualVoiceRequest(tester, alternating: true);
    expect(find.text('3 段 · 已缓存 1 段'), findsOneWidget);
    expect(calls, hasLength(1));
    await _tapSpeechText(tester, '确认并朗读');
    await _playing(tester, speech);
    expect(
      speech.range,
      TextRange(
        start: prefix.length,
        end: prefix.length + _bilingualLead.length,
      ),
    );
    await _until(
      tester,
      () =>
          speech.range?.start == prefix.length + _bilingualLead.length &&
          speech.status == ReaderSpeechStatus.playing,
    );
    final offset = prefix.length + _bilingualOriginal.length + 2;
    final translatedRange = TextRange(
      start: offset,
      end: offset + _bilingualTranslated.length,
    );
    await _until(
      tester,
      () =>
          view().highlight == translatedRange &&
          speech.range == translatedRange,
    );
    _expectNativeVoiceRequests(calls, protocol, [
      _bilingualTranslated,
      _bilingualLead,
      '🙂.',
    ]);
    await _until(tester, () => speech.status == ReaderSpeechStatus.idle);

    await _replaceAdoptedDuringReplay(tester, services, book, chapter);
    expect(calls, hasLength(3));
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, before + 3);
  } finally {
    PerformanceCounters.enabled = previous;
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _replaceAdoptedDuringReplay(
  WidgetTester tester,
  AppServices services,
  Book book,
  BookChapter chapter,
) async {
  final speech = services.readerSpeech;
  await _openBilingualVoiceRequest(tester, alternating: true);
  expect(find.text('3 段 · 已缓存 3 段'), findsOneWidget);
  await _tapSpeechText(tester, '播放缓存');
  await _playing(tester, speech);
  await _adoptSpeechFixture(services, book, chapter, '小船正要靠岸。');
  await _until(tester, () => speech.status == ReaderSpeechStatus.idle);
  await tester.pump();
  final view = tester.widget<ReaderViewport>(find.byType(ReaderViewport).last);
  expect(view.highlight, isNull);
  await _tapSpeechText(tester, '开始朗读');
  await _tapSpeechText(tester, 'AI 朗读当前段');
  await _until(
    tester,
    () => find.text('已采用译文已变化，请重新打开译文').evaluate().isNotEmpty,
  );
  expect(find.text('准备模型请求'), findsNothing);
}

Future<void> _openSelectedBilingualSpeech(
  WidgetTester tester,
  AppServices services,
  Book book,
  BookChapter chapter,
) async {
  await _mountReader(tester, services, book, chapter);
  await _openNativeAdoptedTranslations(tester);
  await _tapSpeechText(tester, '第 1 段');
  final field = find.byType(TextField).hitTestable();
  await _until(tester, () => field.evaluate().length == 1);
  await tester.enterText(field, '2');
  await _tapSpeechText(tester, '前往段落');
  await _until(tester, () => find.text('第 2 段').evaluate().isNotEmpty);
  await _tapSpeechText(tester, '双语朗读');
  await _until(tester, () => find.text('开始朗读').evaluate().isNotEmpty);
}

Future<void> _openNativeAdoptedTranslations(WidgetTester tester) async {
  await _tapSpeech(tester, '阅读菜单');
  await _tapSpeech(tester, '标注与笔记');
  await _tapSpeechText(tester, '已采用译文');
}

Future<void> _selectedSystemSpeech(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp(
    'sapi-bilingual-position-',
  );
  final services = await AppServices.create(dataDirectory: root);
  final counting = PerformanceCounters.enabled;
  const selected =
      'The light marks the ferry stop. We can continue reading here.';
  try {
    final (book, chapter) = await _seedNativeVoiceBook(
      services,
      body: _bilingualBody,
    );
    await _adoptSpeechFixture(services, book, chapter, selected);
    final store = services.books.store;
    await store.vault.create('synthetic-sapi-private-sample');
    await store.moveToVault(book);
    await _openSelectedBilingualSpeech(tester, services, book, chapter);
    final speech = services.readerSpeech;
    PerformanceCounters.enabled = true;
    final before = PerformanceCounters.snapshot()['network.started'] ?? 0;
    await _tapSpeechText(tester, '开始朗读');
    await _playing(tester, speech);
    final range = speech.range!;
    expect(range.start, _earlierTranslation.length + 2);
    final view = tester.widget<ReaderViewport>(
      find.byType(ReaderViewport).last,
    );
    expect(
      view.text.substring(range.start, range.end),
      'The light marks the ferry stop.',
    );
    store.vault.lock();
    await _until(
      tester,
      () =>
          speech.status == ReaderSpeechStatus.idle &&
          find.text('开始朗读').evaluate().isEmpty,
    );
    expect(speech.range, isNull);
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, before);
  } finally {
    PerformanceCounters.enabled = counting;
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _adoptSpeechFixture(
  AppServices services,
  Book book,
  BookChapter chapter,
  String translated, {
  String language = '简体中文',
}) async {
  final books = services.books;
  final snapshot = await BookReadingSnapshotReader(
    books,
  ).read(book, chapter, CancellationToken());
  final anchors = snapshot.chapter
      .blocks(BookReadingAssistant.chapterBlockLength)
      .toList();
  await BookAdoptedTranslations(books).adopt(
    book: book,
    chapter: chapter,
    snapshot: snapshot,
    language: language,
    translated: [
      for (final (index, anchor) in anchors.indexed)
        (
          original: anchor,
          translated: index == 0 && anchors.length > 1
              ? _earlierTranslation
              : translated,
          index: index,
          total: anchors.length,
        ),
    ],
    check: () {},
  );
}

Future<void> _openBilingualVoiceRequest(
  WidgetTester tester, {
  required bool alternating,
}) async {
  await _tapSpeechText(tester, '开始朗读');
  await _tapSpeechText(tester, 'AI 朗读当前段');
  final consent = find.text('同意此用途').hitTestable();
  final prepare = find.text('准备模型请求').hitTestable();
  await _until(
    tester,
    () => consent.evaluate().isNotEmpty || prepare.evaluate().isNotEmpty,
  );
  expect(find.textContaining(alternating ? '原译交替范围' : '译文范围'), findsOneWidget);
  expect(find.text('检查用途'), findsNothing);
  if (consent.evaluate().isNotEmpty) await tester.tap(consent);
  await _tapSpeechText(tester, '准备模型请求');
  await _tapSpeechText(tester, '预览语音请求');
  await _until(
    tester,
    () => find.textContaining('本次最多新增').evaluate().isNotEmpty,
  );
}
