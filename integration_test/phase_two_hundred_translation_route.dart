part of 'phase_two_local_excerpt_test.dart';

typedef _CargoBlock = ({int chapter, String source, String target});

List<_CargoBlock> _cargoChapter(int n) => [
  (
    chapter: n,
    source: '[C$n-A] Captain Li: “Do not unload ${n + 10} crates.”',
    target: '[C$n-A] 李船长说：“不要卸下 ${n + 10} 箱货物。”',
  ),
  (
    chapter: n,
    source: '[C$n-B] | 北港 | ${n + 20} miles | check($n) |',
    target: '[C$n-B] | 北港 | ${n + 20} 英里 | check($n) |',
  ),
  if (n == 1)
    (
      chapter: n,
      source: '[C1-C] Signal 🙂: berth 7 is closed.',
      target: '[C1-C] 信号 🙂：7 号泊位关闭。',
    ),
];

String _cargoSource(int n) =>
    _cargoChapter(n).map((b) => b.source).join('\n\n');

// Only the in-process provider may replay all 201 requests in a single day.
const _cargoBudget = BookAssistantBudget(requests: 201, characters: 200000);

Future<void> verifyHundredTranslations(WidgetTester tester) async {
  final blocks = [for (int n = 1; n <= 100; n++) ..._cargoChapter(n)];
  final sent = <String, _CargoBlock>{};
  var characters = 0;
  final assistant = BookConfiguredAssistant(
    budget: _cargoBudget,
    completeLocally: (request, id, token) async {
      token.check();
      final body = jsonDecode(request.jsonBody) as Map;
      final prompt = body['messages'].last['content'] as String;
      final parts = prompt.split('\n\n前章摘要（');
      // Independent chapters can overlap. Match the reviewed source, even
      // when the previous chapter's text also occurs in the context.
      final block = blocks.singleWhere((b) => parts.first.contains(b.source));
      if (block.source.contains('Captain Li')) {
        expect(parts.first, contains('Captain Li → 李船长'));
      }
      final n = block.chapter;
      if (n == 2 || n == 3) {
        expect(parts, hasLength(2));
        final refs = jsonDecode(parts.last.split('\n').last) as List;
        expect(refs.single['摘录'], contains('[C${n - 1}-A]'));
      } else {
        expect(parts, hasLength(1));
      }
      expect(sent.containsKey(id), isFalse);
      sent[id] = block;
      characters += request.characters;
      if (sent.length % 50 == 0) {
        debugPrintSynchronously('ZP_HUNDRED_PROGRESS sent=${sent.length}');
      }
      return chatCompletionFixture(block.target);
    },
  );
  await _withOfflineReader(
    tester,
    _cargoSource(1),
    (services) async {
      await _translateCargoBook(tester, services, sent);
      await _reviewCargoResults(tester);
      expect(sent.values, unorderedEquals(blocks));
      await _verifyCargoRecords(services, sent, characters);
    },
    assistant: assistant,
    setup: _seedCargoBook,
    fullCatalog: true,
  );
  debugPrintSynchronously(
    'ZP_HUNDRED_VERIFIED chapters=100 requests=201 resumed=197 network=0 characters=$characters',
  );
}

Future<BookAssistantUsageStore> _cargoUsage(AppServices services) async {
  final model = (await services.modelServices.list()).single;
  return BookAssistantUsageStore(
    services.books.store,
    'model-${model.id}',
    _cargoBudget,
  );
}

Future<void> _seedCargoBook(AppServices services) async {
  final store = services.books.store;
  final entry = (await store.shelf()).single;
  final book = entry.book;
  final chapters = [
    entry.chapters.single,
    for (int n = 2; n <= 100; n++)
      BookChapter(switch (n) {
        2 => '第二章抵港',
        3 => '第三章停泊',
        _ => '第$n章航运',
      }, book.uri.resolve('/cargo/$n')),
  ];
  await store.saveBook(book, chapters: chapters, favorite: true);
  for (int n = 2; n <= 100; n++) {
    await _saveNativeWholeChapter(
      services,
      book,
      chapters[n - 1],
      _cargoSource(n),
    );
  }
  final glossary = BookTranslationGlossary(store);
  await glossary.save(
    book: book,
    previous: await glossary.load(book, () {}),
    terms: const [
      BookGlossaryTerm(
        source: 'Captain Li',
        language: '简体中文',
        translation: '李船长',
        locked: true,
      ),
    ],
    check: () {},
  );
  await store.write(
    'books_reader_preferences',
    const ReaderPreferences(preloadChapters: 0, immersive: false).toJson(),
  );
  await _installNativeModel(
    services,
    Uri.https('native-model.example', '/whole/v1'),
    ModelScene.translation,
  );
  await (await _cargoUsage(
    services,
  )).setLimits(const BookAssistantBudget(requests: 4), () {});
}

