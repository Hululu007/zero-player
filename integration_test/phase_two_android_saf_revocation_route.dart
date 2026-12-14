part of 'phase_two_work_edition_test.dart';

const _safRevocationSource = 'SafWrite.TXT';
const _safRevocationPassword = 'saf-fixture-password';

Future<void> _androidSafRevocation(WidgetTester tester) async {
  final cache = await getTemporaryDirectory();
  final control = await Directory(
    p.join(cache.path, 'saf-rev-control'),
  ).create();
  final source = File(p.join(control.path, _safRevocationSource));
  await source.writeAsString(
    '第一章\n${List.filled(7200, '这是用于核对安卓写入取消行为的合成正文。').join('\n')}\n',
    flush: true,
  );
  final digest = (await sha256.bind(source.openRead()).first).toString();
  final bytes = await source.length();
  debugPrintSynchronously(
    'ZP_SAF_REVOKE_FIXTURE ${jsonEncode({'digest': digest, 'bytes': bytes})}',
  );
  final services = await AppServices.create();
  final counters = PerformanceCounters.enabled;
  try {
    PerformanceCounters.enabled = true;
    final network = _nativeTxtRequests();
    await _openNativeTxtShelf(tester, services);
    await _revokeAndroidImport(tester, services, cache, control);
    final book = await _revokeAndroidOutput(
      tester,
      services,
      cache,
      control,
      digest,
    );
    await source.delete();
    await _revokeAndroidRecovery(tester, services, cache, control);
    expect(_nativeTxtRequests(), network);
    expect(tester.takeException(), isNull);
    final vault = services.books.store.vault;
    expect(vault.isPrivate(book.id), isTrue);
    expect(vault.unlocked, isFalse);
    debugPrintSynchronously(
      'ZP_SAF_REVOKE_RESULT ${jsonEncode({'originalSha256': digest, 'originalBytes': bytes, 'restoredFactLocked': true, 'networkRequests': 0})}',
    );
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    PerformanceCounters.enabled = counters;
  }
}

Future<void> _revokeAndroidImport(
  WidgetTester tester,
  AppServices services,
  Directory cache,
  Directory control,
) async {
  await _revocationPick(tester, 'open-picker');
  await _revocationAck(control, 'picker-visible');
  await _disableNovels(services);
  _revocationAction('picker-revoked');
  await _revocationAck(control, 'picker-closed');
  expect(await services.books.store.shelf(), isEmpty);
  await _restartSafShelf(tester, services);

  await _revocationPick(tester, 'open-held-read');
  await _revocationAck(control, 'read-entered');
  final staged = await _waitRevocationStaging(
    tester,
    cache,
    'zero-book-import-',
    present: true,
  );
  final file = File(p.join(staged!.path, 'SlowRead.TXT'));
  await _nativeTxtWait(
    tester,
    () => file.existsSync() && file.lengthSync() == 4096,
    'first block staged before revocation',
  );
  await _disableNovels(services);
  _revocationAction('read-revoked');
  await _waitRevocationStaging(tester, cache, 'zero-book-import-');
  _revocationAction('read-stage-clean');
  await _revocationAck(control, 'read-peer-closed');
  expect(await services.books.store.shelf(), isEmpty);
  await _restartSafShelf(tester, services);
}

Future<Book> _revokeAndroidOutput(
  WidgetTester tester,
  AppServices services,
  Directory cache,
  Directory control,
  String digest,
) async {
  await _revocationPick(tester, 'open-original');
  final book = await _nativeTxtDetail(tester);
  expect(book.uri.path, digest);

  await _revocationSaveOriginal(tester, 'hold-output-open');
  await _revocationAck(control, 'output-open-entered');
  await _disableNovels(services);
  _revocationAction('output-open-revoked');
  await _revocationAck(control, 'output-open-removed');
  await _waitRevocationStaging(tester, cache, 'zero-book-export-');

  await _restartSafShelf(tester, services);
  await _tap(tester, find.text('SafWrite'));
  expect((await _nativeTxtDetail(tester)).id, book.id);
  await _revocationSaveOriginal(tester, 'retry-save');
  await _nativeTxtNotice(tester, '已另存原文件');
  await _revocationAck(control, 'retry-save-verified');

  await _revocationSaveOriginal(tester, 'hold-output-write');
  await _revocationAck(control, 'output-write-entered');
  final store = services.books.store;
  await store.vault.create(_safRevocationPassword);
  await store.moveToVault(book);
  services.lockOpenBookVault();
  expect(store.vault.isPrivate(book.id), isTrue);
  expect(store.vault.unlocked, isFalse);
  _revocationAction('output-write-revoked');
  await _revocationAck(control, 'output-write-removed');
  await _waitRevocationStaging(tester, cache, 'zero-book-export-');
  expect(await store.shelf(), isEmpty);
  expect(await store.read('books_original:${book.id}'), isNull);
  return book;
}

