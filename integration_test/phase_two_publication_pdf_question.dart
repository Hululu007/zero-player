part of 'phase_two_publication_pdf_revision_test.dart';

const _pdfQuestionQuote = 'TWIN';
const _pdfQuestionAnswer = 'The second item is marked TWIN.';
const _pdfQuestionText = 'What does the second item say?';
const _pdfQuestionField = '关于当前正文的问题';

void _registerPdfQuestionTests() {
  const scenario = String.fromEnvironment('PDF_QUESTION_SCENARIO');
  bool skip(String name) =>
      !Platform.isWindows || (scenario.isNotEmpty && scenario != name);
  testWidgets(
    'publication PDF questions use the exact page or selection and paint the second occurrence',
    _verifyPdfQuestion,
    skip: skip('page'),
  );
  testWidgets(
    'publication PDF searches the declared pages and cites another page',
    _verifyPdfQuestionSearch,
    skip: skip('search'),
  );
  testWidgets(
    'publication PDF questions explain disabled copy permissions before extracting a scope',
    (tester) => _verifyPdfQuestionUnavailable(
      tester,
      sampleCopyRestrictedPdf(),
      copying: false,
      reason: '此 PDF 禁止复制文字，无法用于问答',
    ),
    skip: skip('restricted'),
  );
  testWidgets(
    'an image-only publication PDF explains that the page has no text for questioning',
    (tester) => _verifyPdfQuestionUnavailable(
      tester,
      sampleImageOnlyPdf(),
      copying: true,
      reason: '此页没有可用于问答的文字',
    ),
    skip: skip('image'),
  );
}

Future<void> _verifyPdfQuestion(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp(
    'publication-pdf-question-',
  );
  final sent = <String>[];
  final services = AppServices.scoped(
    root,
    AppDatabase.memory(),
    configuredBookAssistant: BookConfiguredAssistant(
      completeLocally: (request, _, token) async {
        token.check();
        sent.add(request.jsonBody);
        return chatCompletionFixture(
          citedQuestionFixture([
            {
              'kind': 'source',
              'text': _pdfQuestionAnswer,
              'quote': _pdfQuestionQuote,
              'occurrence': 2,
            },
          ]),
        );
      },
    ),
  );
  final original = samplePrintingRestrictedPdf();
  final input = await File('${root.path}/Manual.PDF').writeAsBytes(original);
  final counters = PerformanceCounters.enabled;
  try {
    await _bindPdfQuestion(services);
    PerformanceCounters.enabled = true;
    int requests() => PerformanceCounters.snapshot()['network.started'] ?? 0;
    final began = requests();
    await _openReader(tester, services, input);
    final reader = tester.widget<RichReaderPage>(find.byType(RichReaderPage));
    final viewer = tester.widget<PdfViewer>(find.byType(PdfViewer)).controller!;
    await _until(
      tester,
      () =>
          viewer.isReady && viewer.textSelectionDelegate.isTextSelectionEnabled,
    );
    expect(viewer.document.permissions!.permissions & (1 << 2), 0);
    expect(viewer.textSelectionDelegate.isTextSelectionEnabled, isTrue);
    await viewer.goToPage(pageNumber: 2, duration: Duration.zero);
    await _until(tester, () => viewer.pageNumber == 2);
    await _openPdfQuestionMenu(tester);
    await _approvePdfQuestion(tester, '本次 PDF 页内原文');
    final review = await _previewPdfQuestion(tester, _pdfQuestionText);
    final loaded = await viewer.pages[1].waitForLoaded(
      timeout: const Duration(seconds: 10),
    );
    expect(loaded, isNotNull);
    final page = await loaded!.loadStructuredText();
    expect(page.fullText, contains('TWIN marks the early stop'));
    expect(page.fullText, contains('TWIN marks the later stop'));
    expect(_pdfQuestionMaterial(review)['sourceText'], page.fullText);
    expect(sent, isEmpty);
    await _tapPdf(tester, find.text('确认执行一次'));
    await _tapPdf(tester, find.text('查看原文出处'));
    await _until(tester, () => find.text('已定位本条出处').evaluate().isNotEmpty);
    _expectPdfQuestionHighlight(tester, viewer, page);
    await _tapPdf(tester, find.text('返回问答'));
    await _until(
      tester,
      () => find.text(_pdfQuestionAnswer).evaluate().isNotEmpty,
    );
    expect(find.text(_pdfQuestionText), findsOneWidget);
    expect(sent, [review]);
    await _verifyPdfSelectionQuestion(
      tester,
      services,
      viewer,
      reader.file,
      original.length,
    );
    expect(sent, [review]);
    expect(await input.readAsBytes(), original);
    expect(await reader.file.readAsBytes(), original);
    expect(requests(), began);
    debugPrintSynchronously(
      'ZP_PUBLICATION_PDF_QUESTION_VERIFIED page=2 occurrence=2 selection=true hashBlocked=true returned=true requests=1',
    );
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await services.close();
    await root.delete(recursive: true);
    PerformanceCounters.enabled = counters;
  }
}

