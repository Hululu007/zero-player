part of 'epub_revision_test.dart';

typedef _PublishedSample = ({
  String quote,
  String edit,
  String name,
  String branch,
  String subject,
  String fact,
  String chapterPath,
});

const _fictionSample = (
  quote: 'get very tired',
  edit: 'feel quite curious',
  name: 'Alice-standard.epub',
  branch: '河畔分支',
  subject: '爱丽丝',
  fact: '爱丽丝最初和姐姐一起坐在河岸。',
  chapterPath: '/chapter-1.xhtml',
);

const _technicalSample = (
  quote: '每段旅程都始于某处',
  edit: '每次学习都有一个起点',
  name: 'Rust.epub',
  branch: '入门笔记',
  subject: '入门指南',
  fact: '第一个示例程序会打印 Hello, world!。',
  chapterPath: '/ch004.xhtml',
);

Future<void> verifyPublishedEpubRoundTrip(
  WidgetTester tester,
  File original,
  String expectedDigest, {
  bool technical = false,
}) async {
  final sample = technical ? _technicalSample : _fictionSample;
  final raw = (await tester.runAsync(original.readAsBytes))!;
  expect(sha256.convert(raw).toString(), expectedDigest);
  final sections = (await tester.runAsync(() => readRichEpubOffThread(raw)))!;
  final index = sections.indexWhere(
    (section) => section.text.contains(sample.quote),
  );
  expect(index, inInclusiveRange(0, sections.length - 2));
  final chapter = sections[index];
  final source = MobileAppFixture();
  await tester.runAsync(source.initialize);
  addTearDown(() => _closeReader(tester, source, keepEvidence: true));
  final picker = _EditionPicker(source.directory, branchName: sample.branch);
  final previousPicker = FileSelectorPlatform.instance;
  FileSelectorPlatform.instance = picker;
  addTearDown(() => FileSelectorPlatform.instance = previousPicker);
  final counters = PerformanceCounters.enabled;
  PerformanceCounters.enabled = true;
  addTearDown(() => PerformanceCounters.enabled = counters);
  final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;

  final input = File('${source.directory.path}/${sample.name}');
  await tester.runAsync(() => input.writeAsBytes(raw));
  final managed = await _importPublishedEpub(tester, source, picker, input);
  await _openPublishedChapter(tester, source, chapter.title, sample.quote);
  await _adoptThroughReader(
    tester,
    source,
    selectText: () => _selectPublishedQuote(tester, source, sample.quote),
    replacement: sample.edit,
    branchName: sample.branch,
  );
  await _openPublishedBranch(tester, source, sample);
  await _lockEditionFact(
    tester,
    source,
    subject: sample.subject,
    property: '章节起点',
    fact: sample.fact,
  );
  await _selectPublishedHistory(tester, source, 1);
  await _routeTap(tester, source, find.widgetWithText(FilledButton, '另存 EPUB'));
  await source.waitFor(
    tester,
    () => find.text('已另存 EPUB').evaluate().isNotEmpty,
  );
  final revised = (await tester.runAsync(picker.revised.readAsBytes))!;
  await tester.runAsync(
    () async => _expectPublishedEpubRevision(raw, revised, sample),
  );
  await _routeTap(tester, source, find.text('关闭'));
  await _shelfEditionAction(tester, source, '备份作品包');
  await source.waitFor(tester, () => find.text('已保存作品包').evaluate().isNotEmpty);
  expect(
    sha256.convert((await tester.runAsync(input.readAsBytes))!).toString(),
    expectedDigest,
  );
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.runAsync(() async {
    await source.services.close();
    await input.delete();
    await managed.delete();
  });
  expect(input.existsSync(), isFalse);
  expect(managed.existsSync(), isFalse);
  await _verifyPublishedRestore(
    tester,
    picker,
    raw,
    chapter,
    sections[index + 1],
    sample,
  );
  expect(PerformanceCounters.snapshot()['network.started'] ?? 0, requests);
  debugPrintSynchronously(
    'ZP_PUBLISHED_EPUB_PASSED root=${source.directory.path} original=$expectedDigest edition=${sha256.convert(revised)} sections=${sections.length} member=${sample.chapterPath} requests=0',
  );
}

