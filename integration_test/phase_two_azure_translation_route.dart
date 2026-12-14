part of 'phase_two_local_excerpt_test.dart';

const _azureProtocol = ModelServiceProtocol.azureTranslator;
const _azureLimitNotice = '在线翻译服务已限流或达到配额，请稍后重新核对';
const _azureSelectionResult = 'The fleet came into view.';
const _azureWholeResult = 'The boats moored at night.';

Future<void> _checkAzureSelection(WidgetTester tester) {
  final service = Uri.https('native-translator.example', '/regional');
  final endpoint = Uri.parse(
    '$service/translate?api-version=3.0&from=zh-Hans&to=en',
  );
  var attempts = 0;
  final http = ModelHttpFixture(endpoint, (_) {
    if (++attempts == 1) {
      return (
        status: 429,
        headers: {'content-type': 'application/json'},
        body: Stream.value(
          utf8.encode('{"error":{"message":"fixture quota"}}'),
        ),
      );
    }
    return _azureReply(_azureSelectionResult);
  });
  return http.run(
    () => _withOfflineReader(
      tester,
      _modelPassage,
      (_) async {
        await _openNativeModelMenu(tester);
        await _selectNativeOnlineScene(tester);
        await _until(
          tester,
          () => find.text('资源区域 · eastus2').evaluate().isNotEmpty,
        );
        expect(find.textContaining('不会持久保存提交的正文'), findsOneWidget);
        expect(http.opened, isEmpty);
        await _tap(tester, find.text('同意此用途'));
        await _confirmChapterModel(tester);
        await _enterAzureLanguages(tester);
        await _tap(tester, find.text('预览请求'));
        await _until(tester, () => find.text('确认执行一次').evaluate().isNotEmpty);
        final expected = jsonEncode([
          {'Text': _modelQuote},
        ]);
        await _readAzureSelectionPreview(tester, endpoint, expected);
        expect(http.opened, isEmpty);

        await _tap(tester, find.text('确认执行一次'));
        await _until(
          tester,
          () => find.text(_azureLimitNotice).evaluate().isNotEmpty,
        );
        expect(http.sent, hasLength(1));
        await _tap(tester, find.text('预览请求'));
        await _tap(tester, find.text('确认重试一次'));
        await _until(
          tester,
          () => _selectableContent(_azureSelectionResult).evaluate().isNotEmpty,
        );
        expect(http.opened, [endpoint, endpoint]);
        for (final call in http.sent) {
          expect(utf8.decode(call.bytes), expected);
          expect(call.headers['ocp-apim-subscription-region'], 'eastus2');
          expect(
            call.headers['ocp-apim-subscription-key'],
            'synthetic-native-test-key',
          );
          expect(call.followsRedirects, isFalse);
        }
        await _tap(tester, find.text('预览请求'));
        await _tap(tester, find.text('读取已保存结果'));
        await _until(
          tester,
          () => _selectableContent(_azureSelectionResult).evaluate().isNotEmpty,
        );
        expect(http.sent, hasLength(2));
      },
      setup: (services) => _installNativeModel(
        services,
        service,
        ModelScene.onlineTranslation,
        protocol: _azureProtocol,
        region: 'EastUS2',
      ),
      modelRequests: 2,
    ),
  );
}

Finder _selectableContent(String text) => find.byWidgetPredicate(
  (widget) => widget is SelectableText && widget.data == text,
);

Future<void> _readAzureSelectionPreview(
  WidgetTester tester,
  Uri endpoint,
  String json,
) async {
  expect(_selectableContent(endpoint.toString()), findsOneWidget);
  final details = find.text('查看完整请求内容');
  await tester.ensureVisible(details);
  await _tap(tester, details);
  await _until(tester, () => _selectableContent(json).evaluate().isNotEmpty);
}

