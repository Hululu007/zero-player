part of 'phase_two_local_excerpt_test.dart';

const _wholeFirst = '海湾晨光照亮船舷。🙂';
const _wholeMiddle = '午后抵达下个港口。';
const _wholeLast = '夜里所有船只停泊。';
const _middleReply = 'The fleet reached the next harbour.';
const _middleProofread = 'The fleet arrived at its next port.';

Future<void> _checkConfiguredWhole(WidgetTester tester) async {
  const protocol = ModelServiceProtocol.messages;
  final sent = <String>[];
  final http = ModelHttpFixture(
    Uri.https('native-model.example', '/whole/v1/messages'),
    (call) {
      final text = utf8.decode(call.bytes);
      sent.add(text);
      return _nativeTextReply(
        protocol,
        text.contains(_wholeMiddle) && !text.contains(_wholeLast)
            ? _middleReply
            : text.contains(_wholeFirst)
            ? 'The hull catches the morning light.'
            : 'Translated chapter.',
      );
    },
  );
  await http.run(
    () => _withOfflineReader(
      tester,
      _wholeFirst,
      (services) async {
        final store = services.books.store;
        final entry = (await store.shelf()).single;
        final book = entry.book;
        final tasks = BookTranslationTasks(store);
        await _openWholeMenu(tester);
        await _until(tester, () => find.text('先下载缺失章节').evaluate().isNotEmpty);
        expect(find.text('第三章停泊'), findsOneWidget);
        expect(await tasks.list(book, () {}), isEmpty);
        expect(http.opened, isEmpty);
        await _tap(tester, find.text('返回阅读'));
        await _saveNativeWholeChapter(
          services,
          book,
          entry.chapters.last,
          _wholeLast,
        );

        await _openWholeMenu(tester);
        await _confirmChapterModel(tester, first: true);
        await _selectNativeDependencies(tester);
        final reviewed = await _reviewFirstContext(tester);
        await _tap(tester, find.text('取消核对'));
        expect(await tasks.list(book, () {}), isEmpty);
        expect(http.opened, isEmpty);
        expect(await _reviewFirstContext(tester), reviewed);
        await _tap(tester, find.text('确认并翻译'));
        await _until(
          tester,
          () => find.text('本轮已保存，重新核对剩余额度可继续翻译').evaluate().isNotEmpty,
        );
        final checkpoint = (await tasks.list(book, () {})).single;
        expect(checkpoint.completedChapters, 2);
        expect(checkpoint.configured && checkpoint.whole, isTrue);
        expect(checkpoint.dependencies.chapters, {
          entry.chapters[1].id: [entry.chapters[0].id],
          entry.chapters[2].id: [entry.chapters[1].id],
        });
        expect(sent, hasLength(2));
        expect(sent[1], reviewed);
        await _openNativeTerminology(tester, 2);
        expect(find.text('已完成段落的原文未命中任务术语。'), findsOneWidget);
        expect(find.widgetWithText(ListTile, '第三章停泊'), findsNothing);
        await _tap(tester, find.text('关闭').hitTestable());
        await _proofreadWholeChapter(tester);
        expect(sent, hasLength(2));
        await _tap(tester, find.text('关闭'));
        await _setWholeLimit(services, 3);
        await _resumeWholeFromTasks(tester, services);
        final completed = (await tasks.list(book, () {})).single;
        expect(completed.id, checkpoint.id);
        expect(completed.completed, isTrue);
        expect(sent, hasLength(3));
        expect(sent.last, contains(_wholeLast));
        expect(sent.last, contains(_wholeMiddle));
        expect(sent.last, isNot(contains('海湾晨光照亮船舷。')));
        await _checkNativeTerminologyFinding(tester, services);
        expect(sent, hasLength(3));
      },
      setup: (services) => _seedNativeWholeScope(services, protocol: protocol),
      fullCatalog: true,
      modelRequests: 3,
    ),
  );
}

Future<void> _proofreadWholeChapter(WidgetTester tester) async {
  await _chooseSavedChapter(tester, '第二章抵港');
  await _adoptDisplayedChapter(tester);
  await _openAdoptedFromTask(tester, _wholeMiddle, _middleReply);
  await _proofreadNativeTranslation(tester, _middleProofread);
  await _tap(tester, find.text('关闭').hitTestable());
  await _chooseSavedChapter(tester, '第二章抵港');
  await _adoptDisplayedChapter(tester);
  await _openAdoptedFromTask(tester, _wholeMiddle, _middleProofread);
  expect(find.textContaining('修订 2').evaluate().isNotEmpty, isTrue);
  await _tap(tester, find.text('关闭').hitTestable());
}

