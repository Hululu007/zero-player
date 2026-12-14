part of 'phase_two_publication_pdf_revision_test.dart';

const _pdfBranch = '展陈版';
const _pdfFact = '图例的蓝色线条表示参考位置。';
const _pdfSecond = 'Second page keeps its layout.';
const _pdfRevisedSecond = 'Sec page keeps its layout.';
const _pdfThird = 'Appendix stays exactly as printed.';
typedef _PdfFirstEdit = ({String quote, String draft, String page});

enum _PdfRoundTripLayout { regular, horizontalColumns, verticalColumns }

const _standardPdfEdit = (
  quote: _multilineQuote,
  draft: _multilineDraft,
  page: _multilineRevision,
);

Uint8List _pdfEditionFixture() => Uint8List.fromList(
  samplePdf(
    secondPageText: _pdfSecond,
    thirdPageText: _pdfThird,
    splitTextObjects: true,
  ),
);

Future<void> _verifyPdfEditionWriter() async {
  await pdfrxFlutterInitialize();
  final raw = _pdfEditionFixture();
  final document = await PdfDocument.openData(raw);
  final first = (await document.pages.first.loadStructuredText()).fullText;
  await document.dispose();
  final originalHash = sha256.convert(raw);
  final a = _pdfPatch(0, first, 'Original', 'Orig');
  final b = _pdfPatch(0, first, 'TONE', 'TON');
  final c = _pdfPatch(1, _pdfSecond, 'Second', 'Sec');
  final changed = await buildPdfEdition(
    raw,
    [a, b, c],
    () {},
    includeText: true,
  );
  expect(sha256.convert(raw), originalHash);
  expect(changed.pageTexts, [
    first.replaceFirst('Original', 'Orig').replaceFirst('TONE', 'TON'),
    _pdfRevisedSecond,
    _pdfThird,
  ]);
  expect(changed.changed, hasLength(2));
  expect(
    await verifyPdfEditionPatches(raw, [
      a,
      b,
      c,
      _pdfPatch(0, first, 'Original', 'Ori'),
    ], () {}),
    3,
  );
  await expectLater(
    verifyPdfEditionPatches(raw, [
      _pdfPatch(1, 'Other book', 'Other', 'Local'),
    ], () {}),
    throwsFormatException,
  );
  await expectLater(
    verifyPdfEditionPatches(raw, [
      _pdfPatch(
        1,
        _pdfSecond,
        'Second',
        'These words do not fit on the original page',
      ),
    ], () {}),
    throwsFormatException,
  );
  var checks = 0;
  await expectLater(
    buildPdfEdition(raw, [a, b, c], () {
      if (++checks == 6) throw const RequestCancelled();
    }),
    throwsA(isA<RequestCancelled>()),
  );
  expect(sha256.convert(raw), originalHash);
}

Future<void> _verifyPdfTrailingSpaces() async {
  const pageStreamPadding = 1024 * 1024;
  final bytes = Uint8List.fromList(
    samplePdf(
      firstPageContent:
          'BT /F1 24 Tf 50 700 Td (Unchanged) Tj ET\n'
          '%${' ' * pageStreamPadding}\n',
      secondPageText: 'Second edition ',
    ),
  );
  expect(bytes.length, greaterThan(pageStreamPadding));
  final document = await openLocalPdfBytes(bytes);
  try {
    final page = document.pages[1];
    expect((await page.loadText())!.fullText, 'Second edition ');
    expect((await page.loadStructuredText()).fullText, 'Second edition');
  } finally {
    await document.dispose();
  }
  final result = await buildPdfEdition(
    bytes,
    [_pdfPatch(1, 'Second edition', 'edition', 'note')],
    () {},
    includeText: true,
  );
  expect(result.pageTexts![1], 'Second note');
}

RichWorkPatch _pdfPatch(
  int section,
  String displayed,
  String quote,
  String replacement,
) {
  final offset = displayed.indexOf(quote);
  expect(offset, isNonNegative);
  return RichWorkPatch.fromEdit((
    section: section,
    displayed: displayed,
    quote: quote,
    start: offset,
    end: offset + quote.length,
    replacement: replacement,
  ));
}

