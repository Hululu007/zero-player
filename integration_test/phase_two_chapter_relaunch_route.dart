part of 'phase_two_local_excerpt_test.dart';

void _registerChapterRelaunch(
  IntegrationTestWidgetsFlutterBinding binding,
  String run,
) {
  testWidgets(
    'resume a chapter after process termination',
    (tester) async {
      if (Platform.isWindows) {
        binding.platformDispatcher.semanticsEnabledTestValue = false;
        addTearDown(binding.platformDispatcher.clearSemanticsEnabledTestValue);
      }
      if (Platform.isAndroid && !tester.testTextInput.isRegistered) {
        tester.testTextInput.register();
        addTearDown(tester.testTextInput.unregister);
      }
      await _checkChapterRelaunch(tester, run);
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

// Launched twice with the same random run ID. The host stops only the
// dedicated test process after the second reservation and before its reply.
Future<void> _checkChapterRelaunch(WidgetTester tester, String run) async {
  expect(run, matches(RegExp(r'^[a-f0-9]{32}$')));
  final base = Platform.isWindows
      ? Directory('${const String.fromEnvironment('PROJECT_ROOT')}/build')
      : Directory.systemTemp;
  expect(await base.exists(), isTrue);
  final root = Directory('${base.path}/zero-chapter-$run');
  final state = File('${root.path}/relaunch.json');
  final resume = await state.exists();
  if (!resume) expect(await root.exists(), isFalse);
  final sent = <String>[];
  final wait = Completer<String>();
  final model = BookConfiguredAssistant(
    completeLocally: (request, id, token) async {
      token.check();
      final index = _chapterText
          .split('\n\n')
          .indexWhere(request.jsonBody.contains);
      expect(index, greaterThanOrEqualTo(0));
      sent.add(id);
      if (!resume && index == 1) return wait.future;
      return chatCompletionFixture('已译第 ${index + 1} 段。');
    },
  );
  if (Platform.isAndroid) _useUnmeteredFixture(tester);
  final services = await AppServices.create(
    dataDirectory: root,
    configuredBookAssistant: model,
  );
  final before = PerformanceCounters.enabled;
  PerformanceCounters.enabled = true;
  final network = PerformanceCounters.snapshot()['network.started'] ?? 0;
  try {
    if (!resume) {
      await _interruptChapter(tester, services, sent, state);
    } else {
      await _recoverChapter(tester, services, sent, state);
    }
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, network);
  } finally {
    PerformanceCounters.enabled = before;
    await tester.pumpWidget(const SizedBox.shrink());
    if (!wait.isCompleted) wait.complete(chatCompletionFixture('迟到的译文'));
    await services.close();
  }
  if (resume) {
    await root.delete(recursive: true);
    debugPrintSynchronously(
      'ZP_CHAPTER_RECOVERED pid=$pid completed=3 attempts=4 network=0',
    );
  }
}

Future<BookAssistantUsage> _relaunchTotals(AppServices services) async {
  final model = (await services.modelServices.list()).single;
  return BookAssistantUsageStore(
    services.books.store,
    'model-${model.id}',
    const BookAssistantBudget(),
  ).usage();
}

Future<void> _interruptChapter(
  WidgetTester tester,
  AppServices services,
  List<String> sent,
  File state,
) async {
  final (book, chapter) = await _saveOfflineChapter(services, _chapterText);
  await _installNativeModel(
    services,
    Uri.https('native-model.example', '/relaunch/v1'),
    ModelScene.translation,
  );
  await tester.pumpWidget(
    MaterialApp(
      home: BookReaderPage(
        repository: services.books,
        book: book,
        chapters: [chapter],
        initial: chapter,
      ),
    ),
  );
  await _until(tester, () => find.byType(ReaderViewport).evaluate().isNotEmpty);
  await _tap(tester, find.byTooltip('阅读菜单'));
  await _tap(tester, find.byTooltip('标注与笔记'));
  await _tap(tester, find.text('翻译本章'));
  await _confirmChapterModel(tester, first: true);
  await _tap(tester, find.text('核对模型请求'));
  await _until(
    tester,
    () => find.text('本章共 3 段 · 待发 3 次').evaluate().isNotEmpty,
  );
  await _tap(tester, find.text('确认并翻译'));
  await _until(tester, () => sent.length == 2);
  final store = services.books.store;
  final task = (await BookTranslationTasks(store).list(book, () {})).single;
  expect(task.completed, isFalse);
  expect((await _relaunchTotals(services)).requests, 2);
  await state.writeAsString(
    jsonEncode({'task': task.id, 'ids': sent}),
    flush: true,
  );
  debugPrintSynchronously('ZP_CHAPTER_PENDING pid=$pid saved=1 reserved=2');
  await Future<void>.delayed(const Duration(minutes: 2));
  fail('Host did not stop the dedicated process.');
}

Future<void> _recoverChapter(
  WidgetTester tester,
  AppServices services,
  List<String> sent,
  File state,
) async {
  final checkpoint = jsonDecode(await state.readAsString()) as Map;
  final ids = (checkpoint['ids'] as List).cast<String>();
  final store = services.books.store;
  final book = (await store.shelf()).single.book;
  final tasks = BookTranslationTasks(store);
  final previous = (await tasks.list(book, () {})).single;
  expect(previous.id, checkpoint['task']);
  expect(previous.completed, isFalse);
  Future<Map> record(String id) async =>
      (await store.readBookValue(book, 'books_assistant:${book.id}:$id'))
          as Map;
  expect((await record(ids.first))['result'], '已译第 1 段。');
  expect((await record(ids.last))['status'], 'pending');
  await _resumeNativeChapter(
    tester,
    services,
    beforeConfirm: () async {
      expect(sent, isEmpty);
      expect((await _relaunchTotals(services)).requests, 2);
    },
  );
  expect(sent, hasLength(2));
  expect(sent.first, ids.last);
  expect(ids, isNot(contains(sent.last)));
  final all = [ids.first, ...sent];
  for (final (i, id) in all.indexed) {
    final row = await record(id);
    expect(row['status'], 'complete');
    expect(row['result'], '已译第 ${i + 1} 段。');
    expect(row['tokens'], [31, 7]);
    expect(row['attempt'], i == 1 ? 2 : 1);
  }
  final done = (await tasks.list(book, () {})).single;
  expect(done.id, previous.id);
  expect(done.displayVersion, previous.displayVersion);
  expect(done.completed, isTrue);
  expect((await _relaunchTotals(services)).requests, 4);
  await _tap(tester, find.text('关闭').hitTestable());
}
