part of 'phase_two_work_edition_test.dart';

const _localQuote = '山路😊';
const _localChange = '新码头😀';
const _localFile = '离线山路.TXT';
const _chapterBranch = '转往码头';
const _wholeBranch = '码头路线';
const _localFact = '旗帜朝岸表示靠泊。';

Future<void> _localTxtWorkRoundTrip(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('zero-local-txt-work-');
  final input = File('${root.path}/$_localFile');
  final archive = File('${root.path}/backup.zpwork');
  final edited = File('${root.path}/edition.TXT');
  final copy = File('${root.path}/original.TXT');
  final picker = FileSelectorPlatform.instance;
  final counters = PerformanceCounters.enabled;
  final raw = [
    0xef,
    0xbb,
    0xbf,
    ...utf8.encode(
      '第一章\r\n先走$_localQuote。\r\n\r\n再走$_localQuote。\r\n第二章\r\n旧码头保持不变。\r\n',
    ),
  ];
  try {
    PerformanceCounters.enabled = true;
    final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;
    await input.writeAsBytes(raw);
    final source = AppServices.scoped(
      Directory('${root.path}/source'),
      AppDatabase.memory(),
    );
    try {
      final book = await source.books.importLocal(input);
      expect((await source.books.store.entry(book))!.chapters.length, 2);
      await tester.pumpWidget(
        MaterialApp(
          home: BookDetailPage(services: source, initial: book),
        ),
      );
      await _adoptLocalTxtSelection(tester, source, book);
      await _saveLocalTxtWork(tester, archive, edited);
      final reopened = await source.books.importLocal(edited);
      final chapters = (await source.books.store.entry(reopened))!.chapters;
      expect(chapters.map((chapter) => chapter.title), ['第一章', '第二章']);
      expect(
        await source.books.store.text(reopened, chapters.first),
        '第一章\n先走$_localQuote。\n\n再走$_localChange。',
      );
      expect(
        await source.books.store.text(reopened, chapters.last),
        '第二章\n旧码头保持不变。',
      );
      expect(await input.readAsBytes(), raw);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await source.close();
    }
    await input.delete();
    final destination = AppServices.scoped(
      Directory('${root.path}/destination'),
      AppDatabase.memory(),
    );
    try {
      await _openLocalTxtPackage(tester, destination, archive, copy);
      expect(await sha256.bind(copy.openRead()).first, sha256.convert(raw));
      expect(PerformanceCounters.snapshot()['network.started'] ?? 0, requests);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await destination.close();
    }
  } finally {
    PerformanceCounters.enabled = counters;
    FileSelectorPlatform.instance = picker;
    await root.delete(recursive: true);
  }
}

Future<void> _adoptLocalTxtSelection(
  WidgetTester tester,
  AppServices source,
  Book book,
) async {
  await _tap(tester, find.text('开始阅读'));
  final paragraph = find.textContaining('再走$_localQuote。', findRichText: true);
  Future<void> select() =>
      _selectLastQuote(tester, paragraph, _localQuote, '创意改写');

  await select();
  await _tap(tester, find.text('取消'));
  await tester.pumpAndSettle();
  expect(
    await source.books.store.readBookValue(
      book,
      BookCreativeDrafts.storageKey(book),
    ),
    isNull,
  );
  await select();
  await _tap(tester, find.widgetWithText(FilledButton, '创建创意副本'));
  await _changeTxtField(tester, '本机试写', _localChange);
  await _tap(tester, find.widgetWithText(FilledButton, '采用到分支'));
  await _changeTxtField(tester, '分支名称', _chapterBranch);
  await _tap(tester, find.widgetWithText(FilledButton, '采用'));
  await _until(
    tester,
    () => find.text('已采用到本章分支').evaluate().isNotEmpty,
    failure: () => _visibleTxtLabels(tester),
  );
  await _tap(tester, find.text('关闭'));
  await _chooseReadingTool(tester, '本章版本');
  await _tap(tester, find.widgetWithText(ExpansionTile, _chapterBranch));
  await _tap(tester, find.widgetWithText(ListTile, '版本 1'));
  await _lockLocalTxtFact(tester);
  await _tap(tester, find.text('加入全书分支'));
  await _changeTxtField(tester, '全书分支名称', _wholeBranch);
  await _tap(tester, find.text('加入章节版本'));
  await _until(tester, () => find.text('已加入全书分支').evaluate().isNotEmpty);
  await _tap(tester, find.text('关闭'));
  final reader = find.byType(BookReaderPage).hitTestable();
  Navigator.of(tester.element(reader)).pop();
  await tester.pumpAndSettle();
}