Future<void> _verifyPdfEditionRoundTrip(
  WidgetTester tester, {
  _PdfRoundTripLayout layout = _PdfRoundTripLayout.regular,
}) async {
  final temporary = Platform.isAndroid
      ? await getTemporaryDirectory()
      : Directory.systemTemp;
  final root = await temporary.createTemp('publication-pdf-branches-');
  final source = await Directory(p.join(root.path, 'source')).create();
  final restored = await Directory(p.join(root.path, 'restored')).create();
  final output = await Directory(p.join(root.path, 'round-trip')).create();
  final files = _PdfBranchPicker(output);
  final original = File(p.join(source.path, 'Manual.PDF'));
  final (raw, first) = switch (layout) {
    _PdfRoundTripLayout.regular => (_pdfEditionFixture(), _standardPdfEdit),
    _PdfRoundTripLayout.horizontalColumns => (
      _pdfColumnFixture(),
      _columnPdfEdit,
    ),
    _PdfRoundTripLayout.verticalColumns => (
      verticalReadingPdfFixture(),
      _verticalPdfEdit,
    ),
  };
  await original.writeAsBytes(raw);
  final previous = FileSelectorPlatform.instance;
  final counters = PerformanceCounters.enabled;
  FileSelectorPlatform.instance = files;
  final unmock = Platform.isAndroid ? _mockPdfColumnDocuments(files) : null;
  PerformanceCounters.enabled = true;
  final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;
  try {
    await _createPdfBranchFromShelf(
      tester,
      source,
      original,
      first,
      vertical: layout == _PdfRoundTripLayout.verticalColumns,
    );
    await _checkPdfEditionFile(files.edition, [
      first.page,
      _pdfRevisedSecond,
      _pdfThird,
    ]);
    expect(await original.readAsBytes(), raw);
    final detached = p.join(root.path, 'offline-source');
    final ownedRoot = await root.resolveSymbolicLinks();
    expect(p.isWithin(ownedRoot, await source.resolveSymbolicLinks()), isTrue);
    expect(p.isWithin(ownedRoot, p.join(ownedRoot, 'offline-source')), isTrue);
    await source.rename(detached);
    expect(await original.exists(), isFalse);
    await _restorePdfBranchOnShelf(
      tester,
      restored,
      File(p.join(detached, 'Manual.PDF')),
      files,
      raw,
      first.page,
    );
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, requests);
    expect(tester.takeException(), isNull);
    switch (layout) {
      case _PdfRoundTripLayout.regular:
        debugPrint('PDF work package evidence: ${files.directory.path}');
      case _PdfRoundTripLayout.horizontalColumns:
        await _recordColumnFiles(files, key: 'pdfColumns');
        debugPrint('ZP_PDF_COLUMNS_SHELF_VERIFIED');
        debugPrint(
          'PDF columns work package evidence: ${files.directory.path}',
        );
      case _PdfRoundTripLayout.verticalColumns:
        await _recordColumnFiles(files, key: 'pdfVertical');
        debugPrint('ZP_PDF_VERTICAL_SHELF_VERIFIED');
        debugPrint(
          'Vertical PDF work package evidence: ${files.directory.path}',
        );
    }
  } finally {
    unmock?.call();
    FileSelectorPlatform.instance = previous;
    PerformanceCounters.enabled = counters;
  }
}

