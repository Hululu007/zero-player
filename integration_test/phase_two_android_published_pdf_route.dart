part of 'phase_two_android_publication_saf_test.dart';

const _publishedPdfBranch = '展陈版';
const _publishedPdfChapterFact = '第 47 页是第 4 章导读。';
const _publishedPdfPage = 47;

Future<void> _restorePublishedPdf(WidgetTester tester, String digest) async {
  final library = _SafLibrary(await AppServices.create());
  final previousCounters = PerformanceCounters.enabled;
  PerformanceCounters.enabled = true;
  try {
    await library.openShelf(tester);
    expect(await library.holdings(), isEmpty);
    final requests = _networkRequests();
    _publishedAction('open-work');
    await _tap(tester, find.text('本地导入'));
    await _notice(tester, '1 条分支 · 3 个历史版本');
    expect(find.text('OpenStax-Law-2e.pdf'), findsOneWidget);
    await _tap(tester, find.widgetWithText(FilledButton, '恢复作品'));
    await _notice(tester, '图书已入库');
    final holding = (await library.holdings()).single;
    expect(holding.digest, digest);
    expect(holding.format, PublicationFormat.pdf);
    final original = library.file(holding);
    expect((await sha256.bind(original.openRead()).first).toString(), digest);
    await _tap(tester, find.byTooltip('图书操作'));
    await _tap(tester, find.text('阅读分支'));
    await _tap(tester, find.widgetWithText(ListTile, _publishedPdfBranch));
    await _notice(tester, '版本 3');
    await _verifyPublishedFacts(tester, fact: _publishedPdfChapterFact);
    await _tap(tester, find.widgetWithText(FilledButton, '阅读此版本'));
    await _checkPublishedPdfReader(tester, original);
    expect(_networkRequests(), requests);
    expect(tester.takeException(), isNull);
    debugPrintSynchronously(
      'ZP_PUBLISHED_ANDROID_VERIFIED original=$digest revisions=3 factLocked=true requestDelta=0 pages=164',
    );
  } finally {
    PerformanceCounters.enabled = previousCounters;
    await tester.pumpWidget(const SizedBox.shrink());
    await library.close();
  }
}

Future<void> _checkPublishedPdfReader(
  WidgetTester tester,
  File original,
) async {
  final reader = find.byType(RichReaderPage).hitTestable();
  await _waitFor(tester, () => reader.evaluate().length == 1, 'PDF reader');
  expect(
    tester.widget<RichReaderPage>(reader).editionLabel,
    '$_publishedPdfBranch · 版本 3',
  );
  final pdf = find.byType(PdfViewer).hitTestable();
  await _waitFor(tester, () => pdf.evaluate().length == 1, 'PDF viewport');
  final viewer = tester.widget<PdfViewer>(pdf).controller!;
  await _waitFor(
    tester,
    () =>
        viewer.isReady &&
        viewer.pageNumber != null &&
        viewer.pages.length == 164,
    'the visible page of the opened PDF branch',
  );
  if (viewer.pageNumber != _publishedPdfPage) {
    final pageLabel = find.byTooltip('跳转页码');
    if (pageLabel.hitTestable().evaluate().isEmpty) {
      await _tap(tester, pdf);
    }
    await _tap(tester, pageLabel);
    await tester.enterText(find.byType(TextFormField), '$_publishedPdfPage');
    await _tap(tester, find.widgetWithText(FilledButton, '跳转'));
  }
  await _waitFor(
    tester,
    () =>
        viewer.pageNumber == _publishedPdfPage &&
        viewer.pages[_publishedPdfPage - 1].isLoaded &&
        viewer.pages[_publishedPdfPage].isLoaded,
    'the edited PDF page and its following page after layout',
  );
  final origin = await PdfDocument.openFile(original.path);
  try {
    for (final index in [_publishedPdfPage - 1, _publishedPdfPage]) {
      final a = (await origin.pages[index].loadStructuredText()).fullText;
      final b = (await viewer.pages[index].loadStructuredText()).fullText;
      final String expected;
      if (index == _publishedPdfPage - 1) {
        const quote = 'Learning Outcome';
        expect(quote.allMatches(a).length, 1);
        expected = a.replaceFirst(quote, 'Review Outcome');
      } else {
        expected = a;
      }
      expect(
        sha256.convert(utf8.encode(b)),
        sha256.convert(utf8.encode(expected)),
      );
    }
  } finally {
    await origin.dispose();
  }
}