Future<void> _bindPdfQuestion(AppServices services) async {
  await services.settings.load();
  await services.supervision.load();
  await services.settings.update({'networkNovelsEnabled': false});
  await services.syncBookModules();
  expect(services.books.kindAllowed(BookKind.text), isFalse);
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

void _expectPdfQuestionHighlight(
  WidgetTester tester,
  PdfViewerController viewer,
  PdfPageText text,
) {
  final widget = tester.widget<PdfViewer>(find.byType(PdfViewer));
  List<Rect> painted(int pageNumber) {
    final canvas = TestRecordingCanvas();
    final page = viewer.pages[pageNumber - 1];
    final pageRect = viewer.layout.pageLayouts[pageNumber - 1];
    for (final paint in widget.params.pagePaintCallbacks ?? const []) {
      paint(canvas, pageRect, page);
    }
    return [
      for (final record in canvas.invocations)
        if (record.invocation.memberName == #drawRect)
          record.invocation.positionalArguments.first as Rect,
    ];
  }

  final start = text.fullText.lastIndexOf(_pdfQuestionQuote);
  expect(start, greaterThan(text.fullText.indexOf(_pdfQuestionQuote)));
  final citation = PdfPageTextRange(
    pageText: text,
    start: start,
    end: start + _pdfQuestionQuote.length,
  );
  final pageRect = viewer.layout.pageLayouts[1];
  final expected = citation
      .enumerateFragmentBoundingRects()
      .map(
        (part) => part.bounds
            .toRect(page: viewer.pages[1], scaledPageSize: pageRect.size)
            .shift(pageRect.topLeft),
      )
      .where((rect) => !rect.isEmpty)
      .toList();
  expect(expected, isNotEmpty);
  expect(painted(2), expected);
  expect(painted(1), isEmpty);
  expect(viewer.visibleRect.overlaps(expected.first), isTrue);
}

Future<void> _verifyPdfSelectionQuestion(
  WidgetTester tester,
  AppServices services,
  PdfViewerController viewer,
  File file,
  int originalBytes,
) async {
  final policy = services.externalSharingPolicy;
  final target = policy.consents.singleWhere(
    (item) => item.purpose == ExternalSharingPurpose.questionAnswering,
  );
  await policy.setConsent(target, false);
  await _until(tester, () => find.text('章节问答').evaluate().isEmpty);
  await tester.pumpAndSettle();
  expect(find.text(_pdfQuestionAnswer), findsNothing);
  await selectDesktopPdfText(
    tester,
    viewer,
    _pdfQuestionQuote,
    pageNumber: 2,
    lastOccurrence: true,
  );
  await _openPdfQuestionMenu(tester, selected: true);
  await _approvePdfQuestion(tester, '本次 PDF 选区');
  final review = await _previewPdfQuestion(tester, 'What was selected?');
  expect(_pdfQuestionMaterial(review)['sourceText'], _pdfQuestionQuote);
  final mutation = await file.open(mode: FileMode.append);
  try {
    await mutation.writeByte(0x20);
    await mutation.flush();
    await _tapPdf(tester, find.text('确认执行一次'));
    await _until(
      tester,
      () => find.textContaining('原件的摘要已变化').evaluate().isNotEmpty,
    );
  } finally {
    await mutation.truncate(originalBytes);
    await mutation.close();
  }
}

Future<void> _openPdfQuestionMenu(
  WidgetTester tester, {
  bool selected = false,
  bool search = false,
}) async {
  final compact = find.byTooltip('更多阅读操作');
  final label = search ? '检索正文问答' : (selected ? '选区问答' : 'AI 问答');
  if (compact.hitTestable().evaluate().isEmpty &&
      find.byTooltip(label).hitTestable().evaluate().isEmpty) {
    await _tapPdf(tester, find.byTooltip('阅读菜单'));
  }
  if (compact.hitTestable().evaluate().isNotEmpty) {
    await _tapPdf(tester, compact);
    await _tapPdf(tester, find.text(label));
  } else {
    await _tapPdf(tester, find.byTooltip(label));
  }
}

Future<void> _approvePdfQuestion(WidgetTester tester, String scope) async {
  await _until(tester, () => find.textContaining(scope).evaluate().isNotEmpty);
  expect(find.text('第 2 页'), findsWidgets);
  await _tapPdf(tester, find.text('同意此用途'));
  await _tapPdf(tester, find.text('准备模型请求'));
}

Future<String> _previewPdfQuestion(
  WidgetTester tester,
  String question, {
  String inputLabel = _pdfQuestionField,
}) async {
  await _fillPdfField(
    tester,
    find.widgetWithText(TextField, inputLabel),
    question,
  );
  await _tapPdf(tester, find.text('预览请求'));
  final details = find.widgetWithText(ExpansionTile, '查看完整请求内容');
  await _until(tester, () => details.evaluate().isNotEmpty);
  await tester.ensureVisible(details);
  await _tapPdf(tester, details);
  final payload = find.descendant(
    of: details,
    matching: find.byType(SelectableText),
  );
  await _until(tester, () => payload.evaluate().length == 1);
  final reviewed = tester.widget<SelectableText>(payload).data!;
  await tester.ensureVisible(details);
  await _tapPdf(tester, details);
  return reviewed;
}

Map _pdfQuestionMaterial(String wire) {
  final body = jsonDecode(wire) as Map;
  final content = (body['messages'] as List).last['content'] as String;
  return jsonDecode(
        content
            .split('\n')
            .singleWhere((line) => line.startsWith('{"question":')),
      )
      as Map;
}

Future<void> _verifyPdfQuestionUnavailable(
  WidgetTester tester,
  List<int> bytes, {
  required bool copying,
  required String reason,
}) async {
  final root = await Directory.systemTemp.createTemp(
    'publication-pdf-question-limit-',
  );
  var calls = 0;
  final services = AppServices.scoped(
    root,
    AppDatabase.memory(),
    configuredBookAssistant: BookConfiguredAssistant(
      completeLocally: (_, _, _) async {
        calls++;
        throw StateError('An unavailable page tried to use a model');
      },
    ),
  );
  try {
    debugPrintSynchronously(
      'ZP_PUBLICATION_PDF_UNAVAILABLE_SETUP copying=$copying',
    );
    await _bindPdfQuestion(services);
    debugPrintSynchronously(
      'ZP_PUBLICATION_PDF_UNAVAILABLE_IMPORT copying=$copying',
    );
    final input = await File('${root.path}/Manual.PDF').writeAsBytes(bytes);
    await _openReader(tester, services, input);
    final viewer = tester.widget<PdfViewer>(find.byType(PdfViewer)).controller!;
    await _until(tester, () => viewer.isReady);
    await tester.pumpAndSettle();
    expect(viewer.textSelectionDelegate.isTextSelectionEnabled, copying);
    await _openPdfQuestionMenu(tester);
    await _until(tester, () => find.text(reason).evaluate().isNotEmpty);
    expect(find.text('准备模型请求'), findsNothing);
    expect(find.text('选区问答'), findsNothing);
    await _openPdfQuestionMenu(tester, search: true);
    if (copying) {
      await _searchPdfQuestionPages(tester);
      await _until(
        tester,
        () => find.text('范围内没有可用于问答的文字').evaluate().isNotEmpty,
      );
    } else {
      await _until(tester, () => find.text(reason).evaluate().isNotEmpty);
      expect(find.widgetWithText(TextField, '最后读完的页码'), findsNothing);
    }
    expect(find.text('准备模型请求'), findsNothing);
    expect(calls, 0);
    debugPrintSynchronously(
      'ZP_PUBLICATION_PDF_QUESTION_UNAVAILABLE copying=$copying requests=0',
    );
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await services.close();
    await root.delete(recursive: true);
  }
}