Future<void> _createPdfBranchFromShelf(
  WidgetTester tester,
  Directory source,
  File original,
  _PdfFirstEdit first, {
  required bool vertical,
}) async {
  final services = AppServices.scoped(
    source,
    AppDatabase(File(p.join(source.path, 'library.sqlite'))),
  );
  try {
    await _openReader(tester, services, original);
    final reader = tester.widget<RichReaderPage>(find.byType(RichReaderPage));
    final viewer = tester.widget<PdfViewer>(find.byType(PdfViewer)).controller!;
    await _selectFirstPdfText(tester, viewer, first.quote, vertical: vertical);
    await _openPdfCreativeConfirmation(tester);
    await _tapPdf(tester, find.text('取消'));
    await tester.pumpAndSettle();
    expect(
      await services.books.store.readBookValue(
        reader.book,
        BookCreativeDrafts.storageKey(reader.book),
      ),
      isNull,
    );
    expect(
      (await services.publications.library.readEditionHistory(
        reader.book,
      )).branches,
      isEmpty,
    );

    await _closePdfReader(tester);
    await tester.pumpAndSettle();
    await _tapPdf(tester, find.text('Manual'));
    final view = find.byType(PdfViewer).hitTestable();
    await _until(
      tester,
      () => view.evaluate().length == 1,
      describe: () => '从书库重开 Manual 后未显示 PDF 阅读器',
    );
    final editionViewer = tester.widget<PdfViewer>(view).controller!;
    await _adoptPdfText(
      tester,
      editionViewer,
      0,
      first.quote,
      first.draft,
      create: true,
      vertical: vertical,
    );
    await _adoptPdfText(
      tester,
      editionViewer,
      1,
      'Second',
      'Sec',
      create: false,
    );
    await _closePdfReader(tester);
    await _openPdfBranch(tester);
    await _setPdfFact(tester);
    await _savePdfBranchFormats(tester);
    await _tapPdf(tester, find.text('关闭'));
    await tester.pumpAndSettle();
    await _pdfBookAction(tester, '备份作品包');
    await _until(tester, () => find.text('已保存作品包').evaluate().isNotEmpty);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await services.close();
  }
}

Future<void> _adoptPdfText(
  WidgetTester tester,
  PdfViewerController viewer,
  int section,
  String quote,
  String replacement, {
  required bool create,
  bool vertical = false,
}) async {
  if (section == 0) {
    await _selectFirstPdfText(tester, viewer, quote, vertical: vertical);
  } else {
    await _tapPdf(tester, find.byTooltip('下一页'));
    await _until(tester, () => viewer.pageNumber == section + 1);
    await tester.pumpAndSettle();
    await _selectPdfWord(tester, viewer, section, quote);
  }
  await _applySelectedPdfText(tester, quote, replacement, create: create);
}

Future<void> _applySelectedPdfText(
  WidgetTester tester,
  String quote,
  String replacement, {
  required bool create,
  int adoptionAttempts = 180,
}) async {
  expect((await _openPdfCreativeDraft(tester))?.trim(), quote);
  await _savePdfDraftText(tester, replacement);
  await _tapPdf(tester, find.widgetWithText(FilledButton, '采用到分支'));
  if (create) {
    final prompt = find.widgetWithText(AlertDialog, '分支名称');
    final name = find.descendant(of: prompt, matching: find.byType(TextField));
    await _fillPdfField(tester, name, _pdfBranch);
    expect(tester.widget<TextField>(name).controller!.text, _pdfBranch);
    final confirm = find.descendant(
      of: prompt,
      matching: find.widgetWithText(FilledButton, '确定'),
    );
    await _until(tester, () => tester.widget<FilledButton>(confirm).enabled);
    await _tapPdf(tester, confirm);
    await _until(tester, () => prompt.hitTestable().evaluate().isEmpty);
  } else {
    await _tapPdf(tester, find.widgetWithText(ListTile, _pdfBranch));
  }
  await _until(
    tester,
    () => find.text('已采用到 PDF 分支').evaluate().isNotEmpty,
    describe: () {
      final adopt = find.widgetWithText(FilledButton, '采用到分支');
      final enabled =
          adopt.evaluate().length == 1 &&
          tester.widget<FilledButton>(adopt).enabled;
      return 'Adoption enabled: $enabled. ${_pdfDraftMessages(tester).join(' | ')}';
    },
    attempts: adoptionAttempts,
  );
  await _tapPdf(tester, find.text('关闭'));
  await tester.pumpAndSettle();
}

Future<void> _selectFirstPdfText(
  WidgetTester tester,
  PdfViewerController viewer,
  String quote, {
  bool vertical = false,
}) async {
  if (Platform.isAndroid) {
    await _selectTouchPdfText(tester, viewer, quote, vertical: vertical);
  } else {
    await _showFirstPdfPage(tester, viewer);
    await selectDesktopPdfText(tester, viewer, quote, vertical: vertical);
  }
}

