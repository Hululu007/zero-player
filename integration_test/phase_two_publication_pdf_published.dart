part of 'phase_two_publication_pdf_revision_test.dart';

const _publishedPdfName = 'OpenStax-Law-2e.pdf';
const _publishedPdfPage = 47;
const _publishedPdfPages = 164;
const _publishedPdfQuote = 'Learning';
const _publishedPdfReplacement = 'Review';
const _publishedPdfFact = '第 47 页是第 4 章导读。';

bool _registerPublishedPdfRoundTrip(
  IntegrationTestWidgetsFlutterBinding binding,
) {
  const path = String.fromEnvironment('PHASE_TWO_PUBLISHED_PDF_FILE');
  if (path.isEmpty) return false;
  if (Platform.isWindows) {
    setUpAll(
      () => binding.platformDispatcher.semanticsEnabledTestValue = false,
    );
    tearDownAll(binding.platformDispatcher.clearSemanticsEnabledTestValue);
  }
  testWidgets(
    'a published PDF keeps its original and branch history through offline shelf restore',
    (tester) => _verifyPublishedPdfRoundTrip(tester, File(path)),
    skip: !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 6)),
  );
  return true;
}

Future<void> _verifyPublishedPdfRoundTrip(
  WidgetTester tester,
  File original,
) async {
  const digest = String.fromEnvironment('PHASE_TWO_PUBLISHED_PDF_SHA256');
  expect(await _pdfDigest(original), digest);
  final root = await Directory.systemTemp.createTemp('publication-pdf-real-');
  final input = await original.copy(p.join(root.path, _publishedPdfName));
  final picker = _PdfBranchPicker(
    await Directory(p.join(root.path, 'output')).create(),
  );
  final previous = FileSelectorPlatform.instance;
  final counters = PerformanceCounters.enabled;
  FileSelectorPlatform.instance = picker;
  PerformanceCounters.enabled = true;
  final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;
  try {
    final source = await _publishedPdfLibrary(root, 'source');
    final String expectedPage;
    final String untouchedPage;
    final File managed;
    try {
      await _showPublishedPdfShelf(tester, source);
      picker.input = input;
      await _tapPdf(tester, find.text('本地导入'));
      await _until(tester, () => find.text('图书已入库').evaluate().isNotEmpty);
      final module = source.publications;
      final book = (await module.library.holdings()).single;
      managed = module.space.managedFile(book.digest, book.format);
      expect(await _pdfDigest(managed), digest);
      await _tapPdf(tester, find.widgetWithText(ListTile, book.edition.title));
      final viewer = await _jumpToPublishedPdf(tester);
      final page =
          (await viewer.pages[_publishedPdfPage - 1].loadStructuredText())
              .fullText;
      expect(_publishedPdfQuote.allMatches(page).length, 1);
      expectedPage = page.replaceFirst(
        _publishedPdfQuote,
        _publishedPdfReplacement,
      );
      untouchedPage =
          (await viewer.pages[_publishedPdfPage].loadStructuredText()).fullText;
      await _adoptAndSavePublishedPdf(tester, viewer);
      expect(await _pdfDigest(picker.edition), isNot(digest));
      debugPrintSynchronously('Published PDF: saved version 1 in PDF format');
      await _tapPdf(tester, find.text('关闭'));
      await _pdfBookAction(tester, '备份作品包');
      await _until(
        tester,
        () => find.text('已保存作品包').evaluate().isNotEmpty,
        attempts: 500,
      );
    } finally {
      await _closePublishedPdfLibrary(tester, source);
    }

    await input.delete();
    await managed.delete();
    expect([input.existsSync(), managed.existsSync()], [false, false]);
    picker.input = null;
    final restored = await _publishedPdfLibrary(root, 'restored');
    try {
      await _showPublishedPdfShelf(tester, restored);
      expect(await restored.publications.library.holdings(), isEmpty);
      await _tapPdf(tester, find.text('本地导入'));
      await _tapPdf(tester, find.widgetWithText(FilledButton, '恢复作品'));
      await _until(
        tester,
        () => find.text('图书已入库').evaluate().isNotEmpty,
        attempts: 500,
      );
      final holding = (await restored.publications.library.holdings()).single;
      expect(holding.digest, digest);
      await _pdfBookAction(tester, '导出图书文件');
      await _until(tester, picker.copy.existsSync, attempts: 500);
      expect(await _pdfDigest(picker.copy), digest);
      await _verifyPublishedPdfHistory(tester, expectedPage, untouchedPage);
    } finally {
      await _closePublishedPdfLibrary(tester, restored);
    }

    expect(await _pdfDigest(original), digest);
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, requests);
    expect(tester.takeException(), isNull);
    debugPrintSynchronously(
      'ZP_PUBLISHED_PDF_PASSED output=${picker.directory.path} original=$digest edition=${await _pdfDigest(picker.edition)} pages=$_publishedPdfPages',
    );
  } finally {
    FileSelectorPlatform.instance = previous;
    PerformanceCounters.enabled = counters;
  }
}

