part of 'epub_revision_test.dart';

const _epubQuestion = 'Which word appears twice?';
const _epubClaim = 'The second passage repeats the same word.';
const _readerQuestionInput = '关于当前正文的问题';
const _questionKindleFormats = [
  PublicationFormat.mobi,
  PublicationFormat.azw,
  PublicationFormat.azw3,
];

void _registerPublicationQuestionTests() {
  const windows = TargetPlatformVariant({TargetPlatform.windows});
  testWidgets(
    'the publication EPUB asks from its exact display and rejects a changed file',
    verifyPublicationEpubQuestion,
    skip: !Platform.isWindows,
    variant: windows,
  );
  for (final format in _questionKindleFormats) {
    testWidgets(
      'the publication ${format.name} cites the second identical passage',
      (tester) => verifyPublicationKindleQuestion(tester, format),
      skip: !Platform.isWindows,
      variant: windows,
    );
  }
  for (final format in [PublicationFormat.epub, ..._questionKindleFormats]) {
    testWidgets(
      'publication ${format.name} searches the declared range and cites another chapter',
      (tester) => verifyPublicationQuestionSearch(tester, format),
      skip: !Platform.isWindows,
      variant: windows,
    );
  }
}

Future<void> verifyPublicationEpubQuestion(WidgetTester tester) =>
    _verifyPublicationReflowQuestion(tester, PublicationFormat.epub);

Future<void> verifyPublicationKindleQuestion(
  WidgetTester tester,
  PublicationFormat format,
) => _verifyPublicationReflowQuestion(tester, format);

Future<void> _verifyPublicationReflowQuestion(
  WidgetTester tester,
  PublicationFormat format,
) async {
  final fixture = MobileAppFixture();
  final sent = <String>[];
  await tester.runAsync(
    () => fixture.initialize(
      configuredAssistant: BookConfiguredAssistant(
        completeLocally: (request, _, token) async {
          token.check();
          sent.add(request.jsonBody);
          return chatCompletionFixture(
            citedQuestionFixture([
              {
                'kind': 'source',
                'text': _epubClaim,
                'quote': _quote,
                'occurrence': 2,
              },
            ]),
          );
        },
      ),
    ),
  );
  addTearDown(() => _closeReader(tester, fixture, keepEvidence: false));
  final services = fixture.services;
  final source = File('${fixture.directory.path}/question.${format.name}');
  final original = _questionOriginal(format);
  final label = format.isKindle ? 'Kindle' : 'EPUB';
  await tester.runAsync(() async {
    await source.writeAsBytes(original);
    await _configurePublicationQuestion(services);
  });
  expect(services.books.kindAllowed(BookKind.text), isFalse);
  final counters = PerformanceCounters.enabled;
  PerformanceCounters.enabled = true;
  addTearDown(() => PerformanceCounters.enabled = counters);
  int requests() => PerformanceCounters.snapshot()['network.started'] ?? 0;
  final started = requests();
  final managed = await _openFromPublicationShelf(tester, fixture, source);
  final viewport = find.byType(EpubHtmlViewport);
  await fixture.waitFor(tester, () => viewport.evaluate().isNotEmpty);
  final text = tester.widget<EpubHtmlViewport>(viewport).source.text;
  expect(text.indexOf(_quote), lessThan(text.lastIndexOf(_quote)));
  await _openPublicationChapterQuestion(tester, fixture, label);
  final review = await _previewPublicationQuestion(
    tester,
    fixture,
    _epubQuestion,
  );
  expect(_publicationQuestionMaterial(review)['sourceText'], text);
  expect(sent, isEmpty);
  await _routeTap(tester, fixture, find.text('确认执行一次'));
  await _routeTap(tester, fixture, find.text('查看原文出处'));
  final start = text.lastIndexOf(_quote);
  await fixture.waitFor(
    tester,
    () =>
        viewport.evaluate().isNotEmpty &&
        tester.widget<EpubHtmlViewport>(viewport).highlight ==
            (start: start, end: start + _quote.length),
  );
  await _routeTap(tester, fixture, find.text('返回问答'));
  await fixture.waitFor(
    tester,
    () => find.text(_epubClaim).evaluate().isNotEmpty,
  );
  expect(find.text(_epubQuestion), findsOneWidget);
  expect(sent, [review]);
  await _verifyPublicationQuestionGuard(
    tester,
    fixture,
    managed,
    original,
    label,
  );
  expect(sent, [review]);
  expect(await tester.runAsync(source.readAsBytes), original);
  expect(await tester.runAsync(managed.readAsBytes), original);
  expect(requests(), started);
  // The isolated shelf uses the same module sync that ProductApp wires to settings.
  await tester.runAsync(() async {
    await services.settings.update({'publicationsEnabled': false});
    await services.syncPublicationModule();
  });
  await fixture.waitFor(tester, () => find.text('章节问答').evaluate().isEmpty);
  final marker = format.isKindle
      ? 'ZP_PUBLICATION_KINDLE_QUESTION_VERIFIED format=${format.name}'
      : 'ZP_PUBLICATION_EPUB_QUESTION_VERIFIED';
  debugPrintSynchronously(
    '$marker selection=true occurrence=2 detachedNovels=true hashBlocked=true disabled=true requests=1',
  );
}

