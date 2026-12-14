part of 'phase_two_work_edition_test.dart';

const _nativeTxtName = 'SafLanding.TXT';
const _nativeTxtMismatch = 'Mismatch.TXT';
final _nativeTxtBytes = [
  0xef,
  0xbb,
  0xbf,
  ...utf8.encode(
    '第一章\r\n先走$_localQuote。\r\n\r\n再走$_localQuote。\r\n第二章\r\n旧码头保持不变。\r\n',
  ),
];

Future<void> _androidTxtRoundTrip(WidgetTester tester) async {
  final cache = await getTemporaryDirectory();
  final files = await Directory(p.join(cache.path, 'zp-saf-fixtures')).create();
  final raw = File(p.join(files.path, _nativeTxtName));
  final mismatch = File(p.join(files.path, _nativeTxtMismatch));
  await raw.writeAsBytes(_nativeTxtBytes, flush: true);
  await mismatch.writeAsString('另一份 TXT，原件摘要不同。', flush: true);
  final digest = sha256.convert(_nativeTxtBytes).toString();
  debugPrintSynchronously(
    'ZP_SAF_FIXTURE ${jsonEncode({'sample': 'txt', 'name': _nativeTxtName, 'inputSha256': digest, 'originalSha256': digest})}',
  );
  _nativeTxtAction('seed');
  await _nativeTxtAck(tester, files, 'seed');
  final source = await AppServices.create();
  AppServices? destination;
  var sourceClosed = false;
  final counters = PerformanceCounters.enabled;
  try {
    PerformanceCounters.enabled = true;
    await _openNativeTxtShelf(tester, source);
    final sourceRequests = _nativeTxtRequests();
    final original = await _importNativeTxt(tester, source, files, digest);
    await _tryNativeTxtReplenishment(tester, source, original);
    await _adoptLocalTxtSelection(tester, source, original);
    await _saveNativeTxtEditionAndWork(tester);
    final edition = await _reopenNativeTxtEdition(tester, source);
    expect(_nativeTxtRequests(), sourceRequests);

    await tester.pumpWidget(const SizedBox.shrink());
    await source.close();
    sourceClosed = true;
    await _detachNativeTxtLibrary(source.root, files);
    await raw.delete();
    await mismatch.delete();
    _nativeTxtAction('disconnect');
    await _nativeTxtAck(tester, files, 'disconnect');

    final restored = destination = await AppServices.create();
    await _openNativeTxtShelf(tester, restored);
    expect(await restored.books.store.shelf(), isEmpty);
    final restoreRequests = _nativeTxtRequests();
    await _restoreNativeTxt(tester, restored, digest);
    expect(_nativeTxtRequests(), restoreRequests);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await restored.close();
    destination = null;
    await _detachNativeTxtLibrary(restored.root, files);
    debugPrintSynchronously(
      'ZP_SAF_RESULT ${jsonEncode({'sample': 'txt', 'originalSha256': digest, 'editionSha256': edition.uri.path, 'revisions': 1, 'factLocked': true, 'networkRequests': 0})}',
    );
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await destination?.close();
    if (!sourceClosed) await source.close();
    PerformanceCounters.enabled = counters;
  }
}

Future<void> _openNativeTxtShelf(
  WidgetTester tester,
  AppServices services,
) async {
  await services.settings.update({
    'cinemaEnabled': false,
    'liveEnabled': false,
    'radioEnabled': false,
    'musicEnabled': false,
    'networkNovelsEnabled': true,
    'networkComicsEnabled': false,
    'networkAudiobooksEnabled': false,
    'publicationsEnabled': false,
    'cloudResourcesEnabled': false,
    'localVideoEnabled': false,
    'startFullscreen': false,
  });
  await tester.pumpWidget(
    ProviderScope(
      overrides: [servicesProvider.overrideWithValue(services)],
      child: const ProductApp(),
    ),
  );
  await _tap(tester, find.widgetWithText(NavigationDestination, '阅读'));
  await _tap(tester, find.widgetWithText(ListTile, '网络小说'));
  await _tap(tester, find.text('书架'));
  await _nativeTxtWait(
    tester,
    () => _nativeTxtImport.hitTestable().evaluate().length == 1,
    'novel shelf',
  );
}