Future<void> _checkAzureWhole(WidgetTester tester) {
  final endpoint = Uri.parse(
    'https://native-model.example/whole/v1/translate?api-version=3.0&from=zh-Hans&to=en',
  );
  final http = ModelHttpFixture(endpoint, (call) {
    return _azureReply(
      _textSentToTranslator(call) == _wholeLast
          ? _azureWholeResult
          : 'The fleet approached the harbour.',
    );
  });
  return http.run(
    () => _withOfflineReader(
      tester,
      _wholeFirst,
      (services) => _reviewAzureWhole(tester, services, http),
      setup: (services) async {
        await _seedNativeWholeScope(services, protocol: _azureProtocol);
        final entry = (await services.books.store.shelf()).single;
        await _saveNativeWholeChapter(
          services,
          entry.book,
          entry.chapters.last,
          _wholeLast,
        );
        await _installNativeModel(
          services,
          Uri.https('native-model.example', '/unused-ai/v1'),
          ModelScene.translation,
        );
      },
      fullCatalog: true,
      modelRequests: 3,
    ),
  );
}

Future<void> _checkAzureChapter(WidgetTester tester) {
  final service = Uri.https('native-translator.example', '/chapter');
  final endpoint = Uri.parse('$service/translate?api-version=3.0&to=en');
  final http = ModelHttpFixture(
    endpoint,
    (_) => _azureReply('A translated block.'),
  );
  const source = '甲板上有灯。🙂\n\n船队抵达海湾。\n\n岸边有人等候。';
  final paragraphs = source.split('\n\n');
  final characterLimit = paragraphs[0].length + paragraphs[1].length;
  return http.run(
    () => _withOfflineReader(
      tester,
      source,
      (services) async {
        await _tap(tester, find.byTooltip('阅读菜单'));
        await _tap(tester, find.byTooltip('标注与笔记'));
        await _tap(tester, find.text('翻译本章'));
        await _confirmChapterModel(tester, first: true);
        final target = find.widgetWithText(TextField, '目标语言代码');
        await _until(tester, () => target.hitTestable().evaluate().length == 1);
        await tester.enterText(target, 'en');
        await _tap(tester, find.text('核对模型请求'));
        await _until(
          tester,
          () => find
              .text('本轮最多新增 2 次 · $characterLimit 原文字符')
              .evaluate()
              .isNotEmpty,
        );
        expect(find.text('自动识别 → en'), findsOneWidget);
        expect(http.opened, isEmpty);
        await _tap(tester, find.text('确认并翻译'));
        await _until(
          tester,
          () => find.text('本轮已保存，重新核对剩余额度可继续翻译').evaluate().isNotEmpty,
        );
        expect(http.sent.map(_textSentToTranslator), paragraphs.take(2));
        final usage = await _azureNativeUsage(
          services,
        ).then((store) => store.usage());
        expect(usage.requests, 2);
        expect(usage.characters, characterLimit);
        await _tap(tester, find.text('核对模型请求'));
        await _until(
          tester,
          () => find.text('今日剩余额度不足以翻译下一段').evaluate().isNotEmpty,
        );
        expect(http.sent, hasLength(2));
      },
      setup: (services) async {
        await _installNativeModel(
          services,
          service,
          ModelScene.onlineTranslation,
          protocol: _azureProtocol,
        );
        final usage = await _azureNativeUsage(services);
        await usage.setLimits(
          BookAssistantBudget(characters: characterLimit),
          () {},
        );
      },
      modelRequests: 2,
    ),
  );
}

Future<BookAssistantUsageStore> _azureNativeUsage(AppServices services) async {
  final profile = (await services.modelServices.list()).singleWhere(
    (item) => item.protocol == _azureProtocol,
  );
  return BookAssistantUsageStore(
    services.books.store,
    'model-${profile.id}',
    const BookAssistantBudget(),
  );
}