Future<void> _adoptAndSavePublishedPdf(
  WidgetTester tester,
  PdfViewerController viewer,
) async {
  await _selectPdfWord(
    tester,
    viewer,
    _publishedPdfPage - 1,
    _publishedPdfQuote,
  );
  await _applySelectedPdfText(
    tester,
    _publishedPdfQuote,
    _publishedPdfReplacement,
    create: true,
    adoptionAttempts: 1400,
  );
  debugPrintSynchronously('Published PDF: adopted the page edit');
  await _closePdfReader(tester);
  await _openPdfBranch(tester);
  await _setPdfFact(
    tester,
    subject: '第 4 章',
    property: '导读起页',
    content: _publishedPdfFact,
    version: 3,
  );
  debugPrintSynchronously('Published PDF: locked a fact in version 3');
  await _selectPublishedPdfVersion(tester, 1);
  final save = find.widgetWithText(FilledButton, '另存 PDF').hitTestable();
  bool ready() =>
      save.evaluate().length == 1 && tester.widget<FilledButton>(save).enabled;
  await _until(
    tester,
    ready,
    describe: () => 'The selected PDF version cannot be saved',
  );
  await _tapPdf(tester, save);
  final saved = find.text('已另存 PDF');
  await _until(
    tester,
    () => saved.evaluate().isNotEmpty || ready(),
    describe: () => 'Saving the selected PDF version did not finish',
    attempts: 1400,
  );
  expect(saved, findsOneWidget, reason: _pdfDraftMessages(tester).join(' | '));
}

Future<void> _verifyPublishedPdfHistory(
  WidgetTester tester,
  String expectedPage,
  String untouchedPage,
) async {
  await _openPdfBranch(tester);
  await _selectPublishedPdfVersion(tester, 1);
  await _tapPdf(tester, find.text('设定与提纲'));
  expect(find.textContaining(_publishedPdfFact), findsNothing);
  await _tapPdf(tester, find.text('关闭'));
  await _selectPublishedPdfVersion(tester, 3);
  await _tapPdf(tester, find.text('设定与提纲'));
  expect(find.textContaining(_publishedPdfFact).hitTestable(), findsOneWidget);
  expect(find.textContaining('已锁定').hitTestable(), findsOneWidget);
  await _tapPdf(tester, find.text('关闭'));
  await _tapPdf(tester, find.widgetWithText(FilledButton, '阅读此版本'));
  final viewer = await _jumpToPublishedPdf(tester);
  final reader = tester.widget<RichReaderPage>(find.byType(RichReaderPage));
  expect(reader.editionLabel, '$_pdfBranch · 版本 3');
  expect(
    (await viewer.pages[_publishedPdfPage - 1].loadStructuredText()).fullText,
    expectedPage,
  );
  expect(
    (await viewer.pages[_publishedPdfPage].loadStructuredText()).fullText,
    untouchedPage,
  );
}

Future<void> _selectPublishedPdfVersion(
  WidgetTester tester,
  int version,
) async {
  await _tapPdf(tester, find.byType(DropdownButton<String>));
  await _tapPdf(tester, find.text('版本 $version'));
  final dropdown = find.byType(DropdownButton<String>).hitTestable();
  await _until(tester, () {
    if (dropdown.evaluate().length != 1) return false;
    final selected = tester.widget<DropdownButton<String>>(dropdown);
    return selected.onChanged != null &&
        selected.items!.any(
          (item) =>
              item.value == selected.value &&
              (item.child as Text).data == '版本 $version',
        );
  }, describe: () => 'PDF version $version was not selected');
}

Future<PdfViewerController> _jumpToPublishedPdf(WidgetTester tester) async {
  final pdf = find.byType(PdfViewer).hitTestable();
  await _until(tester, () => pdf.evaluate().length == 1, attempts: 500);
  final viewer = tester.widget<PdfViewer>(pdf).controller!;
  await _until(
    tester,
    () => viewer.isReady && viewer.pages.length == _publishedPdfPages,
    attempts: 500,
  );
  final pageLabel = find.byTooltip('跳转页码');
  if (pageLabel.hitTestable().evaluate().isEmpty) {
    await tester.tapAt(tester.getCenter(pdf));
    await tester.pumpAndSettle();
  }
  await _tapPdf(tester, pageLabel);
  await _fillPdfField(tester, find.byType(TextField), '$_publishedPdfPage');
  await _tapPdf(tester, find.widgetWithText(FilledButton, '跳转'));
  await _until(
    tester,
    () => viewer.pageNumber == _publishedPdfPage,
    attempts: 500,
  );
  await viewer.goTo(
    viewer.calcMatrixForFit(pageNumber: _publishedPdfPage),
    duration: Duration.zero,
  );
  await tester.pumpAndSettle();
  return viewer;
}

Future<AppServices> _publishedPdfLibrary(Directory root, String name) async {
  final library = await Directory(p.join(root.path, name)).create();
  return AppServices.scoped(
    library,
    AppDatabase(File(p.join(library.path, 'library.sqlite'))),
  );
}

Future<void> _showPublishedPdfShelf(
  WidgetTester tester,
  AppServices services,
) async {
  await services.settings.load();
  await services.supervision.load();
  await services.publications.workflow.initialize();
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: PublicationsPage(
          module: services.publications,
          books: services.books,
          platform: services.platform,
          entry: PublicationPageEntry.library,
        ),
      ),
    ),
  );
}

Future<void> _closePublishedPdfLibrary(
  WidgetTester tester,
  AppServices services,
) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
  await services.close();
}

Future<String> _pdfDigest(File file) async =>
    (await sha256.bind(file.openRead()).first).toString();
