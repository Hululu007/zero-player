part of 'phase_two_local_voice_test.dart';

const _awayOriginal =
    'The lighthouse keeper watched the last ferry cross the river and pass the northern pier 🙂. '
    'The keeper checked every light on the eastern shore before walking back to the ferry station 🙂.';

Future<void> _systemSpeechLeavesReader(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('reader-sapi-away-');
  final services = await AppServices.create(dataDirectory: root);
  try {
    final (book, _) = await _seedNativeVoiceBook(services, body: _awayOriginal);
    await _mountVoiceShelf(tester, services);
    await _openVoiceBook(tester, book);
    await _startNarration(tester);
    final speech = services.readerSpeech;
    await _playing(tester, speech);
    await _popVoicePage(tester, find.byType(BookReaderPage));
    await _until(tester, () => speech.status == ReaderSpeechStatus.idle);
    expect(_miniStop, findsNothing);

    await _popVoicePage(tester, find.byType(BookDetailPage));
    await _openVoiceBook(tester, book);
    await _startNarration(tester);
    await _playing(tester, speech);
    final sentence = speech.range;
    expect(sentence, isNotNull);
    await _tapSpeech(tester, '定时停止');
    await _tapSpeechText(tester, '15 分钟后');
    final deadline = speech.stopAt;
    await _tapSpeech(tester, '离页继续朗读');
    await _until(tester, () => _miniStop.evaluate().isNotEmpty);
    await _until(tester, () => find.byType(BookReaderPage).evaluate().isEmpty);
    expect(speech.playing, isTrue);
    expect(speech.range, sentence);
    expect(speech.stopAt, deadline);
    await _expectSpeechTray(tester, registered: true);

    await _popVoicePage(tester, find.byType(BookDetailPage));
    await _until(
      tester,
      () => find.text('书架').hitTestable().evaluate().isNotEmpty,
    );
    expect(_miniStop, findsOneWidget);
    await _tapSpeech(tester, '下一句');
    await _until(tester, () => speech.playing && speech.hasPrevious);
    await _tapSpeech(tester, '暂停朗读');
    await _until(tester, () => speech.status == ReaderSpeechStatus.paused);
    await _tapSpeech(tester, '继续朗读');
    await _until(tester, () => speech.playing && speech.hasPrevious);
    await services.pauseAudioForVideo();
    await _until(tester, () => _miniStop.evaluate().isEmpty);
    expect(speech.interruption, ReaderSpeechInterruption.otherPlayback);
    expect(speech.range, isNull);
    await _expectSpeechTray(tester, registered: false);

    await _openVoiceBook(tester, book);
    await _startNarration(tester);
    await _playing(tester, speech);
    await _tapSpeech(tester, '离页继续朗读');
    await _until(tester, () => speech.active);
    await services.settings.update({'networkNovelsEnabled': false});
    await _until(
      tester,
      () => !speech.active && speech.status == ReaderSpeechStatus.idle,
    );
    expect(speech.interruption, ReaderSpeechInterruption.access);
    await _expectSpeechTray(tester, registered: false);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _privateSpeechLeavesReader(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('private-bilingual-away-');
  final services = AppServices.scoped(root, AppDatabase.memory());
  const password = 'synthetic-speech-away-fixture';
  try {
    await services.supervision.load();
    final (book, chapter) = await _seedNativeVoiceBook(
      services,
      body: _awayOriginal,
    );
    await _adoptSpeechFixture(
      services,
      book,
      chapter,
      _awayOriginal,
      language: '英语',
    );
    final vault = services.books.store.vault;
    await vault.create(password);
    await services.books.store.moveToVault(book);
    await _mountVoiceShelf(tester, services);
    await _tapSpeechText(tester, '全部书籍');
    await _tapSpeechText(tester, '私密书架');
    final passwordField = find.byType(TextField).hitTestable();
    await _until(
      tester,
      () =>
          find.text('进入私密书架').hitTestable().evaluate().isNotEmpty &&
          passwordField.evaluate().length == 1,
    );
    await tester.enterText(passwordField, password);
    await _tapSpeechText(tester, '解锁');
    await _openVoiceBook(tester, book);
    await _openNativeAdoptedTranslations(tester);
    await _tapSpeechText(tester, '双语朗读');
    await _tapSpeechText(tester, '开始朗读');
    final speech = services.readerSpeech;
    await _playing(tester, speech);
    await _tapSpeech(tester, '暂停朗读');
    await _until(tester, () => speech.status == ReaderSpeechStatus.paused);
    await _tapSpeech(tester, '离页继续朗读');
    await _until(
      tester,
      () => speech.active && _miniStop.evaluate().isNotEmpty,
      failure: () {
        final messages = find
            .descendant(of: find.byType(SnackBar), matching: find.byType(Text))
            .evaluate()
            .map((node) => (node.widget as Text).data)
            .whereType<String>();
        return messages.isEmpty ? null : messages.join(' / ');
      },
    );
    expect(speech.title, '私密朗读');
    expect(speech.status, ReaderSpeechStatus.paused);
    expect(
      find.descendant(
        of: find.byType(ReaderSpeechMiniPlayer),
        matching: find.textContaining(book.title),
      ),
      findsNothing,
    );
    final resume = find.descendant(
      of: find.byType(ReaderSpeechMiniPlayer),
      matching: find.byTooltip('继续朗读'),
    );
    await tester.tap(resume);
    await _until(tester, () => speech.playing);
    services.lockOpenBookVault();
    await _until(
      tester,
      () =>
          speech.status == ReaderSpeechStatus.idle &&
          _miniStop.evaluate().isEmpty,
    );
    expect(speech.title, isEmpty);
    expect(speech.range, isNull);
    expect(speech.interruption, ReaderSpeechInterruption.access);
    expect(_miniStop, findsNothing);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _localSpeechLeavesReader(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('cached-clips-away-');
  final provider = FakeBookSpeechProvider(
    render: (_, _) async => sampleSpeechWave(milliseconds: 8500),
  );
  final services = await _library(root, provider);
  const first = '第一句话🙂。';
  const second = '第二句话。';
  final previous = PerformanceCounters.enabled;
  try {
    final (book, chapter) = await _seedNativeVoiceBook(
      services,
      body: '$first$second',
    );
    await _mountVoiceShelf(tester, services);
    await _openVoiceBook(tester, book);
    PerformanceCounters.enabled = true;
    final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;
    await _startNarration(tester);
    await _chooseLocal(tester);
    final speech = services.readerSpeech;
    await _playing(tester, speech);
    expect(provider.calls, [first]);
    await _tapSpeech(tester, '离页继续朗读');
    await _until(tester, () => _miniStop.evaluate().isNotEmpty);
    expect(provider.calls, [first]);
    await _tapSpeech(tester, '下一句');
    await _until(
      tester,
      () => speech.playing && speech.hasPrevious && provider.calls.length == 2,
    );
    expect(provider.calls, [first, second]);
    await _saveNativeVoiceText(services, book, chapter, '正文已更新。');
    await _until(tester, () => speech.status == ReaderSpeechStatus.idle);
    expect(speech.interruption, ReaderSpeechInterruption.access);
    expect(provider.calls, [first, second]);
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, requests);
  } finally {
    PerformanceCounters.enabled = previous;
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    await root.delete(recursive: true);
  }
}

Finder get _miniStop => find.descendant(
  of: find.byType(ReaderSpeechMiniPlayer),
  matching: find.byTooltip('停止朗读'),
);

Future<void> _mountVoiceShelf(WidgetTester tester, AppServices services) async {
  await services.settings.load();
  await services.supervision.load();
  await services.installationAccess.finishIntroduction();
  await services.settings.update({
    'appHome': '/reading',
    'navigationGuideSeen': true,
    'recommendation': 'off',
    'startFullscreen': false,
    'backgroundProbe': false,
    'bookSiteAutoCheck': false,
    'publicationAutomaticImport': false,
    'cinemaEnabled': false,
    'liveEnabled': false,
    'radioEnabled': false,
    'musicEnabled': false,
    'networkComicsEnabled': false,
    'networkAudiobooksEnabled': false,
  });
  await services.books.ensureCatalog();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [servicesProvider.overrideWithValue(services)],
      child: const ProductApp(),
    ),
  );
  await _tapSpeechText(tester, '书架');
}

Future<void> _openVoiceBook(WidgetTester tester, Book book) async {
  await _tapSpeechText(tester, book.title);
  await _startVoiceFromDetail(tester);
}

Future<void> _startVoiceFromDetail(WidgetTester tester) async {
  await _tapSpeech(tester, '回到作品简介');
  await tester.pumpAndSettle();
  final start = find
      .byWidgetPredicate(
        (widget) =>
            widget is Text && (widget.data == '开始阅读' || widget.data == '继续阅读'),
      )
      .hitTestable();
  await _until(tester, () => start.evaluate().length == 1);
  await tester.tap(start);
  await _until(
    tester,
    () => find.byType(ReaderViewport).hitTestable().evaluate().isNotEmpty,
  );
}

Future<void> _startNarration(WidgetTester tester) async {
  await _tapSpeech(tester, '阅读菜单');
  await _tapSpeech(tester, '从当前位置朗读');
}

Future<void> _popVoicePage(WidgetTester tester, Finder page) async {
  final current = page.hitTestable();
  await _until(tester, () => current.evaluate().length == 1);
  Navigator.of(tester.element(current)).pop();
  await tester.pumpAndSettle();
}

Future<void> _expectSpeechTray(
  WidgetTester tester, {
  required bool registered,
}) async {
  const tray = MethodChannel('zero_player/radio_tray');
  for (var attempt = 0; attempt < 60; attempt++) {
    final status = await tray.invokeMapMethod<String, bool>('status');
    if (status?['registered'] == registered) return;
    await tester.pump(const Duration(milliseconds: 30));
    await Future<void>.delayed(const Duration(milliseconds: 30));
  }
  fail('Windows tray registration did not reach $registered');
}
