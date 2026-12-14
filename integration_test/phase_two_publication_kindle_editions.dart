part of 'phase_two_publication_kindle_revision_test.dart';

const _kindleBranch = '校订本';
const _kindleFact = '回程使用同一张离线地图。';
const _kindleFirst = 'Technical introduction.';
const _kindleSecond = 'Technical trail stays on the map.';
const _kindleAdopted = 'Revised trail stays on the map.';
const _kindleAppendix = 'Appendix confirms the route.';
const _kindleNewAppendix = 'Afterword confirms the route.';
const _kindleUnaffected = 'The original map remains intact.';
const _kindleJumpLabel = '前往路线标记';
const _kindleMarker = '<p id="route-marker">';
const _kindleMarkerText = '桥边标记 🐾';
const _documentsChannel = MethodChannel('zero_player/publications_files');

Future<void> _verifyKindleBranch(
  WidgetTester tester,
  String extension, {
  bool combined = false,
}) async {
  final layout = combined ? 'COMBO' : extension;
  final root = await (await getTemporaryDirectory()).createTemp(
    'kindle-branches-$layout-',
  );
  final source = await Directory(p.join(root.path, 'source')).create();
  final output = await Directory(p.join(root.path, 'round-trip')).create();
  final files = _KindleEditionFiles(output, extension, combined: combined);
  final raw = _kindleBranchFixture(extension, combined: combined);
  final original = await File(
    p.join(source.path, files.originalName),
  ).writeAsBytes(raw);
  final services = _kindleServices(source);
  final previous = FileSelectorPlatform.instance;
  final counters = PerformanceCounters.enabled;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  FileSelectorPlatform.instance = files;
  if (Platform.isAndroid) {
    messenger.setMockMethodCallHandler(_channel, files.writeAndroid);
    messenger.setMockMethodCallHandler(_documentsChannel, files.readAndroid);
  }
  PerformanceCounters.enabled = true;
  final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;
  try {
    await _createKindleBranch(tester, services, original, files);
    await _verifyKindleOutput(files, raw);
    expect(await original.readAsBytes(), raw);
    await _closeKindleLibrary(tester, services);
    final owned = await root.resolveSymbolicLinks();
    expect(p.isWithin(owned, await source.resolveSymbolicLinks()), isTrue);
    final detached = p.join(owned, 'offline-source');
    expect(p.isWithin(owned, detached), isTrue);
    await source.rename(detached);
    expect(await original.exists(), isFalse);
    await _restoreKindleBranch(tester, root, files, raw);
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, requests);
    expect(tester.takeException(), isNull);
    debugPrint('Kindle $layout work package evidence: ${output.path}');
  } finally {
    FileSelectorPlatform.instance = previous;
    if (Platform.isAndroid) {
      messenger.setMockMethodCallHandler(_channel, null);
      messenger.setMockMethodCallHandler(_documentsChannel, null);
    }
    await _closeKindleLibrary(tester, services);
    PerformanceCounters.enabled = counters;
  }
}

Uint8List _kindleBranchFixture(String extension, {required bool combined}) {
  final kf8 = extension == 'AZW3' || combined;
  final body =
      '<h1>Route notes</h1><p>$_kindleFirst</p>'
      '<p style="text-align:center">$_kindleSecond</p>'
      '<mbp:pagebreak/><h1>Route appendix</h1><p>$_kindleAppendix</p>'
      '<mbp:pagebreak/><p id="original-map">$_kindleUnaffected</p>';
  final plain = kf8
      ? sampleFragmentedKindle(
          [
            (
              skeleton: [
                '<h1>Route notes</h1><p>',
                '</p><p style="text-align:center">',
                '</p><p><a href="$kindleFixturePosition">$_kindleJumpLabel</a></p>',
              ],
              fragments: [_kindleFirst, _kindleSecond],
            ),
            (
              skeleton: ['<h1>Route appendix</h1>', ''],
              fragments: [
                '<p>$_kindleAppendix</p>$_kindleMarker$_kindleMarkerText</p>',
              ],
            ),
            (
              skeleton: ['<p id="original-map">', '</p>'],
              fragments: [_kindleUnaffected],
            ),
          ],
          navigation: (fragment: 2, marker: _kindleMarker),
        )
      : sampleKindle(markup: '<html><body>$body</body></html>');
  final packed = sampleHuffmanKindle(plain, navigationTrailer: kf8);
  if (!combined) return packed;
  return sampleCombinedKindle(
    packed,
    '<html><head><guide><reference type="text" filepos=$mobiFixtureFilePosition />'
    '</guide></head><body>'
    '<h1>Classic contents</h1><p><a filepos=$mobiFixtureFilePosition>Checkpoint</a></p>'
    '<mbp:pagebreak/><h1>Route notes</h1> <p>$_kindleFirst</p>'
    '<div>$_kindleSecond</div>'
    '<p><a filepos="$mobiFixtureFilePosition">$_kindleJumpLabel</a></p>'
    '<mbp:pagebreak/><h1>Route appendix</h1> <p>$_kindleAppendix</p>'
    '$_kindleMarker$_kindleMarkerText</p>'
    '<mbp:pagebreak/><p id="original-map">$_kindleUnaffected</p>'
    '<img recindex=00001 alt="" /></body></html>',
    marker: _kindleMarker,
  );
}