Future<void> _verifyPublishedRestore(
  WidgetTester tester,
  _EditionPicker picker,
  Uint8List raw,
  RichSection chapter,
  RichSection untouched,
  _PublishedSample sample,
) async {
  final restored = MobileAppFixture();
  await tester.runAsync(restored.initialize);
  addTearDown(() => restored.finish(tester));
  await tester.pumpWidget(_publicationShelf(restored.services));
  await _restoreThroughShelf(
    tester,
    restored,
    raw,
    picker,
    originalName: sample.name,
  );
  await _repeatPublishedImport(tester, restored);
  await _openPublishedBranch(tester, restored, sample);
  expect(find.text('版本 3').hitTestable(), findsOneWidget);
  await _selectPublishedHistory(tester, restored, 1);
  await _routeTap(tester, restored, find.text('设定与提纲'));
  expect(find.textContaining(sample.fact), findsNothing);
  await _routeTap(tester, restored, find.text('关闭'));
  await _selectPublishedHistory(tester, restored, 3);
  await _verifyRestoredFact(tester, restored, content: sample.fact);
  await _routeTap(tester, restored, find.widgetWithText(FilledButton, '阅读此版本'));
  final reader = find.byType(RichReaderPage);
  await restored.waitFor(
    tester,
    () => reader.hitTestable().evaluate().length == 1,
  );
  expect(
    tester.widget<RichReaderPage>(reader).editionLabel,
    '${sample.branch} · 版本 3',
  );
  await _openPublishedChapter(tester, restored, chapter.title, sample.edit);
  final untouchedText = EpubSource.canonicalText(untouched.html);
  await _openPublishedChapter(
    tester,
    restored,
    untouched.title,
    untouchedText.substring(0, 30),
  );
  expect(
    tester.widget<EpubHtmlViewport>(find.byType(EpubHtmlViewport)).source.text,
    untouchedText,
  );
}

Future<void> _selectPublishedHistory(
  WidgetTester tester,
  MobileAppFixture fixture,
  int number,
) async {
  await _routeTap(tester, fixture, find.byType(DropdownButton<String>));
  final version = find.text('版本 $number');
  await _routeTap(tester, fixture, version);
  expect(version.hitTestable(), findsOneWidget);
}

Future<void> _repeatPublishedImport(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  ScaffoldMessenger.of(
    tester.element(find.byType(PublicationsPage)),
  ).clearSnackBars();
  await _routeTap(tester, fixture, find.text('本地导入'));
  final duplicate = find.text('书库已有此书目，可补齐原件和缺少的记录。');
  await fixture.waitFor(
    tester,
    () => duplicate.hitTestable().evaluate().length == 1,
  );
  await _routeTap(tester, fixture, find.widgetWithText(FilledButton, '恢复作品'));
  await fixture.waitFor(tester, () => find.text('图书已入库').evaluate().isNotEmpty);
  expect(
    await tester.runAsync(fixture.services.publications.library.holdings),
    hasLength(1),
  );
}

Future<File> _importPublishedEpub(
  WidgetTester tester,
  MobileAppFixture fixture,
  _EditionPicker picker,
  File input,
) async {
  picker.nextInput = input;
  await tester.pumpWidget(_publicationShelf(fixture.services));
  await _routeTap(tester, fixture, find.text('本地导入'));
  await fixture.waitFor(tester, () => find.text('图书已入库').evaluate().isNotEmpty);
  final module = fixture.services.publications;
  final holding = (await tester.runAsync(module.library.holdings))!.single;
  await _routeTap(
    tester,
    fixture,
    find.widgetWithText(ListTile, holding.edition.title),
  );
  return module.space.managedFile(holding.digest, holding.format);
}