Future<void> _proofreadNativeTranslation(
  WidgetTester tester,
  String body,
) async {
  await _tap(tester, find.text('校对译文'));
  final input = find.byWidgetPredicate(
    (widget) => widget is TextField && widget.decoration?.labelText == '本段译文',
  );
  await _until(tester, () => input.hitTestable().evaluate().length == 1);
  await tester.enterText(input, body);
  final save = find.widgetWithText(FilledButton, '保存修订').hitTestable();
  await _until(
    tester,
    () =>
        save.evaluate().length == 1 &&
        tester.widget<FilledButton>(save).onPressed != null,
  );
  await _tap(tester, save);
  await _until(
    tester,
    () =>
        input.evaluate().isEmpty && find.text('已保存修订 2').evaluate().isNotEmpty,
    failure: () => 'Proofread adoption: ${_visibleText(tester)}',
  );
}

Future<void> _chooseSavedChapter(WidgetTester tester, String name) async {
  await _tap(tester, find.text('查看已完成章节'));
  await _tap(tester, find.widgetWithText(ListTile, name));
}

Future<void> _adoptDisplayedChapter(WidgetTester tester) async {
  await _tap(
    tester,
    find.text('采用本章译文'),
    failure: () => 'Adopt chapter action: ${_visibleText(tester)}',
  );
  await _until(
    tester,
    () => find.text('已采用本章译文').evaluate().isNotEmpty,
    failure: () => 'Adopt selected chapter: ${_visibleText(tester)}',
  );
}

Future<void> _openAdoptedFromTask(
  WidgetTester tester,
  String original,
  String translated,
) async {
  await _tap(tester, find.text('查看已采用译文'));
  final viewer = find.widgetWithText(AlertDialog, '已采用译文');
  bool shows(String text) =>
      find
          .descendant(
            of: viewer,
            matching: find.widgetWithText(SelectableText, text),
          )
          .evaluate()
          .length ==
      1;
  await _until(
    tester,
    () => shows(original) && shows(translated),
    failure: () => 'Adopted chapter viewer: ${_visibleText(tester)}',
  );
}

Future<void> _openNativeTerminology(WidgetTester tester, int chapters) async {
  await _tap(tester, find.text('术语复核'));
  await _until(
    tester,
    () => find.textContaining('已复核 $chapters / 3 章').evaluate().length == 1,
    failure: () => 'Terminology review did not open: ${_visibleText(tester)}',
  );
}

Future<void> _checkNativeTerminologyFinding(
  WidgetTester tester,
  AppServices services,
) async {
  await _openNativeTerminology(tester, 3);
  await _tap(tester, find.widgetWithText(ListTile, '第三章停泊'));
  await _until(tester, () => find.text(_wholeLast).evaluate().length == 1);
  expect(find.text('船只 → 舰船（锁定）'), findsOneWidget);
  expect(find.text('已保存译文'), findsOneWidget);
  expect(find.text('Translated chapter.'), findsOneWidget);
  await _tap(tester, find.text('返回复核结果'));
  await _tap(tester, find.widgetWithText(ListTile, '第三章停泊'));
  await _until(tester, () => find.text(_wholeLast).evaluate().length == 1);
  final policy = services.externalSharingPolicy;
  await policy.setConsent(policy.consents.single, false);
  await _until(
    tester,
    () =>
        find.text(_wholeLast).evaluate().isEmpty &&
        find.text('术语复核').evaluate().isEmpty,
  );
}

Future<void> _selectNativeDependencies(WidgetTester tester) async {
  await _tap(tester, find.text('前章摘要'));
  await _tap(tester, find.widgetWithText(ListTile, '第二章抵港'));
  await _tap(tester, find.widgetWithText(CheckboxListTile, '序章'));
  await _tap(tester, find.text('选择其他章节'));
  await _tap(tester, find.widgetWithText(ListTile, '第三章停泊'));
  await _tap(tester, find.widgetWithText(CheckboxListTile, '第二章抵港'));
  await _tap(tester, find.text('保存选择'));
}

Future<String> _reviewFirstContext(WidgetTester tester) async {
  await _openWholeReview(tester, 3, 2);
  expect(find.text('前章摘要用于 2 章'), findsOneWidget);
  await _tap(tester, find.textContaining('第二章抵港 · 第 1 段'));
  await _until(tester, () => find.text('前章摘要 · 序章').evaluate().isNotEmpty);
  final request = tester
      .widgetList<SelectableText>(find.byType(SelectableText))
      .map((text) => text.data)
      .nonNulls
      .singleWhere((text) => text.contains('前章摘要（'));
  expect(request, contains('海湾晨光照亮船舷。'));
  expect(request, isNot(contains(_wholeLast)));
  return request;
}