AppServices _kindleServices(Directory root) => AppServices.scoped(
  root,
  AppDatabase(File(p.join(root.path, 'kindle.sqlite'))),
);

Future<void> _closeKindleLibrary(
  WidgetTester tester,
  AppServices services,
) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
  await services.close();
}

Future<void> _createKindleBranch(
  WidgetTester tester,
  AppServices services,
  File original,
  _KindleEditionFiles files,
) async {
  final digest = (await sha256.bind(original.openRead()).single).toString();
  await _openBook(tester, services, original, digest);
  final book = tester.widget<RichReaderPage>(find.byType(RichReaderPage)).book;
  await _selectKindleWords(tester, _kindleSecond, _quote);
  await _tapKindle(tester, find.text('取消'));
  await tester.pumpAndSettle();
  expect(
    await services.books.store.readBookValue(
      book,
      BookCreativeDrafts.storageKey(book),
    ),
    isNull,
  );
  expect(
    (await services.publications.library.readEditionHistory(book)).branches,
    isEmpty,
  );
  expect(files.saveChoices, 0);

  await _backFromKindleReader(tester);
  await _waitForKindleShelf(tester);
  await _tapKindle(tester, find.widgetWithText(ListTile, 'Kindle 格式示例'));
  await _selectKindleWords(tester, _kindleSecond, _quote);
  await _adoptKindleSelection(tester, 'Revised', first: true);
  await _tapKindle(tester, find.byTooltip('阅读菜单'));
  await _tapKindle(tester, find.byTooltip('下一章'));
  await _selectKindleWords(tester, _kindleAppendix, 'Appendix');
  await _adoptKindleSelection(tester, 'Afterword', first: false);
  await _backFromKindleReader(tester);
  await _openKindleBranchDialog(tester);
  await _lockKindleFact(tester);
  await _saveKindleEdition(tester);
  await _tapKindle(tester, find.text('关闭'));
  await _kindleShelfAction(tester, '备份作品包');
  await _until(tester, () => find.text('已保存作品包').evaluate().isNotEmpty);
}