Future<Book> _importNativeTxt(
  WidgetTester tester,
  AppServices services,
  Directory files,
  String digest,
) async {
  await _nativeTxtPick(tester, 'cancel-open');
  await _nativeTxtAck(tester, files, 'cancel-open');
  expect(await services.books.store.shelf(), isEmpty);
  await _nativeTxtPick(tester, 'open-oversized');
  await _nativeTxtNotice(tester, '电子书大小须在 128 MiB 以内且内容非空');
  expect(await services.books.store.shelf(), isEmpty);
  await _nativeTxtPick(tester, 'open-source');
  final book = await _nativeTxtDetail(tester);
  expect(book.uri.path, digest);
  final original = await services.books.localBooks.originalStatus(book);
  expect(original.original?.filename, _nativeTxtName);
  expect(original.original?.digest, digest);
  await _saveNativeTxtOriginal(tester, 'save-original');
  return book;
}

Future<void> _tryNativeTxtReplenishment(
  WidgetTester tester,
  AppServices services,
  Book book,
) async {
  await services.db.write('DELETE FROM app_meta WHERE key=?', [
    'books_original:${book.id}',
  ]);
  final library = services.books.localBooks;
  expect((await library.originalStatus(book)).state, BookOriginalState.missing);
  for (final step in ['choose-mismatch', 'choose-original']) {
    await _openNativeTxtOriginal(tester);
    await _nativeTxtNotice(tester, '原文件待补齐');
    final choose = find.widgetWithText(FilledButton, '选择原文件');
    await _nativeTxtButtonReady(tester, choose);
    _nativeTxtAction(step);
    await _tap(tester, choose);
    if (step == 'choose-mismatch') {
      await _nativeTxtNotice(tester, '所选文件与原件摘要或格式不符');
      expect(
        (await library.originalStatus(book)).state,
        BookOriginalState.missing,
      );
    } else {
      await _nativeTxtNotice(tester, '已校验并补齐原文件');
      expect(
        (await library.originalStatus(book)).original?.digest,
        book.uri.path,
      );
    }
  }
}

Future<void> _saveNativeTxtOriginal(
  WidgetTester tester,
  String operation,
) async {
  await _openNativeTxtOriginal(tester);
  final save = find.widgetWithText(FilledButton, '另存原文件');
  await _nativeTxtButtonReady(tester, save);
  _nativeTxtAction(operation);
  await _tap(tester, save);
  await _nativeTxtNotice(tester, '已另存原文件');
}

Future<void> _openNativeTxtOriginal(WidgetTester tester) async {
  final original = find.widgetWithText(OutlinedButton, '原文件');
  await _nativeTxtButtonReady(tester, original);
  await _tap(tester, original);
}

Future<void> _nativeTxtButtonReady(WidgetTester tester, Finder finder) =>
    _nativeTxtWait(tester, () {
      final visible = finder.hitTestable();
      return visible.evaluate().length == 1 &&
          tester.widget<ButtonStyleButton>(visible).onPressed != null;
    }, 'enabled button $finder');

Future<void> _saveNativeTxtEditionAndWork(WidgetTester tester) async {
  await _tap(tester, find.text('阅读分支'));
  await _tap(tester, find.widgetWithText(ListTile, _wholeBranch));
  await _tap(tester, find.widgetWithText(ListTile, '版本 1'));
  await _tap(tester, find.text('另存为文件'));
  _nativeTxtAction('save-edition');
  await _tap(tester, find.text('普通文本 (.txt)'));
  await _nativeTxtNotice(tester, '已保存 2 章');
  await _tap(tester, find.text('备份作品包'));
  _nativeTxtAction('save-work');
  await _tap(tester, find.text('全部分支'));
  await _nativeTxtNotice(tester, '已保存作品包');
  await _tap(tester, find.text('关闭'));
  await tester.pump(const Duration(milliseconds: 400));
  await _tap(tester, find.text('关闭'));
  await tester.pump(const Duration(milliseconds: 400));
}

Future<Book> _reopenNativeTxtEdition(
  WidgetTester tester,
  AppServices source,
) async {
  final detail = find.byType(BookDetailPage).hitTestable();
  await _nativeTxtWait(
    tester,
    () => detail.evaluate().length == 1,
    'return to book detail',
  );
  Navigator.of(tester.element(detail)).pop();
  await tester.pump(const Duration(milliseconds: 400));
  await _nativeTxtPick(tester, 'open-edition');
  final book = await _nativeTxtDetail(tester);
  final chapters = (await source.books.store.entry(book))!.chapters;
  expect(chapters.map((chapter) => chapter.title), ['第一章', '第二章']);
  expect(
    await source.books.store.text(book, chapters.first),
    '第一章\n先走$_localQuote。\n\n再走$_localChange。',
  );
  expect(await source.books.store.text(book, chapters.last), '第二章\n旧码头保持不变。');
  return book;
}