Future<void> _openPublishedChapter(
  WidgetTester tester,
  MobileAppFixture fixture,
  String title,
  String expectedText,
) async {
  final viewport = find.byType(EpubHtmlViewport);
  await fixture.waitFor(
    tester,
    () => viewport.hitTestable().evaluate().length == 1,
  );
  await fixture.settle(tester);
  bool showingText() =>
      viewport.evaluate().length == 1 &&
      tester
          .widget<EpubHtmlViewport>(viewport)
          .source
          .text
          .contains(expectedText);
  if (showingText()) return;
  final contents = find.byTooltip('章节目录');
  if (contents.hitTestable().evaluate().isEmpty) {
    await tester.tapAt(tester.getCenter(viewport));
    await fixture.settle(tester);
  }
  await _routeTap(tester, fixture, contents);
  await _replaceEditionField(
    tester,
    fixture,
    find.widgetWithText(TextField, '搜索章节'),
    title,
  );
  await _routeTap(tester, fixture, find.widgetWithText(ListTile, title));
  await fixture.waitFor(tester, showingText);
  // Finish the directory transition before computing drag coordinates.
  await fixture.settle(tester);
}

Future<void> _selectPublishedQuote(
  WidgetTester tester,
  MobileAppFixture fixture,
  String quote,
) async {
  final paragraph = find
      .byWidgetPredicate(
        (widget) =>
            widget is RichText && widget.text.toPlainText().contains(quote),
      )
      .hitTestable();
  await fixture.waitFor(tester, () => paragraph.evaluate().length == 1);
  final render = tester.renderObject<RenderParagraph>(paragraph);
  final start = render.text.toPlainText().indexOf(quote);
  final boxes = render.getBoxesForSelection(
    TextSelection(baseOffset: start, extentOffset: start + quote.length),
  );
  final first = boxes.first.toRect();
  final last = boxes.last.toRect();
  final from = render.localToGlobal(Offset(first.left + .1, first.center.dy));
  final to = render.localToGlobal(Offset(last.right - .1, last.center.dy));
  await _dragEpubQuote(
    tester,
    from,
    to,
    quote,
    menuPoint: render.localToGlobal(first.center),
  );
}

Future<void> _openPublishedBranch(
  WidgetTester tester,
  MobileAppFixture fixture,
  _PublishedSample sample,
) => _openBranchByName(
  tester,
  fixture,
  branchName: sample.branch,
  expectedEdit: sample.edit,
);

void _expectPublishedEpubRevision(
  Uint8List original,
  Uint8List revised,
  _PublishedSample sample,
) {
  final before = ZipDecoder().decodeBytes(original);
  final after = ZipDecoder().decodeBytes(revised);
  expect(
    after.files.map((file) => file.name),
    unorderedEquals(before.files.map((file) => file.name)),
  );
  final changes = [
    for (final entry in before.files.where((entry) => entry.isFile))
      if (sha256.convert(entry.content) !=
          sha256.convert(after.findFile(entry.name)!.content))
        entry.name,
  ];
  expect(changes, hasLength(1));
  expect(changes.single, endsWith(sample.chapterPath));
  final prior = utf8.decode(before.findFile(changes.single)!.content);
  final edited = utf8.decode(after.findFile(changes.single)!.content);
  expect(prior, contains(sample.quote));
  expect(prior, isNot(contains(sample.edit)));
  expect(edited, contains(sample.edit));
  if (sample == _technicalSample) {
    final expected = XmlDocument.parse(
      prior.replaceFirst(sample.quote, sample.edit),
    );
    expect(expected.findAllElements('pre'), isNotEmpty);
    expect(XmlDocument.parse(edited).toXmlString(), expected.toXmlString());
  }
}