Future<void> _revokeAndroidRecovery(
  WidgetTester tester,
  AppServices services,
  Directory cache,
  Directory control,
) async {
  await _restartSafShelf(tester, services);
  final restore = find.widgetWithText(FilledButton, '恢复作品');
  await _revocationPick(tester, 'open-restore-preview');
  await _nativeTxtNotice(tester, '2 章，含原件 $_nativeTxtName');
  expect(restore.hitTestable(), findsOneWidget);
  await _waitRevocationStaging(
    tester,
    cache,
    'zero-book-import-',
    present: true,
  );
  await _disableNovels(services);
  await _nativeTxtWait(
    tester,
    () => restore.evaluate().isEmpty,
    'revoked restore dialog removed',
  );
  await _waitRevocationStaging(tester, cache, 'zero-book-import-');
  expect(await services.books.store.shelf(), isEmpty);
  expect(
    await services.db.rows(
      "SELECT key FROM app_meta WHERE key GLOB 'books_variants:*:archive*'",
    ),
    isEmpty,
  );
  _revocationAction('restore-revoked');
  await _revocationAck(control, 'recover-source-detached');

  await _restartSafShelf(tester, services);
  await _revocationPick(tester, 'retry-restore');
  await _nativeTxtNotice(tester, '1 个历史版本');
  await _tap(tester, restore);
  final recovered = await _nativeTxtDetail(tester);
  final original = await services.books.localBooks.originalStatus(recovered);
  expect(original.original?.filename, _nativeTxtName);
  expect(original.original?.digest, sha256.convert(_nativeTxtBytes).toString());
  await _waitRevocationStaging(tester, cache, 'zero-book-import-');
  await _tap(tester, find.text('阅读分支'));
  await _tap(tester, find.widgetWithText(SimpleDialogOption, '版本 1'));
  await _tap(tester, find.widgetWithText(TextButton, '设定与提纲'));
  expect(find.textContaining(_localFact).hitTestable(), findsOneWidget);
  expect(find.textContaining('已锁定').hitTestable(), findsOneWidget);
}

Future<void> _restartSafShelf(WidgetTester tester, AppServices services) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await _openNativeTxtShelf(tester, services);
}

Future<void> _disableNovels(AppServices services) async {
  await services.settings.update({'networkNovelsEnabled': false});
  expect(services.books.kindAllowed(BookKind.text), isFalse);
}

Future<Directory?> _waitRevocationStaging(
  WidgetTester tester,
  Directory cache,
  String prefix, {
  bool present = false,
}) async {
  Directory? current;
  await _nativeTxtWait(tester, () {
    current = cache
        .listSync()
        .whereType<Directory>()
        .where((directory) => p.basename(directory.path).startsWith(prefix))
        .firstOrNull;
    return (current != null) == present;
  }, '$prefix ${present ? 'present' : 'clean'}');
  return current;
}

Future<void> _revocationPick(WidgetTester tester, String step) async {
  final entry = _nativeTxtImport.hitTestable();
  await _nativeTxtWait(tester, () => entry.evaluate().length == 1, 'import');
  _revocationAction(step);
  await tester.tap(entry);
}

Future<void> _revocationSaveOriginal(WidgetTester tester, String step) async {
  await _openNativeTxtOriginal(tester);
  final save = find.widgetWithText(FilledButton, '另存原文件');
  await _nativeTxtButtonReady(tester, save);
  _revocationAction(step);
  await tester.tap(save.hitTestable());
}

void _revocationAction(String step) =>
    debugPrintSynchronously('ZP_SAF_REVOKE_ACTION $step');

Future<void> _revocationAck(Directory control, String step) async {
  // The app does not render frames behind DocumentsUI.
  final marker = File(p.join(control.path, '$step.ready'));
  final elapsed = Stopwatch()..start();
  while (!marker.existsSync() &&
      elapsed.elapsed < const Duration(seconds: 65)) {
    await Future<void>.delayed(const Duration(milliseconds: 70));
  }
  expect(marker.existsSync(), isTrue, reason: step);
}