Future<void> _detachNativeTxtLibrary(Directory root, Directory files) async {
  final disconnected = await files.createTemp('old-library-');
  for (final name in [
    'zero-player.sqlite',
    'zero-player.sqlite-wal',
    'zero-player.sqlite-shm',
  ]) {
    final file = File(p.join(root.path, name));
    if (await file.exists()) await file.rename(p.join(disconnected.path, name));
  }
  expect(
    await File(p.join(disconnected.path, 'zero-player.sqlite')).exists(),
    isTrue,
  );
  expect(await File(p.join(root.path, 'zero-player.sqlite')).exists(), isFalse);
}

Future<void> _restoreNativeTxt(
  WidgetTester tester,
  AppServices destination,
  String digest,
) async {
  await _nativeTxtPick(tester, 'open-work-cancel');
  await _nativeTxtNotice(tester, '2 章，含原件 $_nativeTxtName');
  await _tap(tester, find.text('取消'));
  await tester.pump(const Duration(milliseconds: 400));
  expect(await destination.books.store.shelf(), isEmpty);
  await _nativeTxtPick(tester, 'open-work');
  await _nativeTxtNotice(tester, '1 个历史版本');
  await _tap(tester, find.widgetWithText(FilledButton, '恢复作品'));
  final book = await _nativeTxtDetail(tester);
  final original = await destination.books.localBooks.originalStatus(book);
  expect(original.original?.filename, _nativeTxtName);
  expect(original.original?.digest, digest);
  await _saveNativeTxtOriginal(tester, 'save-restored');
  await _tap(tester, find.text('阅读分支'));
  await _tap(tester, find.widgetWithText(SimpleDialogOption, '版本 1'));
  await _tap(tester, find.widgetWithText(TextButton, '设定与提纲'));
  expect(find.textContaining(_localFact).hitTestable(), findsOneWidget);
  expect(find.textContaining('已锁定').hitTestable(), findsOneWidget);
  await _tap(tester, find.text('关闭'));
  await _tap(tester, find.widgetWithText(FilledButton, '阅读此版本'));
  await _nativeTxtWait(
    tester,
    () => _viewport(tester)?.text.contains('再走$_localChange。') == true,
    'recovered chapter',
  );
  expect(_viewport(tester)?.text, contains('先走$_localQuote。'));
}

Finder get _nativeTxtImport => find.byTooltip('导入图书或作品包');

Future<void> _nativeTxtPick(WidgetTester tester, String operation) async {
  _nativeTxtAction(operation);
  await _tap(tester, _nativeTxtImport);
}

Future<Book> _nativeTxtDetail(WidgetTester tester) async {
  final detail = find.byType(BookDetailPage).hitTestable();
  await _nativeTxtWait(
    tester,
    () => detail.evaluate().length == 1,
    'book detail',
  );
  return tester.widget<BookDetailPage>(detail).initial;
}

int _nativeTxtRequests() =>
    PerformanceCounters.snapshot()['network.started'] ?? 0;

void _nativeTxtAction(String operation) =>
    debugPrintSynchronously('ZP_SAF_ACTION txt $operation');

Future<void> _nativeTxtAck(
  WidgetTester tester,
  Directory files,
  String operation,
) async {
  final marker = File(p.join(files.path, 'txt-$operation.ready'));
  await _nativeTxtWait(tester, marker.existsSync, operation);
  await tester.pump(const Duration(milliseconds: 700));
}

Future<void> _nativeTxtNotice(WidgetTester tester, String label) =>
    _nativeTxtWait(
      tester,
      () => find.textContaining(label).hitTestable().evaluate().isNotEmpty,
      label,
    );

Future<void> _nativeTxtWait(
  WidgetTester tester,
  bool Function() ready,
  String reason,
) async {
  final elapsed = Stopwatch()..start();
  while (!ready() && elapsed.elapsed < const Duration(seconds: 75)) {
    await tester.pump(const Duration(milliseconds: 45));
    await Future<void>.delayed(const Duration(milliseconds: 45));
  }
  expect(ready(), isTrue, reason: '$reason. ${_visibleTxtLabels(tester)}');
}