Future<void> _selectPdfWord(
  WidgetTester tester,
  PdfViewerController viewer,
  int section,
  String word,
) async {
  final page = viewer.pages[section];
  final text = await page.loadStructuredText();
  final offset = text.fullText.indexOf(word);
  expect(offset, isNonNegative);
  final point = viewer.documentToGlobal(
    text.charRects[offset + 2].center.toOffsetInDocument(
      page: page,
      pageRect: viewer.layout.pageLayouts[section],
    ),
  )!;
  expect(tester.getRect(find.byType(PdfViewer)).contains(point), isTrue);
  await tester.longPressAt(point);
  await _until(tester, () => viewer.textSelectionDelegate.hasSelectedText);
  expect((await viewer.textSelectionDelegate.getSelectedText()).trim(), word);
}

Future<void> _setPdfFact(
  WidgetTester tester, {
  String subject = '展陈图例',
  String property = '线条含义',
  String content = _pdfFact,
  int version = 4,
}) async {
  await _tapPdf(tester, find.text('设定与提纲'));
  await _tapPdf(tester, find.text('添加设定'));
  for (final (field, value) in [
    ('人物或事物', subject),
    ('属性或关系', property),
    ('设定内容', content),
  ]) {
    await _fillPdfField(tester, find.widgetWithText(TextField, field), value);
  }
  await _tapPdf(tester, find.widgetWithText(FilledButton, '保存'));
  await _tapPdf(tester, find.byTooltip('锁定条目'));
  await _until(
    tester,
    () => find.byTooltip('解除锁定').hitTestable().evaluate().isNotEmpty,
  );
  await _tapPdf(tester, find.text('关闭'));
  await _until(
    tester,
    () => find.text('版本 $version').hitTestable().evaluate().isNotEmpty,
  );
}

Future<void> _savePdfBranchFormats(WidgetTester tester) async {
  await _tapPdf(tester, find.widgetWithText(FilledButton, '另存 PDF'));
  await _until(tester, () => find.text('已另存 PDF').evaluate().isNotEmpty);
  for (final (option, saved) in [
    ('普通文本 (.txt)', '已另存 TXT'),
    ('Markdown (.md)', '已另存 MD'),
  ]) {
    await _tapPdf(tester, find.widgetWithText(FilledButton, '另存文本'));
    await _tapPdf(tester, find.text(option));
    await _until(tester, () => find.text(saved).evaluate().isNotEmpty);
  }
}

Future<void> _restorePdfBranchOnShelf(
  WidgetTester tester,
  Directory destination,
  File original,
  _PdfBranchPicker files,
  Uint8List raw,
  String expectedFirst,
) async {
  final services = AppServices.scoped(
    destination,
    AppDatabase(File(p.join(destination.path, 'library.sqlite'))),
  );
  try {
    await services.settings.load();
    await services.supervision.load();
    final module = services.publications;
    await module.workflow.initialize();
    final work = await _rejectPdfPackageProblems(services, original, files);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PublicationsPage(
            module: module,
            books: services.books,
            platform: services.platform,
            entry: PublicationPageEntry.library,
          ),
        ),
      ),
    );
    await _tapPdf(tester, find.text('本地导入'));
    await _until(
      tester,
      () => find.text('1 条分支 · 4 个历史版本').hitTestable().evaluate().isNotEmpty,
    );
    expect(find.text('Manual.PDF'), findsOneWidget);
    await _tapPdf(tester, find.text('取消'));
    await tester.pumpAndSettle();
    expect(await module.library.holdings(), isEmpty);
    await _tapPdf(tester, find.text('本地导入'));
    await _tapPdf(tester, find.widgetWithText(FilledButton, '恢复作品'));
    await _until(tester, () => find.text('图书已入库').evaluate().isNotEmpty);
    final holding = (await module.library.holdings()).single;
    expect(holding.digest, work.original.digest);
    await _pdfBookAction(tester, '导出图书文件');
    await _until(tester, () => files.copy.existsSync());
    expect(await files.copy.readAsBytes(), raw);
    await _verifyRecoveredPdfVersions(tester, expectedFirst);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await services.close();
  }
}