Future<void> _reviewAzureWhole(
  WidgetTester tester,
  AppServices services,
  ModelHttpFixture http,
) async {
  final store = services.books.store;
  final book = (await store.shelf()).single.book;
  final tasks = BookTranslationTasks(store);
  await _openWholeMenu(tester);
  await _selectNativeOnlineScene(tester);
  await _tap(tester, find.text('同意此用途'));
  await _confirmChapterModel(tester);
  await _enterAzureLanguages(tester);
  await _openWholeReview(tester, 3, 2);
  expect(find.text(http.endpoint.toString()), findsOneWidget);
  expect(find.text('zh-Hans → en'), findsOneWidget);
  expect(find.textContaining('原文字符'), findsWidgets);
  await _tap(tester, find.text('取消核对'));
  expect(await tasks.list(book, () {}), isEmpty);
  expect(http.opened, isEmpty);
  await _openWholeReview(tester, 3, 2);
  await _tap(tester, find.text('确认并翻译'));
  await _until(
    tester,
    () => find.text('本轮已保存，重新核对剩余额度可继续翻译').evaluate().isNotEmpty,
  );
  final pending = (await tasks.list(book, () {})).single;
  expect(pending.completedChapters, 2);
  expect(pending.language, 'en');
  expect(pending.sourceLanguage, 'zh-Hans');
  expect(pending.providerId, startsWith('online-model-'));
  expect(
    http.sent.map(_textSentToTranslator),
    unorderedEquals([_wholeFirst, _wholeMiddle]),
  );
  expect(
    http.sent.every(
      (call) => call.headers['ocp-apim-subscription-region'] == null,
    ),
    isTrue,
  );
  await _tap(tester, find.text('关闭'));
  await _setWholeLimit(services, 3, protocol: _azureProtocol);
  await _resumeAzureWhole(tester, services);
  final completed = (await tasks.list(book, () {})).single;
  expect(completed.id, pending.id);
  expect(completed.completed, isTrue);
  expect(http.sent, hasLength(3));
  expect(_textSentToTranslator(http.sent.last), _wholeLast);
}

Future<void> _resumeAzureWhole(
  WidgetTester tester,
  AppServices services,
) async {
  await tester.pumpWidget(
    MaterialApp(
      key: const ValueKey('azure-whole-tasks'),
      home: BookTranslationTasksPage(services: services),
    ),
  );
  await _tap(tester, find.text('摘录样书'));
  await _confirmChapterModel(tester);
  final fields = tester.widgetList<TextField>(find.byType(TextField)).toList();
  expect(fields, hasLength(2));
  expect(fields.every((field) => field.readOnly), isTrue);
  expect(fields.map((field) => field.controller!.text), ['zh-Hans', 'en']);
  await _openWholeReview(tester, 1, 1);
  await _tap(tester, find.text('确认并翻译'));
  await _until(tester, () => find.text('整书翻译完成').evaluate().isNotEmpty);
  await _chooseSavedChapter(tester, '第三章停泊');
  await _until(
    tester,
    () => find.text(_azureWholeResult).evaluate().isNotEmpty,
  );
  await _adoptDisplayedChapter(tester);
}

Future<void> _selectNativeOnlineScene(WidgetTester tester) async {
  await _tap(tester, find.byType(DropdownButtonFormField<ModelScene>));
  await tester.pumpAndSettle();
  await _tap(tester, find.text('在线翻译').last);
}

Future<void> _enterAzureLanguages(WidgetTester tester) async {
  final source = find.widgetWithText(TextField, '源语言代码');
  final target = find.widgetWithText(TextField, '目标语言代码');
  await _until(tester, () => source.hitTestable().evaluate().length == 1);
  expect(tester.widget<TextField>(source).controller!.text, isEmpty);
  expect(tester.widget<TextField>(target).controller!.text, 'zh-Hans');
  await tester.enterText(source, 'zh-Hans');
  await tester.enterText(target, 'en');
}

String _textSentToTranslator(ModelFixtureCall call) {
  final payload = jsonDecode(utf8.decode(call.bytes)) as List;
  final item = payload.single as Map;
  expect(item.keys, ['Text']);
  return item['Text'] as String;
}

ModelFixtureResponse _azureReply(String translated) => (
  status: 200,
  headers: {'content-type': 'application/json'},
  body: Stream.value(
    utf8.encode(
      jsonEncode([
        {
          'translations': [
            {'to': 'en', 'text': translated},
          ],
        },
      ]),
    ),
  ),
);