Future<void> _lockLocalTxtFact(WidgetTester tester) async {
  await _tap(tester, find.widgetWithText(TextButton, '设定与提纲'));
  final add = find.widgetWithText(FilledButton, '添加设定').hitTestable();
  await _until(
    tester,
    () =>
        add.evaluate().length == 1 &&
        tester.widget<FilledButton>(add).onPressed != null,
  );
  await _tap(tester, add);
  await _changeTxtField(tester, '人物或事物', '码头旗帜');
  await _changeTxtField(tester, '属性或关系', '靠泊信号');
  await _changeTxtField(tester, '设定内容', _localFact);
  await _tap(tester, find.widgetWithText(FilledButton, '保存'));
  await _tap(tester, find.byTooltip('锁定条目'));
  await _until(
    tester,
    () => find.byTooltip('解除锁定').hitTestable().evaluate().isNotEmpty,
    failure: () => _visibleTxtLabels(tester),
  );
  await _tap(tester, find.text('关闭'));
}

Future<void> _saveLocalTxtWork(
  WidgetTester tester,
  File archive,
  File edited,
) async {
  await _tap(tester, find.text('阅读分支'));
  await _tap(tester, find.widgetWithText(ListTile, _wholeBranch));
  await _tap(tester, find.widgetWithText(ListTile, '版本 1'));
  FileSelectorPlatform.instance = _EditionSaveLocation(edited.path);
  await _tap(tester, find.text('另存为文件'));
  await _tap(tester, find.text('普通文本 (.txt)'));
  await _until(
    tester,
    () => find.text('已保存 2 章').evaluate().isNotEmpty,
    failure: () => _visibleTxtLabels(tester),
  );
  FileSelectorPlatform.instance = _EditionSaveLocation(archive.path);
  await _tap(tester, find.text('备份作品包'));
  await _tap(tester, find.text('全部分支'));
  await _until(
    tester,
    () => find.text('已保存作品包').evaluate().isNotEmpty,
    failure: () => _visibleTxtLabels(tester),
  );
}

String _visibleTxtLabels(WidgetTester tester) => tester
    .widgetList<Text>(find.byType(Text).hitTestable())
    .map((text) => text.data)
    .nonNulls
    .join(' | ');

Future<void> _openLocalTxtPackage(
  WidgetTester tester,
  AppServices destination,
  File archive,
  File copy,
) async {
  final token = CancellationToken();
  final library = destination.books.localBooks;
  final preview = await library.previewArchive(archive, token);
  FileSelectorPlatform.instance = _TxtWorkPicker(archive.path, copy.path);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: BooksPage(
          services: destination,
          kind: BookKind.text,
          initialTab: 1,
        ),
      ),
    ),
  );
  final import = find.byTooltip('导入图书或作品包');
  final restore = find.widgetWithText(FilledButton, '恢复作品');
  await _tap(tester, import);
  await _until(
    tester,
    () => find.text('2 章，含原件 $_localFile').hitTestable().evaluate().isNotEmpty,
  );
  await _tap(tester, find.text('取消'));
  await tester.pumpAndSettle();
  expect(await destination.books.store.entry(preview.book), isNull);
  await _tap(tester, import);
  await _tap(tester, restore);
  await _tap(tester, find.widgetWithText(OutlinedButton, '原文件'));
  await _tap(tester, find.widgetWithText(FilledButton, '另存原文件'));
  await _until(tester, () => find.text('已另存原文件').evaluate().isNotEmpty);
  await _tap(tester, find.text('阅读分支'));
  await _tap(tester, find.widgetWithText(SimpleDialogOption, '版本 1'));
  await _tap(tester, find.widgetWithText(TextButton, '设定与提纲'));
  expect(find.textContaining(_localFact).hitTestable(), findsOneWidget);
  expect(find.textContaining('已锁定').hitTestable(), findsOneWidget);
  await _tap(tester, find.text('关闭'));
  await _tap(tester, find.widgetWithText(FilledButton, '阅读此版本'));
  await _until(
    tester,
    () => tester
        .widgetList<ReaderViewport>(find.byType(ReaderViewport))
        .any(
          (reader) =>
              reader.text.contains('先走$_localQuote。') &&
              reader.text.contains('再走$_localChange。'),
        ),
  );
}

Future<void> _changeTxtField(
  WidgetTester tester,
  String label,
  String text,
) async {
  final field = find.widgetWithText(TextField, label);
  await _until(
    tester,
    () => field.evaluate().length == 1,
    failure: () => '缺少「$label」。${_visibleTxtLabels(tester)}',
  );
  await tester.ensureVisible(field);
  await _tap(tester, field);
  final editable = find.descendant(
    of: field,
    matching: find.byType(EditableText),
  );
  tester
      .state<EditableTextState>(editable.hitTestable())
      .userUpdateTextEditingValue(
        TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        ),
        SelectionChangedCause.keyboard,
      );
  await tester.pump();
}

final class _TxtWorkPicker extends _EditionSaveLocation {
  _TxtWorkPicker(this.package, String output) : super(output);

  final String package;

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => XFile(package);
}