Future<void> _translateCargoBook(
  WidgetTester tester,
  AppServices services,
  Map<String, _CargoBlock> sent,
) async {
  final store = services.books.store;
  final entry = (await store.shelf()).single;
  final tasks = BookTranslationTasks(store);
  await _openWholeMenu(tester);
  await _confirmChapterModel(tester, first: true);
  await _selectNativeDependencies(tester);
  await _reviewCargoWindow(tester, 201, 4);
  expect(sent, isEmpty);
  final metered =
      Platform.isAndroid && await PlatformServices.queryMeteredConnection();
  await _tap(tester, find.text('确认并翻译'));
  if (metered) {
    await _waitForCargo(tester, '当前为计费网络，章节翻译已暂停');
    expect(sent, isEmpty);
    final usage = await (await _cargoUsage(services)).usage();
    expect((usage.requests, usage.characters), (0, 0));
    debugPrintSynchronously(
      'ZP_HUNDRED_METERED_BLOCKED requests=0 characters=0',
    );
    _useUnmeteredFixture(tester);
    await _reviewCargoWindow(tester, 201, 4);
    expect(sent, isEmpty);
    await _tap(tester, find.text('确认并翻译'));
  }
  await _waitForCargo(tester, '本轮已保存，重新核对剩余额度可继续翻译');
  final checkpoint = (await tasks.list(entry.book, () {})).single;
  expect(checkpoint.completedChapters, 1);
  expect(checkpoint.completed, isFalse);
  expect(checkpoint.configured && checkpoint.whole, isTrue);
  expect(checkpoint.dependencies.chapters, {
    entry.chapters[1].id: [entry.chapters[0].id],
    entry.chapters[2].id: [entry.chapters[1].id],
  });
  expect(sent, hasLength(4));
  expect(sent.values.last, _cargoChapter(2).first);
  await _tap(tester, find.text('关闭'));
  await (await _cargoUsage(services)).setLimits(_cargoBudget, () {});
  await tester.pumpWidget(
    MaterialApp(
      key: const ValueKey('cargo-tasks'),
      home: BookTranslationTasksPage(services: services),
    ),
  );
  await _tap(tester, find.text('摘录样书'));
  await _confirmChapterModel(tester);
  await _reviewCargoWindow(tester, 197, 197);
  expect(sent, hasLength(4));
  await _tap(tester, find.text('确认并翻译'));
  await _waitForCargo(tester, '整书翻译完成', attempts: 16000);
  final done = (await tasks.list(entry.book, () {})).single;
  expect(done.id, checkpoint.id);
  expect(done.displayVersion, checkpoint.displayVersion);
  expect(done.glossaryRevision, checkpoint.glossaryRevision);
  expect(done.dependencies.chapters, checkpoint.dependencies.chapters);
  expect(done.completedChapters, 100);
  expect(done.completed, isTrue);
  expect(sent, hasLength(201));
}

Future<void> _waitForCargo(
  WidgetTester tester,
  String text, {
  int attempts = 3000,
}) async {
  await _until(
    tester,
    () =>
        find.text(text).evaluate().isNotEmpty ||
        find.text('翻译未完成，可重试').evaluate().isNotEmpty,
    attempts: attempts,
    failure: () => _visibleText(tester),
  );
  expect(find.text(text), findsOneWidget, reason: _visibleText(tester));
}

Future<void> _reviewCargoWindow(
  WidgetTester tester,
  int pending,
  int limit,
) async {
  await _tap(tester, find.text('核对模型请求'));
  await _waitForCargo(tester, '整书共 100 章 · 201 段 · 待发 $pending 次');
  expect(find.textContaining('本轮最多新增 $limit 次'), findsOneWidget);
  expect(find.textContaining('实际费用未知'), findsOneWidget);
  expect(find.text('前章摘要用于 2 章'), findsOneWidget);
}

Future<void> _reviewCargoResults(WidgetTester tester) async {
  await _tap(tester, find.text('术语复核'));
  await _waitForCargo(tester, '已复核 100 / 100 章，201 段，命中 1 / 1 项术语。');
  expect(find.text('已命中的术语均包含预期译名。'), findsOneWidget);
  await _tap(tester, find.text('关闭').hitTestable());
  await _chooseSavedChapter(tester, '第二章抵港');
  await _adoptDisplayedChapter(tester);
  final first = _cargoChapter(2).first;
  await _openAdoptedFromTask(tester, first.source, first.target);
  final viewer = find.widgetWithText(AlertDialog, '已采用译文');
  Finder text(String value) => find.descendant(
    of: viewer,
    matching: find.widgetWithText(SelectableText, value),
  );
  await _tap(tester, find.text('仅译文'));
  expect(text(first.source), findsNothing);
  expect(text(first.target), findsOneWidget);
  await _tap(tester, find.text('双语'));
  expect(text(first.source), findsOneWidget);
  expect(text(first.target), findsOneWidget);
  await _tap(tester, find.text('关闭').hitTestable());
}

Future<void> _verifyCargoRecords(
  AppServices services,
  Map<String, _CargoBlock> sent,
  int characters,
) async {
  final rows = await services.db.rows(
    "SELECT key,value FROM app_meta WHERE key GLOB 'books_assistant:*' AND key NOT GLOB '*:pending-model:*'",
  );
  expect(rows, hasLength(201));
  final remaining = Map.of(sent);
  for (final row in rows) {
    final id = (row['key'] as String).split(':').last;
    final record = jsonDecode(row['value'] as String) as Map;
    expect(record['status'], 'complete');
    expect(record['attempt'], 1);
    expect(record['result'], remaining.remove(id)!.target);
    expect(record['tokens'], [31, 7]);
  }
  expect(remaining, isEmpty);
  final usage = await (await _cargoUsage(services)).usage();
  expect(usage.requests, 201);
  expect(usage.characters, characters);
}
