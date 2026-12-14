part of 'phase_two_local_excerpt_test.dart';

const _settingsOriginal = '船队驶到海湾🙂。';
const _settingsNewOriginal = '船队从海湾驶向码头🙂。';
const _settingsTranslation = 'The fleet entered the bay.';
const _settingsCorrection = 'The fleet sailed into the bay.';

Future<void> _checkTranslationSettings(WidgetTester tester) async {
  final endpoint = Uri.https('translation-settings.example', '/v1');
  final requests = <String>[];
  await _withOfflineReader(
    tester,
    _settingsOriginal,
    (services) async {
      final store = services.books.store;
      final book = (await store.shelf()).single.book;
      await _openSettingsTranslationTool(tester, '翻译本章');
      await _confirmChapterModel(tester, first: true);
      final target = find.byWidgetPredicate(
        (widget) =>
            widget is TextField && widget.decoration?.labelText == '目标语言',
      );
      await _until(tester, () => target.hitTestable().evaluate().length == 1);
      await tester.enterText(target, '英语');
      await _finishSettingsTranslation(tester);
      await _openSettingsTranslationTool(tester, '已采用译文');
      await _until(
        tester,
        () => find.text(_settingsTranslation).evaluate().isNotEmpty,
      );
      expect(find.textContaining('旧译 ·'), findsNothing);
      await _proofreadNativeTranslation(tester, _settingsCorrection);
      await _tap(tester, find.text('关闭'));

      await _changeNativeTranslationSettings(services, book);
      await _openSettingsTranslationTool(tester, '已采用译文');
      await _until(
        tester,
        () => find.text('旧译 · 术语表、提示词模板、翻译模型已变更').evaluate().length == 1,
      );
      expect(find.text(_settingsCorrection), findsOneWidget);
      expect(requests, hasLength(1));
      await _tap(tester, find.text('更新本章译文'));
      await _confirmChapterModel(tester);
      expect(tester.widget<TextField>(target).controller?.text, '英语');
      await _tap(tester, find.text('核对模型请求'));
      expect(requests, hasLength(1));
      await _tap(tester, find.text('取消核对'));
      expect(requests, hasLength(1));
      await _finishSettingsTranslation(tester);
      expect(requests, hasLength(2));
      expect(requests.last, contains('revised-model-fixture'));
      expect(requests.last, contains('Harbour'));
      expect(requests.last, contains('Use maritime language.'));

      await _openSettingsTranslationTool(tester, '已采用译文');
      await _until(
        tester,
        () => find.text(_settingsTranslation).evaluate().isNotEmpty,
      );
      expect(find.textContaining('旧译 ·'), findsNothing);
      await _tap(tester, find.text('修订记录'));
      await _tap(tester, find.widgetWithText(ListTile, '修订 2'));
      await _until(
        tester,
        () => find.text(_settingsCorrection).evaluate().isNotEmpty,
      );
      expect(find.textContaining('旧译 ·'), findsOneWidget);
      await _tap(tester, find.text('关闭'));
      await _verifyOlderTranslationSource(tester, services, book, requests);
    },
    setup: (services) =>
        _installNativeModel(services, endpoint, ModelScene.translation),
    assistant: BookConfiguredAssistant(
      completeLocally: (request, _, token) async {
        token.check();
        requests.add(request.jsonBody);
        return chatCompletionFixture(_settingsTranslation);
      },
    ),
  );
}

Future<void> _openSettingsTranslationTool(
  WidgetTester tester,
  String action,
) async {
  if (find.byTooltip('标注与笔记').hitTestable().evaluate().isEmpty) {
    await _tap(tester, find.byTooltip('阅读菜单'));
  }
  await _tap(tester, find.byTooltip('标注与笔记'));
  await _tap(tester, find.text(action));
}

Future<void> _finishSettingsTranslation(WidgetTester tester) async {
  await _tap(tester, find.text('核对模型请求'));
  await _tap(tester, find.text('确认并翻译'));
  await _tap(tester, find.text('采用本章译文'));
  await _until(tester, () => find.text('已采用本章译文').evaluate().isNotEmpty);
  await _tap(tester, find.text('关闭'));
}

Future<void> _changeNativeTranslationSettings(
  AppServices services,
  Book book,
) async {
  final store = services.books.store;
  final glossary = BookTranslationGlossary(store);
  await glossary.save(
    book: book,
    previous: await glossary.load(book, () {}),
    terms: const [
      BookGlossaryTerm(
        source: '海湾',
        language: '英语',
        translation: 'Harbour',
        locked: true,
      ),
    ],
    check: () {},
  );
  final prompts = BookPromptTemplates.forBook(store, book);
  const purpose = BookAssistantPurpose.translation;
  await prompts.save(
    template: BookPromptTemplate(
      purpose: purpose,
      name: '航海译文夹具',
      placement: BookPromptPlacement.append,
      instructions: 'Use maritime language.',
    ),
    previous: await prompts.load(purpose, () {}),
    check: () {},
  );
  final models = services.modelServices;
  final old = (await models.list()).single;
  await models.save(
    label: old.label,
    protocol: old.protocol,
    endpoint: old.endpoint,
    model: 'revised-model-fixture',
    secret: 'synthetic-native-test-key',
    previous: old,
  );
  final bindings = ModelSceneBindings(models).forBook(store, book);
  await bindings.assign(
    scene: ModelScene.translation,
    previous: await bindings.load(() {}),
    mode: ModelBindingMode.service,
    service: (await models.list()).single,
    check: () {},
  );
}

Future<void> _verifyOlderTranslationSource(
  WidgetTester tester,
  AppServices services,
  Book book,
  List<String> requests,
) async {
  final chapters = (await services.books.store.entry(book))!.chapters;
  final chapter = chapters.single;
  await _saveNativeWholeChapter(services, book, chapter, _settingsNewOriginal);
  await tester.pumpWidget(
    MaterialApp(
      key: const ValueKey('translation-after-redownload'),
      home: BookReaderPage(
        repository: services.books,
        book: book,
        chapters: chapters,
        initial: chapter,
      ),
    ),
  );
  await _until(
    tester,
    () => find
        .textContaining(_settingsNewOriginal, findRichText: true)
        .evaluate()
        .isNotEmpty,
  );
  await _openSettingsTranslationTool(tester, '已采用译文');
  await _until(tester, () => find.text('旧译 · 正文已变更').evaluate().isNotEmpty);
  expect(
    find.widgetWithText(SelectableText, _settingsOriginal),
    findsOneWidget,
  );
  expect(
    find.widgetWithText(SelectableText, _settingsNewOriginal),
    findsNothing,
  );
  expect(find.text(_settingsTranslation), findsOneWidget);
  expect(find.text('校对译文'), findsNothing);
  expect(find.text('更新本章译文'), findsOneWidget);
  await _tap(tester, find.text('关闭'));
  expect(requests, hasLength(2));
}