Future<void> _openWholeMenu(WidgetTester tester) async {
  if (find.byTooltip('标注与笔记').hitTestable().evaluate().isEmpty) {
    await _tap(tester, find.byTooltip('阅读菜单'));
  }
  await _tap(tester, find.byTooltip('标注与笔记'));
  await _tap(tester, find.text('翻译整书'));
}

Future<void> _openWholeReview(
  WidgetTester tester,
  int pending,
  int window,
) async {
  await _tap(tester, find.text('核对模型请求'));
  await _until(
    tester,
    () => find.text('整书共 3 章 · 3 段 · 待发 $pending 次').evaluate().isNotEmpty,
    failure: () =>
        'Expected $pending pending requests, saw ${_visibleText(tester)}',
  );
  expect(find.textContaining('本轮最多新增 $window 次'), findsOneWidget);
}

Future<void> _resumeWholeFromTasks(
  WidgetTester tester,
  AppServices services,
) async {
  await tester.pumpWidget(
    MaterialApp(
      key: const ValueKey('configured-whole-tasks'),
      home: BookTranslationTasksPage(services: services),
    ),
  );
  await _tap(tester, find.text('摘录样书'));
  await _confirmChapterModel(tester);
  await _tap(tester, find.text('前章摘要'));
  await _tap(tester, find.widgetWithText(ListTile, '第三章停泊'));
  final predecessor = find.widgetWithText(CheckboxListTile, '第二章抵港');
  await _until(tester, () => predecessor.evaluate().length == 1);
  final retained = tester.widget<CheckboxListTile>(predecessor);
  expect(retained.value, isTrue);
  expect(retained.onChanged, isNull);
  await _tap(tester, find.text('关闭'));
  await _openWholeReview(tester, 1, 1);
  await _tap(tester, find.text('确认并翻译'));
  await _until(tester, () => find.text('整书翻译完成').evaluate().isNotEmpty);
  await _tap(tester, find.text('查看已完成章节'));
  await _tap(tester, find.widgetWithText(ListTile, '序章'));
  await _until(
    tester,
    () =>
        find.text('The hull catches the morning light.').evaluate().isNotEmpty,
  );
  expect(find.text('第 1 / 3 章'), findsOneWidget);
}

Future<void> _seedNativeWholeScope(
  AppServices services, {
  ModelServiceProtocol protocol = ModelServiceProtocol.openAiCompatible,
}) async {
  final store = services.books.store;
  final entry = (await store.shelf()).single;
  final book = entry.book;
  final middle = BookChapter('第二章抵港', book.uri.resolve('/middle'));
  final last = BookChapter('第三章停泊', book.uri.resolve('/last'));
  await store.saveBook(
    book,
    chapters: [...entry.chapters, middle, last],
    favorite: true,
  );
  await _saveNativeWholeChapter(services, book, middle, _wholeMiddle);
  final glossary = BookTranslationGlossary(store);
  await glossary.save(
    book: book,
    previous: await glossary.load(book, () {}),
    terms: const [
      BookGlossaryTerm(
        source: '船只',
        language: '简体中文',
        translation: '舰船',
        locked: true,
      ),
    ],
    check: () {},
  );
  await store.write(
    'books_reader_preferences',
    const ReaderPreferences(preloadChapters: 0).toJson(),
  );
  await _installNativeModel(
    services,
    Uri.https('native-model.example', '/whole/v1'),
    protocol == ModelServiceProtocol.azureTranslator
        ? ModelScene.onlineTranslation
        : ModelScene.translation,
    protocol: protocol,
  );
  await _setWholeLimit(services, 2, protocol: protocol);
}

Future<void> _saveNativeWholeChapter(
  AppServices services,
  Book book,
  BookChapter chapter,
  String text,
) async {
  final books = services.books;
  final proof = await books.downloadGuard.capture(book, chapter, book, chapter);
  final lease = books.downloadGuard.lease();
  await books.store.saveProvenText(
    book,
    chapter,
    text,
    proof,
    () => books.downloadGuard.validate(proof, expected: lease),
  );
}

Future<void> _setWholeLimit(
  AppServices services,
  int requests, {
  ModelServiceProtocol? protocol,
}) async {
  final id = (await services.modelServices.list())
      .singleWhere((item) => protocol == null || item.protocol == protocol)
      .id;
  await BookAssistantUsageStore(
    services.books.store,
    'model-$id',
    const BookAssistantBudget(),
  ).setLimits(BookAssistantBudget(requests: requests), () {});
}
