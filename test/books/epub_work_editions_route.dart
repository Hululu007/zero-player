part of 'epub_revision_test.dart';

Future<void> verifyPublicationEpubEditionRoute(
  WidgetTester tester, {
  bool keepEvidence = false,
}) async {
  final source = MobileAppFixture();
  await tester.runAsync(source.initialize);
  addTearDown(() => _closeReader(tester, source, keepEvidence: keepEvidence));
  final previous = FileSelectorPlatform.instance;
  final picked = _EditionPicker(source.directory);
  FileSelectorPlatform.instance = picked;
  addTearDown(() => FileSelectorPlatform.instance = previous);
  final original = File('${source.directory.path}/航路.EPUB');
  final raw = _fixtureEpub(nested: true);
  final counters = PerformanceCounters.enabled;
  PerformanceCounters.enabled = true;
  addTearDown(() => PerformanceCounters.enabled = counters);
  final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(paths, (_) async => source.directory.path);
  addTearDown(() => messenger.setMockMethodCallHandler(paths, null));

  await tester.runAsync(() => original.writeAsBytes(raw));
  final managed = await _openFromPublicationShelf(tester, source, original);
  await _adoptThroughReader(tester, source);
  await _openBranchByName(tester, source);
  await _lockEditionFact(tester, source);
  await _exportEditionFormats(tester, source, picked, raw);
  await _routeTap(tester, source, find.text('关闭'));
  await tester.pumpAndSettle();
  await _shelfEditionAction(tester, source, '备份作品包');
  await source.waitFor(tester, () => find.text('已保存作品包').evaluate().isNotEmpty);
  expect(await tester.runAsync(original.readAsBytes), raw);
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.runAsync(() async {
    await source.services.close();
    await original.delete();
    await managed.delete();
  });

  final restored = MobileAppFixture();
  await tester.runAsync(restored.initialize);
  addTearDown(() => restored.finish(tester));
  await tester.pumpWidget(_publicationShelf(restored.services));
  await _restoreThroughShelf(tester, restored, raw, picked);
  await _openBranchByName(tester, restored);
  await _verifyRestoredFact(tester, restored);
  await _routeTap(tester, restored, find.widgetWithText(FilledButton, '阅读此版本'));
  await restored.waitFor(tester, () {
    final reader = find.byType(RichReaderPage).hitTestable();
    return reader.evaluate().length == 1 &&
        tester.widget<RichReaderPage>(reader).editionLabel ==
            '$_mainBranch · 版本 3' &&
        find
            .textContaining(_firstEdit, findRichText: true)
            .hitTestable()
            .evaluate()
            .isNotEmpty;
  });
  final viewport = tester.widget<EpubHtmlViewport>(
    find.byType(EpubHtmlViewport),
  );
  expect(
    viewport.source.text,
    contains('Alpha $_quote stopBeta $_firstEdit tail'),
  );
  await _openLocalReader(tester, restored, picked.revised);
  await restored.waitFor(
    tester,
    () => find
        .textContaining(_firstEdit, findRichText: true)
        .hitTestable()
        .evaluate()
        .isNotEmpty,
  );
  final independent = tester.widget<RichReaderPage>(
    find.byType(RichReaderPage),
  );
  final edited = sha256.convert(
    (await tester.runAsync(picked.revised.readAsBytes))!,
  );
  expect(independent.editionLabel, isNull);
  expect(independent.book.uri.path, edited.toString());
  expect(edited, isNot(sha256.convert(raw)));
  expect(PerformanceCounters.snapshot()['network.started'] ?? 0, requests);
  expect(tester.takeException(), isNull);
  if (keepEvidence) {
    debugPrint('EPUB work package evidence: ${source.directory.path}');
  }
}

