part of 'book_reading_selection_test.dart';

Future<void> _promptReaderRoute(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  final prompts = <BookAssistantPrompt>[];
  var pause = true;
  final provider = FakeBookAssistantProvider((prompt, token) async {
    token.check();
    prompts.add(prompt);
    if (pause && prompt.quote == 'A $_quote') {
      pause = false;
      throw const RequestCancelled();
    }
    return '译文 ${prompt.quote}';
  });
  await tester.runAsync(
    () => fixture.initialize(assistant: BookReadingAssistant(provider)),
  );
  addTearDown(() => fixture.finish(tester));
  final (book, chapter) = (await tester.runAsync(() => _saveNovel(fixture)))!;
  final templates = BookPromptTemplates.forBook(
    fixture.services.books.store,
    book,
  );
  await _mountNovel(tester, fixture, book, chapter);
  final original = await _createBookPrompt(
    tester,
    fixture,
    templates,
    '初版',
    '第一版保留原文 {{正文}}',
  );
  final viewport = tester.widget<ReaderViewport>(find.byType(ReaderViewport));
  final offset = viewport.text.lastIndexOf(_quote);
  await _openSelection(tester, viewport.text, offset, offset + _quote.length);
  await fixture.waitFor(tester, () => find.text('阅读助手').evaluate().isNotEmpty);
  await tester.tap(find.text('阅读助手'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('翻译选区'));
  await fixture.waitFor(
    tester,
    () => find.text('译文 $_quote').evaluate().isNotEmpty,
  );
  expect(prompts.single.quote, _quote);
  expect(prompts.single.template, endsWith(original.id));
  expect(prompts.single.renderedPrompt, endsWith('第一版保留原文 $_quote'));
  expect(prompts.single.characters, prompts.single.renderedPrompt!.length);
  await _closeGlossaryDialog(tester);

  await _openReaderTools(tester, fixture, '翻译本章');
  await _verifyPromptEstimate(tester, fixture, original);
  expect(prompts, hasLength(1));
  await tester.tap(find.text('开始翻译'));
  await fixture.waitFor(
    tester,
    () => find.textContaining('已暂停').evaluate().isNotEmpty,
  );
  expect(prompts.skip(1).map((prompt) => prompt.quote), ['序章', 'A $_quote']);
  final tasks = BookTranslationTasks(fixture.services.books.store);
  final waiting = (await tester.runAsync(
    () => tasks.list(book, () {}),
  ))!.single;
  expect(waiting.promptRevision, original.id);
  await _closeGlossaryDialog(tester);

  final updated = await _createBookPrompt(
    tester,
    fixture,
    templates,
    '第二版',
    '第二版保留原文 {{正文}}',
  );
  await _openTranslationTasks(tester, fixture);
  await tester.tap(find.textContaining('已记录 0 / 1 章'));
  await fixture.waitFor(tester, () => find.text('开始翻译').evaluate().isNotEmpty);
  await _completeGlossaryTranslation(tester, fixture);
  expect(prompts.skip(3).map((prompt) => prompt.quote), [
    'A $_quote',
    'B $_quote tail',
  ]);
  expect(
    prompts.every((prompt) => prompt.template.endsWith(original.id)),
    isTrue,
  );
  await _closeGlossaryDialog(tester);

  await _openReaderTools(tester, fixture, '翻译本章');
  await _completeGlossaryTranslation(tester, fixture);
  expect(prompts.skip(5), hasLength(3));
  expect(
    prompts.skip(5).every((prompt) => prompt.template.endsWith(updated.id)),
    isTrue,
  );
  final history = await tester.runAsync(() => tasks.list(book, () {}));
  expect(
    history!.map((task) => task.promptRevision),
    unorderedEquals([original.id, updated.id]),
  );
  expect(tester.takeException(), isNull);
}

Future<void> _verifyPromptEstimate(
  WidgetTester tester,
  MobileAppFixture fixture,
  BookPromptTemplate template,
) async {
  final total = ['序章', 'A $_quote', 'B $_quote tail']
      .map(
        (quote) => BookPromptTemplate.render(
          purpose: BookAssistantPurpose.translation,
          quote: quote,
          input: '简体中文',
          template: template,
        ).length,
      )
      .reduce((left, right) => left + right);
  await tester.tap(find.text('估算用量'));
  await fixture.waitFor(
    tester,
    () => find.textContaining('全量估算 3 次 · $total 字符').evaluate().isNotEmpty,
  );
}

Future<BookPromptTemplate> _createBookPrompt(
  WidgetTester tester,
  MobileAppFixture fixture,
  BookPromptTemplates templates,
  String title,
  String instruction,
) async {
  await _openTranslationItem(tester, '本书提示词');
  await fixture.waitFor(tester, () => find.text('新建版本').evaluate().isNotEmpty);
  await tester.tap(find.text('新建版本'));
  await tester.pumpAndSettle();
  await tester.enterText(find.widgetWithText(TextField, '版本名称'), title);
  await tester.enterText(find.widgetWithText(TextField, '模板指令'), instruction);
  await tester.ensureVisible(find.text('保存并启用'));
  await tester.tap(find.text('保存并启用'));
  await fixture.waitFor(
    tester,
    () => find.text('已保存提示词设置').evaluate().isNotEmpty,
  );
  final saved = await tester.runAsync(
    () => templates.effective(BookAssistantPurpose.translation, () {}),
  );
  await tester.tap(find.byType(BackButton).last);
  await tester.pumpAndSettle();
  return saved!;
}