Future<void> _configurePublicationQuestion(AppServices services) async {
  await services.settings.update({'networkNovelsEnabled': false});
  await services.syncBookModules();
  await services.books.store.write(
    'books_reader_preferences',
    const ReaderPreferences(mode: ReaderTurnMode.scroll).toJson(),
  );
  final binding = ModelSceneBindings(services.modelServices);
  final service = await saveFixtureModel(
    services.modelServices,
    label: '出版问答夹具',
    endpoint: Uri.https('model-fixture.example', '/v1'),
  );
  await binding.assign(
    scene: ModelScene.question,
    previous: await binding.load(() {}),
    mode: ModelBindingMode.service,
    service: service,
    check: () {},
  );
}

Uint8List _questionOriginal(PublicationFormat format) {
  const markup =
      '<html><body><p>$_firstParagraph</p><p>$_paragraph</p></body></html>';
  return switch (format) {
    PublicationFormat.azw3 => sampleIndexedKindle(markup),
    PublicationFormat.azw ||
    PublicationFormat.mobi => sampleKindle(markup: markup),
    PublicationFormat.epub => _fixtureEpub(),
    _ => throw ArgumentError.value(format),
  };
}

Future<void> _openPublicationChapterQuestion(
  WidgetTester tester,
  MobileAppFixture fixture,
  String label,
) async {
  await _openPublicationReaderAction(tester, fixture, 'AI 问答');
  expect(find.textContaining('本次 $label 原文范围'), findsOneWidget);
  await _approvePublicationQuestion(tester, fixture);
}

Future<void> _openPublicationReaderAction(
  WidgetTester tester,
  MobileAppFixture fixture,
  String action,
) async {
  final menu = find.byTooltip('阅读菜单');
  if (menu.evaluate().isNotEmpty) await _routeTap(tester, fixture, menu);
  final compact = find.byTooltip('更多阅读操作');
  if (compact.evaluate().isNotEmpty) {
    await _routeTap(tester, fixture, compact);
    await _routeTap(tester, fixture, find.text(action));
  } else {
    await _routeTap(tester, fixture, find.byTooltip(action));
  }
}

Future<void> _approvePublicationQuestion(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  await _routeTap(tester, fixture, find.text('同意此用途'));
  await _routeTap(tester, fixture, find.text('准备模型请求'));
}

Future<String> _previewPublicationQuestion(
  WidgetTester tester,
  MobileAppFixture fixture,
  String question, {
  String inputLabel = _readerQuestionInput,
}) async {
  await _fillPublicationQuestionField(tester, fixture, inputLabel, question);
  await _routeTap(tester, fixture, find.text('预览请求'));
  final expansion = find.widgetWithText(ExpansionTile, '查看完整请求内容');
  await _routeTap(tester, fixture, expansion);
  final payload = find.descendant(
    of: expansion,
    matching: find.byType(SelectableText),
  );
  await fixture.waitFor(tester, () => payload.evaluate().length == 1);
  final reviewed = tester.widget<SelectableText>(payload).data!;
  await _routeTap(tester, fixture, expansion);
  return reviewed;
}

Future<void> _fillPublicationQuestionField(
  WidgetTester tester,
  MobileAppFixture fixture,
  String label,
  String text,
) async {
  final input = find.widgetWithText(TextField, label);
  await _routeTap(tester, fixture, input);
  final editor = tester.state<EditableTextState>(
    find.descendant(of: input, matching: find.byType(EditableText)),
  );
  editor.userUpdateTextEditingValue(
    TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    ),
    SelectionChangedCause.keyboard,
  );
  await tester.pump();
}

Future<void> _verifyPublicationQuestionGuard(
  WidgetTester tester,
  MobileAppFixture fixture,
  File managed,
  Uint8List original,
  String label,
) async {
  final policy = fixture.services.externalSharingPolicy;
  final target = policy.consents.singleWhere(
    (item) => item.purpose == ExternalSharingPurpose.questionAnswering,
  );
  await tester.runAsync(() => policy.setConsent(target, false));
  await fixture.waitFor(tester, () => find.text('章节问答').evaluate().isEmpty);
  expect(find.text(_epubClaim), findsNothing);
  await _selectForRevision(tester, acrossParagraphs: false);
  await _routeTap(tester, fixture, find.text('选区问答'));
  expect(find.textContaining('本次 $label 选区'), findsOneWidget);
  await _approvePublicationQuestion(tester, fixture);
  final reviewed = await _previewPublicationQuestion(
    tester,
    fixture,
    'What is selected?',
  );
  expect(_publicationQuestionMaterial(reviewed)['sourceText'], _quote);
  try {
    await tester.runAsync(() => managed.writeAsBytes([...original, 0x20]));
    await _routeTap(tester, fixture, find.text('确认执行一次'));
    await fixture.waitFor(
      tester,
      () => find.textContaining('原件的摘要已变化').evaluate().isNotEmpty,
    );
  } finally {
    await tester.runAsync(() => managed.writeAsBytes(original));
  }
}

Map _publicationQuestionMaterial(String wire) {
  final json = jsonDecode(wire) as Map;
  final content = (json['messages'] as List).last['content'] as String;
  return jsonDecode(
        content
            .split('\n')
            .singleWhere((line) => line.startsWith('{"question":')),
      )
      as Map;
}
