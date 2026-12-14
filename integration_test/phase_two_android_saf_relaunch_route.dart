part of 'phase_two_work_edition_test.dart';

const _relaunchNotice = '上次另存意外中断，目标文件可能不完整，请检查后重新另存';
const _relaunchSourceDigest =
    'be8ed42d22003e9dcf837d42ede66aa0a1624d336a8726d13a8e7cdeeaf0d02d';
const _relaunchSourceBytes = 439210;

String get _slowDocumentDigest {
  final bytes = List<int>.filled(64 * 1024, 0x20);
  final title = utf8.encode('第一章\n合成导入正文。\n');
  bytes.setRange(0, title.length, title);
  return sha256.convert(bytes).toString();
}

Future<void> _androidSafRelaunch(WidgetTester tester) async {
  final cache = await getTemporaryDirectory();
  final stage = File(p.join(cache.path, 'saf-relaunch-control', 'phase'));
  final phase = (await stage.readAsString()).trim();
  final services = await AppServices.create();
  final counters = PerformanceCounters.enabled;
  try {
    PerformanceCounters.enabled = true;
    final network = _nativeTxtRequests();
    await _openNativeTxtShelf(tester, services);
    _checkUnrelatedRelaunchCache(cache);
    if (phase != 'recover-write') {
      expect(find.text(_relaunchNotice), findsNothing);
    }

    switch (phase) {
      case 'interrupt-read':
        await _interruptRelaunchRead(tester, services, cache);
      case 'interrupt-write':
        await _interruptRelaunchWrite(tester, services, cache);
      case 'recover-write':
        await _recoverRelaunchExport(tester, services, cache);
      case 'clean-reopen':
        expect(
          _relaunchCopy(cache, 'zero-book-import-', 'SlowRead.TXT'),
          isNull,
        );
        expect(_relaunchCopy(cache, 'zero-book-export-', 'source'), isNull);
        await _expectRelaunchBooks(services, [
          _relaunchSourceDigest,
          _slowDocumentDigest,
        ]);
      default:
        fail('Unexpected Android relaunch phase $phase');
    }
    expect(_nativeTxtRequests(), network);
    expect(tester.takeException(), isNull);
    debugPrintSynchronously('ZP_SAF_RELAUNCH_RESULT $phase');
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    PerformanceCounters.enabled = counters;
  }
}

Future<void> _interruptRelaunchRead(
  WidgetTester tester,
  AppServices services,
  Directory cache,
) async {
  await _revocationPick(tester, 'relaunch-open-original');
  final original = await _nativeTxtDetail(tester);
  expect(original.uri.path, _relaunchSourceDigest);
  await _expectRelaunchBooks(services, [_relaunchSourceDigest]);
  await _returnToRelaunchShelf(tester);

  await _revocationPick(tester, 'relaunch-hold-read');
  final staged = await _waitRelaunchCopy(
    tester,
    cache,
    'zero-book-import-',
    'SlowRead.TXT',
    4096,
  );
  await _expectRelaunchBooks(services, [_relaunchSourceDigest]);
  await _waitForRelaunchDeath('interrupt-read', staged);
}

Future<void> _interruptRelaunchWrite(
  WidgetTester tester,
  AppServices services,
  Directory cache,
) async {
  expect(_relaunchCopy(cache, 'zero-book-import-', 'SlowRead.TXT'), isNull);
  await _expectRelaunchBooks(services, [_relaunchSourceDigest]);

  await _revocationPick(tester, 'relaunch-retry-read');
  final recovered = await _nativeTxtDetail(tester);
  expect(recovered.uri.path, _slowDocumentDigest);
  final original = await services.books.localBooks.originalStatus(recovered);
  expect(original.original?.filename, 'SlowRead.TXT');
  expect(original.original?.bytes, 64 * 1024);
  await _expectRelaunchBooks(services, [
    _relaunchSourceDigest,
    _slowDocumentDigest,
  ]);
  await _returnToRelaunchShelf(tester);

  await _tap(tester, find.text('SafWrite'));
  expect((await _nativeTxtDetail(tester)).uri.path, _relaunchSourceDigest);
  await _revocationSaveOriginal(tester, 'relaunch-hold-write');
  final staged = await _waitRelaunchCopy(
    tester,
    cache,
    'zero-book-export-',
    'source',
    _relaunchSourceBytes,
  );
  await _waitForRelaunchDeath('interrupt-write', staged);
}

