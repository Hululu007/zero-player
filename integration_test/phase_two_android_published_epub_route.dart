part of 'phase_two_android_publication_saf_test.dart';

const _publishedBranch = '河畔分支';
const _publishedFact = '爱丽丝最初和姐姐一起坐在河岸。';
const _publishedEdit = 'feel quite curious';

Future<void> _restorePublishedEpub(
  WidgetTester tester,
  String expectedDigest,
) async {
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
    expect(find.text('Alice-standard.epub'), findsOneWidget);
    await _tap(tester, find.widgetWithText(FilledButton, '恢复作品'));
    await _notice(tester, '图书已入库');
    final holding = (await library.holdings()).single;
    expect(holding.digest, expectedDigest);
    expect(holding.format, PublicationFormat.epub);
    expect(
      (await sha256.bind(library.file(holding).openRead()).first).toString(),
      expectedDigest,
    );
    await _tap(tester, find.byTooltip('图书操作'));
    await _tap(tester, find.text('阅读分支'));
    await _tap(tester, find.widgetWithText(ListTile, _publishedBranch));
    await _notice(tester, _publishedEdit);
    await _verifyPublishedFacts(tester);
    final reader = find.byType(RichReaderPage).hitTestable();
    await _tap(tester, find.widgetWithText(FilledButton, '阅读此版本'));
    await _waitFor(tester, () => reader.evaluate().length == 1, 'EPUB reader');
    expect(
      tester.widget<RichReaderPage>(reader).editionLabel,
      '$_publishedBranch · 版本 3',
    );
    final viewport = find.byType(EpubHtmlViewport);
    await _waitFor(tester, () => viewport.evaluate().length == 1, 'EPUB body');
    expect(
      tester.widget<EpubHtmlViewport>(viewport).source.text,
      contains(_publishedEdit),
    );
    expect(_networkRequests(), requests);
    expect(tester.takeException(), isNull);
    debugPrintSynchronously(
      'ZP_PUBLISHED_ANDROID_VERIFIED original=$expectedDigest revisions=3 factLocked=true requestDelta=0',
    );
  } finally {
    PerformanceCounters.enabled = previousCounters;
    await tester.pumpWidget(const SizedBox.shrink());
    await library.close();
  }
}

Future<void> _verifyPublishedFacts(
  WidgetTester tester, {
  String fact = _publishedFact,
}) async {
  final dropdown = find.byType(DropdownButton<String>);
  await _tap(tester, dropdown);
  await _tap(tester, find.text('版本 1'));
  await _tap(tester, find.text('设定与提纲'));
  await _notice(tester, '当前范围没有设定或提纲');
  expect(find.textContaining(fact), findsNothing);
  await _tap(tester, find.text('关闭'));
  await _tap(tester, dropdown);
  await _tap(tester, find.text('版本 3'));
  await _tap(tester, find.text('设定与提纲'));
  await _notice(tester, fact);
  expect(find.textContaining('已锁定'), findsOneWidget);
  await _tap(tester, find.text('关闭'));
}

void _publishedAction(String operation) =>
    debugPrintSynchronously('ZP_PUBLISHED_ANDROID_ACTION $operation');