Future<void> _exportEditionFormats(
  WidgetTester tester,
  MobileAppFixture source,
  _EditionPicker picked,
  Uint8List raw,
) async {
  await _routeTap(tester, source, find.widgetWithText(FilledButton, '另存 EPUB'));
  await source.waitFor(
    tester,
    () => find.text('已另存 EPUB').evaluate().isNotEmpty,
  );
  _verifyArchive(
    raw,
    (await tester.runAsync(picked.revised.readAsBytes))!,
    'Alpha $_quote stopBeta $_firstEdit tail',
  );
  for (final (label, extension) in [
    ('普通文本 (.txt)', 'TXT'),
    ('Markdown (.md)', 'MD'),
  ]) {
    await _routeTap(tester, source, find.widgetWithText(FilledButton, '另存文本'));
    await _routeTap(tester, source, find.text(label));
    await source.waitFor(
      tester,
      () => find.text('已另存 $extension').evaluate().isNotEmpty,
    );
    final file = picked.textFile(extension.toLowerCase());
    final content = (await tester.runAsync(file.readAsString))!;
    expect(content, contains(_firstEdit));
    expect(
      content.indexOf('First chapter'),
      lessThan(content.indexOf('Second chapter')),
    );
    expect(content, contains('Original ending.'));
    if (extension == 'MD') expect(content, contains('## Second chapter'));
  }
}

Future<void> _adoptThroughReader(
  WidgetTester tester,
  MobileAppFixture source, {
  Future<void> Function()? selectText,
  String replacement = _firstEdit,
  String branchName = _mainBranch,
}) async {
  await source.waitFor(
    tester,
    () => find.byType(EpubHtmlViewport).evaluate().isNotEmpty,
  );
  final reader = find.byType(RichReaderPage);
  final book = tester.widget<RichReaderPage>(reader).book;
  Future<void> select() async {
    await (selectText?.call() ??
        _selectForRevision(tester, acrossParagraphs: false));
    await _routeTap(tester, source, find.text('创意改写'));
  }

  await select();
  await _routeTap(tester, source, find.text('取消'));
  await tester.pumpAndSettle();
  expect(
    await tester.runAsync(
      () => source.services.books.store.readBookValue(
        book,
        BookCreativeDrafts.storageKey(book),
      ),
    ),
    isNull,
  );
  await select();
  await _routeTap(tester, source, find.widgetWithText(FilledButton, '创建创意副本'));
  await _replaceEditionField(
    tester,
    source,
    find.widgetWithText(TextField, '本机试写'),
    replacement,
  );
  await _routeTap(tester, source, find.widgetWithText(FilledButton, '采用到分支'));
  final name = find.descendant(
    of: find.widgetWithText(AlertDialog, '分支名称'),
    matching: find.byType(TextField),
  );
  await _replaceEditionField(tester, source, name, branchName);
  await _routeTap(tester, source, find.widgetWithText(FilledButton, '确定'));
  await source.waitFor(
    tester,
    () => find.text('已采用到 EPUB 分支').evaluate().isNotEmpty,
  );
  await _routeTap(tester, source, find.text('关闭'));
  await tester.pumpAndSettle();
  Navigator.of(tester.element(reader)).pop();
  await tester.pumpAndSettle();
}

Future<void> _lockEditionFact(
  WidgetTester tester,
  MobileAppFixture fixture, {
  String subject = '双灯',
  String property = '含义',
  String fact = _lockedFact,
}) async {
  await _routeTap(tester, fixture, find.text('设定与提纲'));
  await _routeTap(tester, fixture, find.widgetWithText(FilledButton, '添加设定'));
  for (final (field, text) in [
    ('人物或事物', subject),
    ('属性或关系', property),
    ('设定内容', fact),
  ]) {
    await _replaceEditionField(
      tester,
      fixture,
      find.widgetWithText(TextField, field),
      text,
    );
  }
  await _routeTap(tester, fixture, find.widgetWithText(FilledButton, '保存'));
  await _routeTap(tester, fixture, find.byTooltip('锁定条目'));
  await fixture.waitFor(
    tester,
    () => find.byTooltip('解除锁定').hitTestable().evaluate().isNotEmpty,
  );
  await _routeTap(tester, fixture, find.text('关闭'));
  await fixture.waitFor(
    tester,
    () => find.text('版本 3').hitTestable().evaluate().isNotEmpty,
  );
}

