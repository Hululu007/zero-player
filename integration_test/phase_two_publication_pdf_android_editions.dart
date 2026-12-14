part of 'phase_two_publication_pdf_revision_test.dart';

Future<void> _verifyAndroidPdfEditionRoundTrip(WidgetTester tester) async {
  final root = await (await getTemporaryDirectory()).createTemp(
    'pdf-branch-android-',
  );
  final raw = _pdfEditionFixture();
  final files = _PdfBranchPicker(root);
  final source = await _androidPdfLibrary(root, 'source');
  final counters = PerformanceCounters.enabled;
  PerformanceCounters.enabled = true;
  final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;
  const output = MethodChannel('zero_player/platform');
  const input = MethodChannel('zero_player/publications_files');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  try {
    final managed = await _seedAndroidPdfEdition(source, raw);
    messenger.setMockMethodCallHandler(output, (call) async {
      final args = call.arguments as Map;
      switch (call.method) {
        case 'chooseProtectedBookExport':
          expect(args['name'], 'Manual.zpwork');
          expect(args['mime'], 'application/octet-stream');
          return true;
        case 'writeProtectedBookExport':
          await File(args['path'] as String).copy(files.work.path);
          return null;
        case 'finishProtectedBookExport':
          return args['commit'] == true;
        default:
          throw MissingPluginException();
      }
    });
    await _mountAndroidPdfShelf(tester, source);
    await _pdfBookAction(tester, '备份作品包');
    await _until(tester, () => find.text('已保存作品包').evaluate().isNotEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await source.close();
    expect(await managed.readAsBytes(), raw);
    await Directory(
      source.root.path,
    ).rename(p.join(root.path, 'offline-source'));
    expect(await managed.exists(), isFalse);
    final package = await files.work.readAsBytes();
    var read = false;
    messenger.setMockMethodCallHandler(input, (call) async {
      switch (call.method) {
        case 'choose':
          read = false;
          return {'name': 'Manual.zpwork', 'size': package.length};
        case 'read':
          if (read) return Uint8List(0);
          read = true;
          return package;
        case 'release':
          return null;
        default:
          throw MissingPluginException();
      }
    });
    await _readAndroidPdfBranch(tester, root, raw);
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, requests);
    debugPrint(
      'Android PDF branch verified: original ${sha256.convert(raw)}, locked fact, three PDFium pages',
    );
  } finally {
    messenger.setMockMethodCallHandler(output, null);
    messenger.setMockMethodCallHandler(input, null);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await source.close();
    PerformanceCounters.enabled = counters;
  }
}

Future<AppServices> _androidPdfLibrary(Directory root, String name) async {
  final directory = await Directory(p.join(root.path, name)).create();
  final services = AppServices.scoped(
    directory,
    AppDatabase(File(p.join(directory.path, 'reader.sqlite'))),
  );
  await services.settings.load();
  await services.supervision.load();
  await services.publications.workflow.initialize();
  return services;
}

Future<File> _seedAndroidPdfEdition(AppServices services, Uint8List raw) async {
  final file = await File(
    p.join(services.root.path, 'Manual.PDF'),
  ).writeAsBytes(raw);
  final module = services.publications;
  await module.workflow.importLocal(file);
  final item = (await module.library.holdings()).single;
  final token = CancellationToken();
  final source = await module.library.open(item, token);
  final history = module.library.editionsFor(source);
  final pdf = await PdfDocument.openData(raw);
  try {
    final firstPage = (await pdf.pages.first.loadStructuredText()).fullText;
    final first = _pdfPatch(0, firstPage, _multilineQuote, _multilineDraft);
    final initial = await history.adopt(
      first.resolve(firstPage),
      newName: _pdfBranch,
      visible: token.check,
    );
    final second = _pdfPatch(1, _pdfSecond, 'Second', 'Sec');
    final revised = await history.adopt(
      second.resolve(_pdfSecond),
      branch: initial.named(_pdfBranch),
      visible: token.check,
    );
    final noted = await history.saveStory(
      revised.named(_pdfBranch),
      1,
      const BookStoryEntry(
        kind: BookStoryEntryKind.fact,
        subject: '展陈图例',
        property: '线条含义',
        content: _pdfFact,
      ),
      visible: token.check,
    );
    final branch = noted.named(_pdfBranch);
    final fact = noted.view(branch.head).facts.values.single.entry;
    await history.saveStory(
      branch,
      1,
      fact,
      expected: fact.digest,
      locked: true,
      visible: token.check,
    );
    return source.file;
  } finally {
    await pdf.dispose();
    await module.space.unlease(source.lease);
  }
}

Future<void> _readAndroidPdfBranch(
  WidgetTester tester,
  Directory root,
  Uint8List raw,
) async {
  final restored = await _androidPdfLibrary(root, 'restored');
  try {
    await _mountAndroidPdfShelf(tester, restored);
    await _tapPdf(tester, find.text('本地导入'));
    await _until(
      tester,
      () => find.text('1 条分支 · 4 个历史版本').evaluate().isNotEmpty,
    );
    await _tapPdf(tester, find.widgetWithText(FilledButton, '恢复作品'));
    await _until(tester, () => find.text('图书已入库').evaluate().isNotEmpty);
    final module = restored.publications;
    final item = (await module.library.holdings()).single;
    expect(
      await module.space.managedFile(item.digest, item.format).readAsBytes(),
      raw,
    );
    await _openPdfBranch(tester);
    await _tapPdf(tester, find.text('设定与提纲'));
    expect(find.textContaining('已锁定').hitTestable(), findsOneWidget);
    expect(find.textContaining(_pdfFact).hitTestable(), findsOneWidget);
    await _tapPdf(tester, find.text('关闭'));
    await _tapPdf(tester, find.widgetWithText(FilledButton, '阅读此版本'));
    await _verifyPdfView(tester, 4, _pdfRevisedSecond);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await restored.close();
  }
}

Future<void> _mountAndroidPdfShelf(WidgetTester tester, AppServices services) =>
    tester.pumpWidget(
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