Future<PublicationWorkFile> _rejectPdfPackageProblems(
  AppServices services,
  File original,
  _PdfBranchPicker files,
) async {
  final module = services.publications;
  final backup = module.output.backup;
  final token = CancellationToken();
  final work = await PublicationWorkFile.read(files.work, token, token.check);
  final history = RichWorkHistory.empty(work.original.digest).create('错误底本');
  final mismatch = File(p.join(services.root.path, 'mismatched.zpwork'));
  await PublicationWorkFile.write(
    target: mismatch,
    source: original,
    original: work.original,
    backup: work.backup,
    drafts: work.drafts,
    check: token.check,
    editions: history.adopt(
      history.named('错误底本'),
      _pdfPatch(0, 'Wrong document', 'Wrong', 'Edited'),
    ),
  );
  await expectLater(
    module.workflow.previewWork(
      PublicationLocalDocument.external(mismatch),
      backup,
    ),
    throwsFormatException,
  );
  final archive = PublicationLocalDocument.external(files.work);
  final preview = await module.workflow.previewWork(archive, backup);
  const limit = 64 << 20;
  await module.space.setLimit(limit);
  final owner = newPublicationId();
  final reserved = limit - work.payloadBytes + 1;
  await module.space.reserve(owner, reserved);
  try {
    await expectLater(
      module.workflow.restoreWork(preview, backup),
      throwsA(
        isA<PublicationFailure>().having(
          (error) => error.problem,
          'problem',
          PublicationProblem.space,
        ),
      ),
    );
    expect((await module.space.usage()).reserved, reserved);
    expect(await module.library.holdings(), isEmpty);
  } finally {
    await module.space.release(owner);
  }
  return work;
}

Future<void> _verifyRecoveredPdfVersions(
  WidgetTester tester,
  String expectedFirst,
) async {
  await _openPdfBranch(tester);
  await _tapPdf(tester, find.text('设定与提纲'));
  await _until(
    tester,
    () => find.textContaining(_pdfFact).hitTestable().evaluate().isNotEmpty,
  );
  expect(find.textContaining('已锁定').hitTestable(), findsOneWidget);
  await _tapPdf(tester, find.text('关闭'));
  await _tapPdf(tester, find.widgetWithText(FilledButton, '阅读此版本'));
  await _verifyPdfView(
    tester,
    4,
    _pdfRevisedSecond,
    expectedFirst: expectedFirst,
  );
  await _closePdfReader(tester);
  debugPrint('Restored PDF head checked; selecting the first revision');
  final versions = find
      .descendant(
        of: find.widgetWithText(AlertDialog, _pdfBranch),
        matching: find.byType(DropdownButton<String>),
      )
      .hitTestable();
  await _until(
    tester,
    () =>
        versions.evaluate().length == 1 &&
        tester.widget<DropdownButton<String>>(versions).onChanged != null,
    describe: () => '阅读器退出后等待历史版本选择可用',
  );
  await _tapPdf(tester, versions);
  await _tapPdf(tester, find.text('版本 1'));
  await _tapPdf(tester, find.widgetWithText(FilledButton, '阅读此版本'));
  await _verifyPdfView(tester, 1, _pdfSecond, expectedFirst: expectedFirst);
}