Future<void> _restoreThroughShelf(
  WidgetTester tester,
  MobileAppFixture fixture,
  Uint8List raw,
  _EditionPicker picked, {
  String originalName = '航路.EPUB',
}) async {
  final open = find.text('本地导入');
  final restore = find.widgetWithText(FilledButton, '恢复作品');
  await _routeTap(tester, fixture, open);
  await fixture.waitFor(
    tester,
    () => restore.hitTestable().evaluate().isNotEmpty,
  );
  expect(find.text(originalName), findsOneWidget);
  expect(find.text('1 条分支 · 3 个历史版本'), findsOneWidget);
  await _routeTap(tester, fixture, find.text('取消'));
  await tester.pumpAndSettle();
  expect(
    await tester.runAsync(fixture.services.publications.library.holdings),
    isEmpty,
  );
  await _routeTap(tester, fixture, open);
  await _routeTap(tester, fixture, restore);
  await fixture.waitFor(tester, () => find.text('图书已入库').evaluate().isNotEmpty);
  await _shelfEditionAction(tester, fixture, '导出图书文件');
  await fixture.waitFor(tester, () => picked.copy.existsSync());
  expect(
    sha256.convert((await tester.runAsync(picked.copy.readAsBytes))!),
    sha256.convert(raw),
  );
  await tester.pumpAndSettle();
}

Future<void> _verifyRestoredFact(
  WidgetTester tester,
  MobileAppFixture fixture, {
  String content = _lockedFact,
}) async {
  await _routeTap(tester, fixture, find.text('设定与提纲'));
  final fact = find.textContaining(content).hitTestable();
  await fixture.waitFor(tester, () => fact.evaluate().isNotEmpty);
  expect(find.textContaining('已锁定').hitTestable(), findsOneWidget);
  await _routeTap(tester, fixture, find.text('关闭'));
}

Future<void> _openBranchByName(
  WidgetTester tester,
  MobileAppFixture fixture, {
  String branchName = _mainBranch,
  String expectedEdit = _firstEdit,
}) async {
  await _shelfEditionAction(tester, fixture, '阅读分支');
  await _routeTap(tester, fixture, find.widgetWithText(ListTile, branchName));
  await fixture.waitFor(
    tester,
    () => find
        .widgetWithText(SelectableText, expectedEdit)
        .hitTestable()
        .evaluate()
        .isNotEmpty,
  );
}

Future<void> _shelfEditionAction(
  WidgetTester tester,
  MobileAppFixture fixture,
  String action,
) async {
  await _routeTap(tester, fixture, find.byTooltip('图书操作'));
  await _routeTap(tester, fixture, find.text(action));
}

Future<void> _routeTap(
  WidgetTester tester,
  MobileAppFixture fixture,
  Finder finder,
) async {
  final visible = finder.hitTestable();
  await fixture.waitFor(tester, () => visible.evaluate().length == 1);
  await tester.tap(visible);
  await tester.pump();
}

Future<void> _replaceEditionField(
  WidgetTester tester,
  MobileAppFixture fixture,
  Finder field,
  String value,
) async {
  await fixture.waitFor(tester, () => field.evaluate().length == 1);
  await tester.ensureVisible(field);
  await _routeTap(tester, fixture, field);
  final editor = tester.state<EditableTextState>(
    find.descendant(of: field, matching: find.byType(EditableText)),
  );
  editor.userUpdateTextEditingValue(
    TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    ),
    SelectionChangedCause.keyboard,
  );
  await tester.pump();
}

final class _EditionPicker extends FileSelectorPlatform {
  _EditionPicker(Directory root, {this.branchName = _mainBranch})
    : archive = File('${root.path}/离线航路.zpwork'),
      revised = File('${root.path}/已采用.EPUB'),
      copy = File('${root.path}/原件另存.EPUB');
  final File archive, revised, copy;
  final String branchName;
  File? nextInput;
  File textFile(String extension) =>
      File('${archive.parent.path}/正文.$extension');

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    final file = nextInput ?? archive;
    nextInput = null;
    return XFile(file.path);
  }

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    final name = options.suggestedName!;
    final ext = name.split('.').last;
    if (ext == 'txt' || ext == 'md') {
      return FileSaveLocation(textFile(ext).path);
    }
    final target = name.endsWith('.zpwork')
        ? archive
        : name.contains(branchName)
        ? revised
        : copy;
    return FileSaveLocation(target.path);
  }
}
