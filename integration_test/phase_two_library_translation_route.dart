part of 'phase_two_local_excerpt_test.dart';

const _libraryWholeAction = '翻译整本已下载作品';

Future<void> _checkLibraryTranslation(WidgetTester tester) async {
  final sent = <String>[];
  final pending = Completer<void>();
  final lateReply = Completer<String>();
  final root = await Directory.systemTemp.createTemp(
    'zero-library-translation-',
  );
  final services = await AppServices.create(
    dataDirectory: root,
    configuredBookAssistant: BookConfiguredAssistant(
      completeLocally: (request, _, token) async {
        token.check();
        sent.add(request.jsonBody);
        if (request.jsonBody.contains(_wholeLast) && !pending.isCompleted) {
          pending.complete();
          return lateReply.future;
        }
        return chatCompletionFixture('Translated from the library.');
      },
    ),
  );
  final counters = PerformanceCounters.enabled;
  try {
    final (book, _) = await _saveOfflineChapter(services, _wholeFirst);
    await _seedNativeWholeScope(services);
    await services.books.ensureCatalog();
    final store = services.books.store;
    final chapters = (await store.entry(book))!.chapters;
    await store.saveBook(book, last: chapters[1], position: .6, textOffset: 4);
    final tasks = BookTranslationTasks(store);
    PerformanceCounters.enabled = true;
    final network = PerformanceCounters.snapshot()['network.started'] ?? 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BooksPage(
            services: services,
            kind: BookKind.text,
            initialTab: 1,
          ),
        ),
      ),
    );
    await _tap(tester, find.byTooltip('书架操作'));
    await _tap(tester, find.text(_libraryWholeAction));
    await _until(tester, () => find.text('先下载缺失章节').evaluate().isNotEmpty);
    expect(find.text('第三章停泊'), findsOneWidget);
    expect(find.byType(BookReaderPage), findsNothing);
    expect(await tasks.list(book, () {}), isEmpty);
    expect(sent, isEmpty);
    await _tap(tester, find.text('返回补下载'));

    await _saveNativeWholeChapter(services, book, chapters.last, _wholeLast);
    await _checkWholeFromDetail(tester, book);
    expect(await tasks.list(book, () {}), isEmpty);
    expect(sent, isEmpty);
    await _beginFromSavedDownloads(tester, sent);
    final checkpoint = (await tasks.list(book, () {})).single;
    expect(checkpoint.completedChapters, 2);
    expect(sent, hasLength(2));

    await _interruptLibraryTask(tester, services, pending, lateReply);
    final interrupted = (await tasks.list(book, () {})).single;
    expect(interrupted.id, checkpoint.id);
    expect(interrupted.completedChapters, 2);
    expect(interrupted.completed, isFalse);
    expect(sent, hasLength(3));

    await _resumeLibraryTask(tester, services);
    await _reopenShelfCompleted(tester, services);
    final completed = (await tasks.list(book, () {})).single;
    expect(completed.id, checkpoint.id);
    expect(completed.completed, isTrue);
    expect(sent, hasLength(4));
    expect(
      sent.skip(2).every((request) => request.contains(_wholeLast)),
      isTrue,
    );
    final reading = (await store.entry(book))!;
    expect(reading.last, chapters[1].id);
    expect(reading.position, .6);
    expect(reading.textOffset, 4);
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, network);
  } finally {
    if (!lateReply.isCompleted) {
      lateReply.complete(chatCompletionFixture('Late.'));
    }
    PerformanceCounters.enabled = counters;
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _checkWholeFromDetail(WidgetTester tester, Book book) async {
  await _tap(tester, find.text(book.title));
  final action = find.widgetWithText(TextButton, _libraryWholeAction);
  await _until(
    tester,
    () =>
        action.evaluate().length == 1 &&
        tester.widget<TextButton>(action).onPressed != null,
  );
  await _tap(tester, action);
  await _until(tester, () => find.text('全书已下载 · 3 章').evaluate().isNotEmpty);
  await _tap(tester, find.text('关闭'));
  await _tap(tester, find.byType(BackButton));
}

Future<void> _beginFromSavedDownloads(
  WidgetTester tester,
  List<String> sent,
) async {
  await _tap(tester, find.byTooltip('书籍下载管理'));
  await _tap(tester, find.text('全部状态'));
  await _tap(tester, find.text('已保存').last);
  await _tap(tester, find.byTooltip('管理下载'));
  await _tap(tester, find.text(_libraryWholeAction));
  await _confirmChapterModel(tester, first: true);
  await _openWholeReview(tester, 3, 2);
  expect(sent, isEmpty);
  await _tap(tester, find.text('确认并翻译'));
  await _until(
    tester,
    () => find.text('本轮已保存，重新核对剩余额度可继续翻译').evaluate().isNotEmpty,
  );
  expect(find.byType(BookReaderPage), findsNothing);
  await _chooseSavedChapter(tester, '第二章抵港');
  await _adoptDisplayedChapter(tester);
  await _openAdoptedFromTask(
    tester,
    _wholeMiddle,
    'Translated from the library.',
  );
  await _tap(tester, find.text('关闭').hitTestable());
  await _tap(tester, find.text('关闭'));
}

Future<void> _interruptLibraryTask(
  WidgetTester tester,
  AppServices services,
  Completer<void> pending,
  Completer<String> lateReply,
) async {
  await _setWholeLimit(services, 4);
  await tester.pumpWidget(
    MaterialApp(
      key: const ValueKey('library-translation-tasks'),
      home: BookTranslationTasksPage(services: services),
    ),
  );
  await _openSavedLibraryTask(tester);
  await _confirmChapterModel(tester);
  await _openWholeReview(tester, 1, 1);
  await _tap(tester, find.text('确认并翻译'));
  await _until(tester, () => pending.isCompleted);
  await services.settings.update({'networkNovelsEnabled': false});
  await services.syncBookModules();
  lateReply.complete(chatCompletionFixture('Late missing chapter reply.'));
  await _until(
    tester,
    () =>
        find.text('网络小说或阅读助手暂不可用').hitTestable().evaluate().isNotEmpty &&
        find.byType(AlertDialog).evaluate().isEmpty,
  );
}

Future<void> _resumeLibraryTask(
  WidgetTester tester,
  AppServices services,
) async {
  await services.settings.update({'networkNovelsEnabled': true});
  await services.syncBookModules();
  await _openSavedLibraryTask(tester);
  await _tap(
    tester,
    find.text('准备模型请求'),
    failure: () => 'Resumed authorization: ${_visibleText(tester)}',
  );
  await _openWholeReview(tester, 1, 1);
  await _tap(tester, find.text('确认并翻译'));
  await _until(tester, () => find.text('整书翻译完成').evaluate().isNotEmpty);
  await _tap(tester, find.text('查看已完成章节'));
  await _tap(tester, find.widgetWithText(ListTile, '序章'));
  await _until(
    tester,
    () =>
        find.text('第 1 / 3 章').evaluate().isNotEmpty &&
        find.text('Translated from the library.').evaluate().isNotEmpty,
  );
  await _tap(tester, find.text('查看已完成章节'));
  await _tap(tester, find.widgetWithText(ListTile, '第三章停泊'));
  await _until(
    tester,
    () =>
        find.text('第 3 / 3 章').evaluate().isNotEmpty &&
        find.text('Translated from the library.').evaluate().isNotEmpty,
  );
  expect(find.text('Late missing chapter reply.'), findsNothing);
  expect(find.byType(BookReaderPage), findsNothing);
  await _adoptDisplayedChapter(tester);
}

Future<void> _reopenShelfCompleted(
  WidgetTester tester,
  AppServices services,
) async {
  await tester.pumpWidget(
    MaterialApp(
      key: const ValueKey('library-adoption-shelf'),
      home: Scaffold(
        body: BooksPage(services: services, kind: BookKind.text, initialTab: 1),
      ),
    ),
  );
  await _tap(tester, find.byTooltip('书架操作'));
  await _tap(tester, find.text(_libraryWholeAction));
  await _confirmChapterModel(tester);
  await _chooseSavedChapter(tester, '第三章停泊');
  await _adoptDisplayedChapter(tester);
  await _openAdoptedFromTask(
    tester,
    _wholeLast,
    'Translated from the library.',
  );
  expect(find.byType(BookReaderPage), findsNothing);
  final policy = services.externalSharingPolicy;
  await policy.setConsent(policy.consents.single, false);
  await _until(
    tester,
    () => find.widgetWithText(SelectableText, _wholeLast).evaluate().isEmpty,
  );
}

Future<void> _openSavedLibraryTask(WidgetTester tester) async {
  final row = find.widgetWithText(ListTile, '摘录样书').hitTestable();
  await _until(
    tester,
    () =>
        row.evaluate().length == 1 &&
        tester.widget<ListTile>(row).onTap != null,
  );
  await _tap(tester, row);
}

String _visibleText(WidgetTester tester) => tester
    .widgetList<Text>(find.byType(Text).hitTestable())
    .map((widget) => widget.data)
    .nonNulls
    .join(' / ');
