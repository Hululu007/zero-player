part of 'phase_two_publication_pdf_revision_test.dart';

Future<void> _verifyPdfQuestionSearch(WidgetTester tester) async {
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
              'chapter': 2,
              'quote': _pdfQuestionQuote,
              'occurrence': 2,
            },
          ]),
        );
      },
    ),
  );
  final counters = PerformanceCounters.enabled;
  try {
    final original = samplePrintingRestrictedPdf();
    final input = await File('${root.path}/Manual.PDF').writeAsBytes(original);
    await _bindPdfQuestion(services);
    PerformanceCounters.enabled = true;
    final requests = PerformanceCounters.snapshot()['network.started'];
    await _openReader(tester, services, input);
    final reader = tester.widget<RichReaderPage>(find.byType(RichReaderPage));
    final viewer = tester.widget<PdfViewer>(find.byType(PdfViewer)).controller!;
    await _until(tester, () => viewer.isReady && viewer.pageNumber == 1);
    await _openPdfQuestionMenu(tester, search: true);
    await _searchPdfQuestionPages(tester);
    await _until(
      tester,
      () => find.text('可检索 1 / 1 页 · 命中 0 页').evaluate().isNotEmpty,
    );
    expect(find.byType(CheckboxListTile), findsNothing);
    await _tapPdf(tester, find.text('整本离线'));
    await _tapPdf(tester, find.text('检索离线正文'));
    await _until(
      tester,
      () => find.text('可检索 2 / 2 页 · 命中 1 页').evaluate().isNotEmpty,
    );
    await _tapPdf(tester, find.widgetWithText(CheckboxListTile, '第 2 页'));
    await _tapPdf(tester, find.text('核对问答范围（已选 1 页）'));
    await _tapPdf(tester, find.text('同意此用途'));
    await _tapPdf(tester, find.text('准备模型请求'));
    final review = await _previewPdfQuestion(
      tester,
      _pdfQuestionText,
      inputLabel: '关于所选页面的问题',
    );
    final material = _pdfQuestionMaterial(review);
    final sources = material['sources'] as List;
    final loaded = await viewer.pages[1].waitForLoaded(
      timeout: const Duration(seconds: 10),
    );
    expect(loaded, isNotNull);
    final page = await loaded!.loadStructuredText();
    expect(material['sourceUnit'], 'page');
    expect(sources.single['chapter'], 2);
    expect(sources.single['text'], page.fullText);
    expect(viewer.pageNumber, 1);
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
    expect(await input.readAsBytes(), original);
    expect(await reader.file.readAsBytes(), original);
    expect(PerformanceCounters.snapshot()['network.started'], requests);
    debugPrintSynchronously(
      'ZP_PUBLICATION_PDF_CORPUS_QUESTION_VERIFIED cutoff=1 sources=1 cited=2 occurrence=2 returned=true requests=1',
    );
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await services.close();
    await root.delete(recursive: true);
    PerformanceCounters.enabled = counters;
  }
}

Future<void> _searchPdfQuestionPages(WidgetTester tester) async {
  await _fillPdfField(tester, find.widgetWithText(TextField, '最后读完的页码'), '1');
  await _fillPdfField(
    tester,
    find.widgetWithText(TextField, '检索关键词'),
    _pdfQuestionQuote,
  );
  await _tapPdf(tester, find.text('检索离线正文'));
}