Future<void> _recoverRelaunchExport(
  WidgetTester tester,
  AppServices services,
  Directory cache,
) async {
  await _nativeTxtNotice(tester, _relaunchNotice);
  expect(_relaunchCopy(cache, 'zero-book-import-', 'SlowRead.TXT'), isNull);
  expect(_relaunchCopy(cache, 'zero-book-export-', 'source'), isNull);
  await _expectRelaunchBooks(services, [
    _relaunchSourceDigest,
    _slowDocumentDigest,
  ]);
  await _tap(tester, find.text('SafWrite'));
  await _nativeTxtDetail(tester);
  await _revocationSaveOriginal(tester, 'relaunch-retry-write');
  await _nativeTxtNotice(tester, '已另存原文件');
  await _nativeTxtWait(
    tester,
    () => _relaunchCopy(cache, 'zero-book-export-', 'source') == null,
    'completed export cleaned its staging',
  );
}

Future<void> _expectRelaunchBooks(
  AppServices services,
  List<String> digests,
) async {
  final shelf = await services.books.store.shelf();
  expect(shelf.map((entry) => entry.book.uri.path), unorderedEquals(digests));
  for (final entry in shelf) {
    final original = await services.books.localBooks.originalStatus(entry.book);
    expect(original.state, BookOriginalState.available);
    expect(original.original?.digest, entry.book.uri.path);
  }
}

Future<void> _returnToRelaunchShelf(WidgetTester tester) async {
  final detail = find.byType(BookDetailPage).hitTestable();
  await _nativeTxtWait(
    tester,
    () => detail.evaluate().length == 1,
    'book detail',
  );
  Navigator.of(tester.element(detail)).pop();
  await _nativeTxtWait(
    tester,
    () => _nativeTxtImport.hitTestable().evaluate().length == 1,
    'return to shelf',
  );
}

File? _relaunchCopy(Directory cache, String prefix, String name) {
  for (final entry
      in cache.listSync(followLinks: false).whereType<Directory>()) {
    if (!p.basename(entry.path).startsWith(prefix)) continue;
    final file = File(p.join(entry.path, name));
    if (FileSystemEntity.typeSync(file.path, followLinks: false) ==
        FileSystemEntityType.file) {
      return file;
    }
  }
  return null;
}

Future<File> _waitRelaunchCopy(
  WidgetTester tester,
  Directory cache,
  String prefix,
  String name,
  int bytes,
) async {
  File? found;
  await _nativeTxtWait(tester, () {
    found = _relaunchCopy(cache, prefix, name);
    return found?.lengthSync() == bytes;
  }, 'staged $prefix file at the interruption boundary');
  return found!;
}

Future<void> _waitForRelaunchDeath(String phase, File file) async {
  final evidence = jsonEncode({
    'phase': phase,
    'directory': p.basename(file.parent.path),
    'file': p.basename(file.path),
    'bytes': await file.length(),
    'sha256': (await sha256.bind(file.openRead()).first).toString(),
  });
  debugPrintSynchronously('ZP_SAF_RELAUNCH_INTERRUPT $evidence');
  // The host force-stops this process while real DocumentsUI I/O is held open.
  await Future<void>.delayed(const Duration(minutes: 2));
  fail('The deliberate interruption did not occur');
}

void _checkUnrelatedRelaunchCache(Directory cache) {
  const sentinel = 'unrelated-cache';
  expect(
    File(
      p.join(cache.path, 'preserved-relaunch', 'sentinel'),
    ).readAsStringSync(),
    sentinel,
  );
  expect(
    File(
      p.join(cache.path, 'zero-book-import-similar', 'sentinel'),
    ).readAsStringSync(),
    sentinel,
  );
  expect(
    Link(p.join(cache.path, 'zero-book-import-LINK01')).existsSync(),
    isTrue,
  );
  expect(
    Link(p.join(cache.path, 'zero-book-export-LINK02', 'source')).existsSync(),
    isTrue,
  );
}