Future<void> _verifyPdfView(
  WidgetTester tester,
  int version,
  String expectedSecond, {
  String expectedFirst = _multilineRevision,
}) async {
  final reader = find.byType(RichReaderPage).hitTestable();
  await _until(
    tester,
    () =>
        reader.evaluate().length == 1 &&
        tester.widget<RichReaderPage>(reader).editionLabel ==
            '$_pdfBranch · 版本 $version',
  );
  final editionReader = tester.widget<RichReaderPage>(reader);
  expect(editionReader.document!.readOnly, isTrue);
  final edition = editionReader.pdfEdition;
  expect(edition, isNotNull);
  final pdf = find.byType(PdfViewer).hitTestable();
  await _until(tester, () {
    if (pdf.evaluate().length != 1) return false;
    final controller = tester.widget<PdfViewer>(pdf).controller!;
    return controller.isReady && controller.pageNumber != null;
  }, describe: () => '等待第 $version 版 PDF 布局完成');
  final view = tester.widget<PdfViewer>(pdf);
  expect(
    view.documentRef.key.sourceName,
    '${editionReader.book.uri.path}#版-${edition!.id}',
  );
  await _until(
    tester,
    () => view.controller!.pages.every((page) => page.isLoaded),
    describe: () => '等待第 $version 版 PDF 的所有页面加载',
  );
  final expected = [expectedFirst, expectedSecond, _pdfThird];
  for (final (section, page) in view.controller!.pages.indexed) {
    final text = await page.loadStructuredText().timeout(
      const Duration(seconds: 15),
    );
    expect(
      text.fullText,
      expected[section],
      reason: '第 $version 版第 ${section + 1} 页',
    );
  }
  debugPrint('Restored PDF version $version verified across three pages');
}

Future<void> _checkPdfEditionFile(File file, List<String> expected) async {
  final doc = await PdfDocument.openFile(file.path);
  try {
    expect(doc.pages, hasLength(expected.length));
    expect((await doc.loadOutline()).single.title, 'Second chapter');
    for (final (index, page) in doc.pages.indexed) {
      expect((await page.loadStructuredText()).fullText, expected[index]);
    }
  } finally {
    await doc.dispose();
  }
}

Future<void> _openPdfBranch(WidgetTester tester) async {
  await _pdfBookAction(tester, '阅读分支');
  await _tapPdf(tester, find.widgetWithText(ListTile, _pdfBranch));
}

Future<void> _pdfBookAction(WidgetTester tester, String action) async {
  await _tapPdf(tester, find.byTooltip('图书操作'));
  await _tapPdf(tester, find.text(action));
}

Future<void> _closePdfReader(WidgetTester tester) async {
  final reader = find.byType(RichReaderPage).hitTestable();
  Navigator.of(tester.element(reader), rootNavigator: true).pop();
  await _until(tester, () => find.byType(RichReaderPage).evaluate().isEmpty);
}

Future<void> _tapPdf(WidgetTester tester, Finder finder) async {
  final hit = finder.hitTestable();
  await _until(tester, () {
    if (hit.evaluate().length != 1) return false;
    final route = ModalRoute.of(tester.element(hit));
    return route == null ||
        (route.isCurrent &&
            route.animation?.status == AnimationStatus.completed);
  }, describe: () => '控件 $finder 未在当前页面稳定显示');
  await tester.tap(hit);
  await tester.pump();
}

Future<void> _fillPdfField(
  WidgetTester tester,
  Finder field,
  String input,
) async {
  await _until(tester, () => field.evaluate().length == 1);
  await tester.ensureVisible(field);
  await _tapPdf(tester, field);
  final editor = tester.state<EditableTextState>(
    find.descendant(of: field, matching: find.byType(EditableText)),
  );
  editor.userUpdateTextEditingValue(
    TextEditingValue(
      text: input,
      selection: TextSelection.collapsed(offset: input.length),
    ),
    SelectionChangedCause.keyboard,
  );
  await tester.pump();
}

final class _PdfBranchPicker extends FileSelectorPlatform {
  _PdfBranchPicker(this.directory);
  final Directory directory;
  File? input;
  File get work => File(p.join(directory.path, 'Manual.zpwork'));
  File get copy => File(p.join(directory.path, 'original.PDF'));
  File get edition => File(p.join(directory.path, 'edition.PDF'));

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => XFile((input ?? work).path);

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    return FileSaveLocation(destination(options.suggestedName!).path);
  }

  File destination(String name) {
    final suffix = p.extension(name);
    return switch (suffix.toLowerCase()) {
      '.zpwork' => work,
      '.md' || '.txt' => File(p.join(directory.path, 'edition$suffix')),
      _ => name.contains(_pdfBranch) ? edition : copy,
    };
  }
}
