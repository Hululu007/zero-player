part of 'phase_two_local_excerpt_test.dart';

// A single source paragraph. Both the first and second 4000-unit cuts
// would split a surrogate pair without the boundary adjustment.
Future<void> verifyLongChapter(WidgetTester tester) async {
  final parts = [
    'Do not unload 41 crates. '.padRight(3999, 'a'),
    '🙂 Wait for signal 72. '.padRight(3999, 'b'),
    '🌊 Keep gate 9 closed. '.padRight(4000, 'c'),
    'Captain Li: "The tide turns at 13:40."',
  ];
  const translated = [
    '不要卸下 41 箱货物。',
    '🙂 等待 72 号信号。',
    '🌊 保持 9 号闸门关闭。',
    '李船长说：“13:40 转潮。”',
  ];
  final source = parts.join();
  final endpoint = Uri.https('native-model.example', '/long/v1');
  final indices = <int>[];
  final http = ModelHttpFixture(Uri.parse('$endpoint/chat/completions'), (
    call,
  ) {
    final body = jsonDecode(utf8.decode(call.bytes)) as Map;
    final text = body['messages'].last['content'] as String;
    final index = parts.indexWhere(text.contains);
    indices.add(index);
    if (indices.length == 2) {
      return (
        status: 429,
        headers: {HttpHeaders.contentTypeHeader: 'application/json'},
        body: Stream.value(utf8.encode('{}')),
      );
    }
    return _nativeTextReply(
      ModelServiceProtocol.openAiCompatible,
      indices.length == 3 ? '' : translated[index],
    );
  });
  if (Platform.isAndroid) _useUnmeteredFixture(tester);
  await http.run(
    () => _withOfflineReader(
      tester,
      source,
      (services) async {
        final books = services.books;
        final entry = (await books.store.shelf()).single;
        final book = entry.book;
        final chapter = entry.chapters.single;
        final snapshot = await BookReadingSnapshotReader(
          books,
        ).readLocal(book, chapter, CancellationToken());
        expect(
          snapshot.chapter
              .blocks(BookReadingAssistant.chapterBlockLength)
              .map((block) => block.quote),
          orderedEquals(parts),
        );
        final adopted = BookAdoptedTranslations(books);
        await _recoverLongChapter(
          tester,
          services,
          adopted,
          book,
          chapter,
          snapshot.body,
          indices,
        );
        final saved = (await adopted.load(
          book,
          chapter,
          snapshot.body,
          () {},
        )).single;
        expect(saved.blocks.map((b) => b.text), orderedEquals(translated));
        final restored = saved.blocks.map(
          (b) => snapshot.body.substring(b.start, b.end),
        );
        expect(restored, orderedEquals(parts));
        expect(restored.join(), source);
        final usage = await _verifyLongUsage(services, http, indices);
        await _readLongChapterTail(tester, parts, translated);
        expect(http.sent, hasLength(6));
        debugPrintSynchronously(
          'ZP_LONG_CHAPTER_VERIFIED source=${source.length} blocks=4 attempts=6 characters=${usage.characters} rateLimited=1 empty=1',
        );
      },
      setup: (services) =>
          _installNativeModel(services, endpoint, ModelScene.translation),
      modelRequests: 6,
    ),
  );
}

Future<void> _reviewLongChapter(
  WidgetTester tester,
  List<int> indices,
  int previous,
) async {
  await _tap(tester, find.text('核对模型请求'));
  final pending = previous == 0 ? 4 : 3;
  await _until(
    tester,
    () => find.text('本章共 4 段 · 待发 $pending 次').evaluate().isNotEmpty,
    failure: () => _visibleText(tester),
  );
  expect(
    find.text('上次请求结果未知，重试可能再次计费'),
    previous == 0 ? findsNothing : findsOneWidget,
  );
  expect(indices, hasLength(previous));
  await _tap(tester, find.text('确认并翻译'));
}

Future<void> _recoverLongChapter(
  WidgetTester tester,
  AppServices services,
  BookAdoptedTranslations adopted,
  Book book,
  BookChapter chapter,
  String body,
  List<int> indices,
) async {
  // Open the popup immediately, then select a tool once the page is ready.
  final pendingLayout = _navigationPage(tester) == null;
  await _tap(tester, find.byTooltip('阅读菜单'));
  await _tap(tester, find.byTooltip('标注与笔记'));
  await _until(tester, () => _navigationPage(tester) == 0);
  await _tap(tester, find.text('翻译本章'));
  debugPrintSynchronously('ZP_MENU_OPENED pendingLayout=$pendingLayout');
  await _until(tester, () {
    final notice = find.byType(SnackBar);
    if (notice.evaluate().isNotEmpty) {
      fail(tester.widget<SnackBar>(notice.first).content.toString());
    }
    return find.text('同意此用途').hitTestable().evaluate().length == 1;
  }, failure: () => _visibleText(tester));
  await _confirmChapterModel(tester, first: true);
  final tasks = BookTranslationTasks(services.books.store);

  await _reviewLongChapter(tester, indices, 0);
  String? taskId;
  for (final (count, message) in [
    (2, '模型服务已限流，请稍后重新核对'),
    (3, '模型未返回完整可用的文本'),
  ]) {
    await _until(
      tester,
      () => find.text(message).evaluate().isNotEmpty,
      failure: () => _visibleText(tester),
    );
    final task = (await tasks.list(book, () {})).single;
    taskId ??= task.id;
    expect(task.id, taskId);
    expect(task.completed, isFalse);
    expect(await adopted.load(book, chapter, body, () {}), isEmpty);
    expect(find.text('采用本章译文'), findsNothing);
    await _reviewLongChapter(tester, indices, count);
  }
  await _adoptDisplayedChapter(tester);
  final done = (await tasks.list(book, () {})).single;
  expect(done.id, taskId);
  expect(done.completed, isTrue);
}

Future<BookAssistantUsage> _verifyLongUsage(
  AppServices services,
  ModelHttpFixture http,
  List<int> indices,
) async {
  final bytes = http.sent.map((call) => call.bytes).toList();
  expect(indices, [0, 1, 1, 1, 2, 3]);
  expect(bytes[2], orderedEquals(bytes[1]));
  expect(bytes[3], orderedEquals(bytes[1]));
  final model = (await services.modelServices.list()).single;
  final usage = await BookAssistantUsageStore(
    services.books.store,
    'model-${model.id}',
    const BookAssistantBudget(),
  ).usage();
  expect(usage.requests, 6);
  expect(
    usage.characters,
    bytes.fold<int>(0, (sum, b) => sum + utf8.decode(b).length),
  );
  return usage;
}

Future<void> _readLongChapterTail(
  WidgetTester tester,
  List<String> parts,
  List<String> translated,
) async {
  await _tap(tester, find.text('关闭'));
  await _openSettingsTranslationTool(tester, '已采用译文');
  await _until(tester, () => find.text(translated.first).evaluate().isNotEmpty);
  await _jumpNativeTranslation(tester, 1, 4);
  await _until(
    tester,
    () => find.text(translated.last).hitTestable().evaluate().isNotEmpty,
  );
  await _until(
    tester,
    () => find.text(parts.last).hitTestable().evaluate().isNotEmpty,
  );
  await _tap(tester, find.text('仅译文'));
  expect(find.text(parts.last), findsNothing);
}