Future<void> _selectKindleWords(
  WidgetTester tester,
  String passage,
  String quote,
) async {
  final line = find
      .descendant(
        of: find.byType(EpubHtmlViewport),
        matching: find.text(passage, findRichText: true),
      )
      .hitTestable();
  await _until(
    tester,
    () => line.evaluate().length == 1,
    description: () => 'Visible Kindle passage: $passage',
  );
  await tester.pumpAndSettle();
  final render = tester.renderObject<RenderParagraph>(line);
  final offset = render.text.toPlainText().indexOf(quote);
  expect(offset, isNonNegative);
  final bounds = render
      .getBoxesForSelection(
        TextSelection(baseOffset: offset, extentOffset: offset + quote.length),
      )
      .map((box) => box.toRect())
      .reduce((a, b) => a.expandToInclude(b));
  if (Platform.isWindows) {
    final from = render.localToGlobal(
      Offset(bounds.left + .1, bounds.center.dy),
    );
    final to = render.localToGlobal(
      Offset(bounds.right - .1, bounds.center.dy),
    );
    final drag = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
    await drag.moveTo(Offset.lerp(from, to, .55)!);
    await tester.pump(const Duration(milliseconds: 20));
    await drag.moveTo(to);
    await drag.up();
    await tester.pump();
    final click = await tester.startGesture(
      render.localToGlobal(bounds.center),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await click.up();
  } else {
    await tester.longPressAt(render.localToGlobal(bounds.center));
  }
  final viewport = tester.state<EpubHtmlViewportState>(
    find.byType(EpubHtmlViewport),
  );
  await _until(
    tester,
    () => viewport.selectedRange != null,
    description: () => 'Selection for $quote on $passage',
  );
  final shown = viewport.widget.source.text;
  final start = shown.indexOf(passage);
  expect(start, isNonNegative);
  final from = start + passage.indexOf(quote);
  expect(viewport.selectedRange, (start: from, end: from + quote.length));
  final creative = find.text('创意改写').hitTestable();
  final overflow = find
      .descendant(
        of: find.byType(TextSelectionToolbar),
        matching: find.byIcon(Icons.more_vert),
      )
      .hitTestable();
  await _until(
    tester,
    () => creative.evaluate().isNotEmpty || overflow.evaluate().isNotEmpty,
  );
  if (creative.evaluate().isEmpty) await _tapKindle(tester, overflow);
  await _tapKindle(tester, creative);
  await _until(tester, () => find.text('创建创意副本').evaluate().isNotEmpty);
}

Future<void> _adoptKindleSelection(
  WidgetTester tester,
  String replacement, {
  required bool first,
}) async {
  await _tapKindle(tester, find.widgetWithText(FilledButton, '创建创意副本'));
  await _until(tester, () => _draftEditor.evaluate().length == 1);
  expect(
    tester.widget<TextField>(_draftEditor).controller!.text,
    first ? _quote : 'Appendix',
  );
  await _typeDraft(tester, replacement);
  final adopt = find.widgetWithText(FilledButton, '采用到分支');
  await tester.ensureVisible(adopt);
  await _tapKindle(tester, adopt);
  if (first) {
    final name = find.descendant(
      of: find.widgetWithText(AlertDialog, '分支名称'),
      matching: find.byType(TextField),
    );
    await _fillKindleField(tester, name, _kindleBranch);
    await _tapKindle(tester, find.widgetWithText(FilledButton, '确定'));
  } else {
    await _tapKindle(tester, find.widgetWithText(ListTile, _kindleBranch));
  }
  await _until(
    tester,
    () => find.textContaining('已采用到 ').evaluate().isNotEmpty,
  );
  await _tapKindle(tester, find.text('关闭'));
  await tester.pumpAndSettle();
}

Future<void> _lockKindleFact(WidgetTester tester) async {
  await _tapKindle(tester, find.text('设定与提纲'));
  await _tapKindle(tester, find.widgetWithText(FilledButton, '添加设定'));
  for (final (label, value) in [
    ('人物或事物', '地图'),
    ('属性或关系', '回程'),
    ('设定内容', _kindleFact),
  ]) {
    await _fillKindleField(
      tester,
      find.widgetWithText(TextField, label),
      value,
    );
  }
  await _tapKindle(tester, find.widgetWithText(FilledButton, '保存'));
  await _tapKindle(tester, find.byTooltip('锁定条目'));
  await _until(
    tester,
    () => find.byTooltip('解除锁定').hitTestable().evaluate().isNotEmpty,
  );
  await _tapKindle(tester, find.text('关闭'));
  await _until(
    tester,
    () => find.text('版本 4').hitTestable().evaluate().length == 1,
  );
}

Future<void> _saveKindleEdition(WidgetTester tester) async {
  await _tapKindle(tester, find.widgetWithText(FilledButton, '另存 Kindle'));
  await _until(tester, () => find.text('已另存 Kindle').evaluate().isNotEmpty);
  for (final (label, extension) in [
    ('普通文本 (.txt)', 'TXT'),
    ('Markdown (.md)', 'MD'),
  ]) {
    await _tapKindle(tester, find.widgetWithText(FilledButton, '另存文本'));
    await _tapKindle(tester, find.text(label));
    await _until(
      tester,
      () => find.text('已另存 $extension').evaluate().isNotEmpty,
    );
  }
}

Future<void> _verifyKindleOutput(
  _KindleEditionFiles files,
  Uint8List raw,
) async {
  final revised = await files.revised.readAsBytes();
  final parsed = await readKindleBookOffThread(revised);
  final before = await readKindleBookOffThread(raw);
  expect(await detectPublicationFormat(files.revised), files.format);
  expect(
    parsed.sections.map((section) => section.title),
    before.sections.map((section) => section.title),
  );
  final expected = [
    for (final section in before.sections)
      EpubSource.canonicalText(section.html)
          .replaceFirst(_kindleSecond, _kindleAdopted)
          .replaceFirst(_kindleAppendix, _kindleNewAppendix),
  ];
  expect([
    for (final section in parsed.sections)
      EpubSource.canonicalText(section.html),
  ], expected);
  if (files.combined) {
    final classic = readKindleBook(raw, legacy: true);
    final saved = readKindleBook(revised, legacy: true);
    expect(
      saved.sections.map((section) => EpubSource.canonicalText(section.html)),
      classic.sections.map(
        (section) => EpubSource.canonicalText(section.html)
            .replaceFirst(_kindleSecond, _kindleAdopted)
            .replaceFirst(_kindleAppendix, _kindleNewAppendix),
      ),
    );
  }
  for (final file in [files.text('txt'), files.text('md')]) {
    final contents = await file.readAsString();
    var previous = -1;
    for (final phrase in [
      _kindleFirst,
      _kindleAdopted,
      _kindleNewAppendix,
      _kindleUnaffected,
    ]) {
      final position = contents.indexOf(phrase);
      expect(position, greaterThan(previous));
      previous = position;
    }
  }
}

Future<void> _restoreKindleBranch(
  WidgetTester tester,
  Directory root,
  _KindleEditionFiles files,
  Uint8List raw,
) async {
  final folder = await Directory(p.join(root.path, 'restored')).create();
  final services = _kindleServices(folder);
  final module = services.publications;
  try {
    await services.settings.load();
    await services.supervision.load();
    await module.workflow.initialize();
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
    final open = find.text('本地导入');
    await _tapKindle(tester, open);
    await _until(
      tester,
      () => find.text('1 条分支 · 4 个历史版本').evaluate().isNotEmpty,
    );
    expect(find.text(files.originalName), findsOneWidget);
    await _tapKindle(tester, find.text('取消'));
    final shelfProgress = find.descendant(
      of: find.byType(PublicationsPage),
      matching: find.byType(LinearProgressIndicator),
    );
    final restore = find.widgetWithText(FilledButton, '恢复作品');
    await _until(
      tester,
      () => restore.evaluate().isEmpty && shelfProgress.evaluate().isEmpty,
      description: () => 'The cancelled work import released the shelf',
    );
    expect(await module.library.holdings(), isEmpty);
    await _tapKindle(tester, open);
    await _tapKindle(tester, restore);
    await _until(tester, () => find.text('图书已入库').evaluate().isNotEmpty);
    final holding = (await module.library.holdings()).single;
    expect(holding.format, files.format);
    final token = CancellationToken();
    final opened = await module.library.open(holding, token);
    try {
      expect(
        await module.library.originalFilename(holding, opened),
        files.originalName,
      );
      expect(await opened.file.readAsBytes(), raw);
    } finally {
      await module.space.unlease(opened.lease);
    }
    final work = await PublicationWorkFile.read(files.work, token, token.check);
    expect(work.original.digest, sha256.convert(raw).toString());
    expect(work.editions!.revisions, hasLength(4));
    await _kindleShelfAction(tester, '导出图书文件');
    await _until(tester, () => files.original.existsSync());
    expect(await files.original.readAsBytes(), raw);
    await _verifyKindleHistory(
      tester,
      navigable: files.extension == 'AZW3' || files.combined,
    );
  } finally {
    await _closeKindleLibrary(tester, services);
  }
}

Future<void> _verifyKindleHistory(
  WidgetTester tester, {
  required bool navigable,
}) async {
  await _openKindleBranchDialog(tester);
  await _tapKindle(tester, find.text('设定与提纲'));
  await _until(
    tester,
    () => find.textContaining(_kindleFact).hitTestable().evaluate().isNotEmpty,
  );
  expect(find.textContaining('已锁定').hitTestable(), findsOneWidget);
  await _tapKindle(tester, find.text('关闭'));
  await _tapKindle(tester, find.widgetWithText(FilledButton, '阅读此版本'));
  await _expectKindleVersion(tester, 4, _kindleNewAppendix);
  if (navigable) await _followKindleCheckpoint(tester);
  await _backFromKindleReader(tester);
  final dropdown = find.byType(DropdownButton<String>).hitTestable();
  await _until(
    tester,
    () =>
        dropdown.evaluate().length == 1 &&
        tester.widget<DropdownButton<String>>(dropdown).onChanged != null,
  );
  await _tapKindle(tester, dropdown);
  await _tapKindle(tester, find.text('版本 1'));
  await _tapKindle(tester, find.widgetWithText(FilledButton, '阅读此版本'));
  await _expectKindleVersion(tester, 1, _kindleAppendix);
}

Future<void> _followKindleCheckpoint(WidgetTester tester) async {
  await _tapKindle(tester, find.byTooltip('阅读菜单'));
  await _tapKindle(tester, find.byTooltip('上一章'));
  final viewport = find.byType(EpubHtmlViewport).hitTestable();
  final link = find
      .descendant(
        of: viewport,
        matching: find.text(_kindleJumpLabel, findRichText: true),
      )
      .hitTestable();
  await _until(
    tester,
    () => link.evaluate().length == 1,
    description: () => 'The AZW3 link is visible in the previous chapter',
  );
  final paragraph = tester.renderObject<RenderParagraph>(link);
  final glyph = paragraph
      .getBoxesForSelection(const TextSelection(baseOffset: 0, extentOffset: 1))
      .first;
  await tester.tapAt(paragraph.localToGlobal(glyph.toRect().center));
  await _until(
    tester,
    () {
      if (viewport.evaluate().length != 1) return false;
      final view = tester.widget<EpubHtmlViewport>(viewport);
      final anchor = view.source.destinations['route-marker'];
      return anchor != null &&
          anchor > 0 &&
          view.sourceOffset == anchor &&
          view.source.text.contains(_kindleNewAppendix);
    },
    description: () {
      if (viewport.evaluate().length != 1) {
        return 'The reading viewport is absent';
      }
      final view = tester.widget<EpubHtmlViewport>(viewport);
      return 'Expected checkpoint ${view.source.destinations['route-marker']} '
          'but got ${view.sourceOffset} in ${view.source.text}';
    },
  );
}

Future<void> _expectKindleVersion(
  WidgetTester tester,
  int version,
  String appendix,
) async {
  final reader = find.byType(RichReaderPage).hitTestable();
  await _until(
    tester,
    () =>
        reader.evaluate().length == 1 &&
        tester.widget<RichReaderPage>(reader).editionLabel ==
            '$_kindleBranch · 版本 $version' &&
        find.byType(EpubHtmlViewport).hitTestable().evaluate().length == 1,
  );
  final selected = tester.widget<RichReaderPage>(reader);
  expect(selected.document!.readOnly, isTrue);
  final sections = selected.preparedSections!;
  expect(sections.length, 3);
  final bodies = [
    for (final section in sections) EpubSource.canonicalText(section.html),
  ];
  expect(bodies.first, contains(_kindleFirst));
  expect(bodies.first, contains(_kindleAdopted));
  expect(bodies[1], contains(appendix));
  expect(bodies.last, contains(_kindleUnaffected));
  final viewport = tester.widget<EpubHtmlViewport>(
    find.byType(EpubHtmlViewport).hitTestable(),
  );
  expect(
    viewport.source.text,
    contains(version == 1 ? _kindleAdopted : appendix),
  );
}

Future<void> _backFromKindleReader(WidgetTester tester) async {
  final reader = find.byType(RichReaderPage).hitTestable();
  await _until(tester, () => reader.evaluate().length == 1);
  Navigator.of(tester.element(reader), rootNavigator: true).pop();
  await _until(
    tester,
    () => find.byType(RichReaderPage, skipOffstage: false).evaluate().isEmpty,
  );
}

Future<void> _waitForKindleShelf(WidgetTester tester) async {
  final shelf = find.byType(PublicationsPage);
  final busy = find.descendant(
    of: shelf,
    matching: find.byType(LinearProgressIndicator),
  );
  await _until(
    tester,
    () => shelf.evaluate().length == 1 && busy.evaluate().isEmpty,
    description: () => 'Publication shelf ready for the next action',
  );
}

Future<void> _openKindleBranchDialog(WidgetTester tester) async {
  await _kindleShelfAction(tester, '阅读分支');
  await _tapKindle(tester, find.widgetWithText(ListTile, _kindleBranch));
  await _until(
    tester,
    () => find.widgetWithText(AlertDialog, _kindleBranch).evaluate().isNotEmpty,
  );
}

Future<void> _kindleShelfAction(WidgetTester tester, String action) async {
  await _waitForKindleShelf(tester);
  await _tapKindle(tester, find.byTooltip('图书操作'));
  await _tapKindle(tester, find.text(action));
}

Future<void> _tapKindle(WidgetTester tester, Finder finder) async {
  final hit = finder.hitTestable();
  await _until(
    tester,
    () => hit.evaluate().length == 1,
    description: () => '$finder',
  );
  await tester.tap(hit);
  await tester.pump();
}

Future<void> _fillKindleField(
  WidgetTester tester,
  Finder field,
  String text,
) async {
  await _until(tester, () => field.evaluate().length == 1);
  await tester.ensureVisible(field);
  await _tapKindle(tester, field);
  final editor = tester.state<EditableTextState>(
    find.descendant(of: field, matching: find.byType(EditableText)),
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

final class _KindleEditionFiles extends FileSelectorPlatform {
  _KindleEditionFiles(this.folder, this.extension, {required this.combined});
  final Directory folder;
  final String extension;
  final bool combined;
  int saveChoices = 0;
  File? _androidFile;
  bool _read = false;
  late final requested = PublicationFormat.fromName(originalName)!;
  PublicationFormat get format =>
      requested == PublicationFormat.azw ? PublicationFormat.mobi : requested;
  String get originalName => 'Guide.$extension';
  File get work => File(p.join(folder.path, 'Guide.zpwork'));
  File get revised => File(p.join(folder.path, 'edition.$extension'));
  File get original => File(p.join(folder.path, 'original.$extension'));
  File text(String extension) =>
      File(p.join(folder.path, 'edition.$extension'));

  File _target(String name, {String? mime}) {
    saveChoices++;
    final suffix = p.extension(name);
    if (suffix == '.zpwork') return work;
    if (suffix == '.txt' || suffix == '.md') return text(suffix.substring(1));
    expect(suffix, '.$extension');
    if (mime != null) expect(mime, requested.mimeType);
    if (name.contains(_kindleBranch)) return revised;
    expect(name, originalName);
    return original;
  }

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => XFile(work.path);

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async => FileSaveLocation(_target(options.suggestedName!).path);

  Future<Object?> writeAndroid(MethodCall call) async {
    final args = call.arguments as Map;
    switch (call.method) {
      case 'chooseProtectedBookExport':
        _androidFile = _target(
          args['name'] as String,
          mime: (args['publicationTargetMime'] ?? args['mime']) as String,
        );
        return true;
      case 'writeProtectedBookExport':
        await File(args['path'] as String).copy(_androidFile!.path);
        return null;
      case 'finishProtectedBookExport':
        _androidFile = null;
        return args['commit'] == true;
      default:
        throw MissingPluginException(call.method);
    }
  }

  Future<Object?> readAndroid(MethodCall call) async {
    switch (call.method) {
      case 'choose':
        _read = false;
        return {'name': p.basename(work.path), 'size': await work.length()};
      case 'read':
        if (_read) return Uint8List(0);
        _read = true;
        return work.readAsBytes();
      case 'release':
        return null;
      default:
        throw MissingPluginException(call.method);
    }
  }
}
