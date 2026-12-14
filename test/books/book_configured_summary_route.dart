part of 'book_reading_selection_test.dart';

void _registerConfiguredSummaryTests() {
  const windows = TargetPlatformVariant({TargetPlatform.windows});
  testWidgets(
    'a reviewed volume summary retries the same request, opens its saved result and follows an exact citation',
    _configuredSummaryRoute,
    variant: windows,
  );
  for (final changeSource in [false, true]) {
    testWidgets(
      'a pending volume response is discarded when ${changeSource ? 'a selected source changes' : 'summary consent is revoked'}',
      (tester) =>
          _configuredSummaryCancelled(tester, changeSource: changeSource),
      variant: windows,
    );
  }
}

Future<void> _configuredSummaryRoute(WidgetTester tester) async {
  final requests = <(String, String)>[];
  final fixture = await _prepareSummaryModelReader(
    tester,
    BookConfiguredAssistant(
      budget: const BookAssistantBudget(requests: 2, characters: 48000),
      completeLocally: (request, id, token) async {
        token.check();
        requests.add((id, request.jsonBody));
        return requests.length == 1
            ? configuredSummaryFixtureReply(sources: ['4.1'])
            : configuredSummaryFixtureReply();
      },
    ),
  );
  await _openReviewedSummaryVolume(tester, fixture);
  await _prepareSummaryModelRequest(tester, fixture, grant: true);
  final policy = fixture.services.externalSharingPolicy;
  expect(policy.consents.map((target) => target.purpose), [
    ExternalSharingPurpose.summary,
  ]);
  expect(requests, isEmpty);

  final reviewed = await _previewSummaryPayload(tester, fixture);
  final payload = summaryFixturePayload(reviewed);
  expect(payload['coverage'], {
    'first': 1,
    'last': 3,
    'summarized': [1, 3],
    'unavailable': [2],
    'pending': [],
  });
  expect((payload['sources'] as List).map((item) => item['id']), [
    '1.1',
    '3.1',
    '3.2',
  ]);
  expect(reviewed, contains(summaryLatePoint));
  expect(reviewed, isNot(contains(summaryRawOnly)));
  expect(reviewed, isNot(contains(summaryFuturePoint)));
  expect(reviewed, isNot(contains(fixtureModelSecret)));
  expect(requests, isEmpty);
  await _tapModelAction(tester, fixture, '确认执行一次');
  await fixture.waitFor(
    tester,
    () => find.text('模型综合的要点或出处格式无法核对').evaluate().isNotEmpty,
  );
  expect(find.text('查看第 4 章第 1 段原文'), findsNothing);
  await _tapModelAction(tester, fixture, '预览请求');
  await _tapModelAction(tester, fixture, '确认重试一次');
  await fixture.waitFor(tester, () => _finding().evaluate().isNotEmpty);
  expect(requests, [requests.first, requests.first]);
  expect(requests.first.$2, reviewed);

  await _closeSummaryModel(tester, fixture);
  await _prepareSummaryModelRequest(tester, fixture, grant: false);
  await _tapModelAction(tester, fixture, '预览请求');
  await fixture.waitFor(
    tester,
    () => find.textContaining('今日用量 2/2 次').evaluate().isNotEmpty,
  );
  await _tapModelAction(tester, fixture, '读取已保存结果');
  await fixture.waitFor(tester, () => _finding().evaluate().isNotEmpty);
  await _tapModelAction(tester, fixture, '查看第 3 章第 2 段原文');
  final reader = find.byType(ReaderViewport);
  await fixture.waitFor(
    tester,
    () =>
        reader.evaluate().isNotEmpty &&
        tester.widget<ReaderViewport>(reader).highlight != null,
  );
  final view = tester.widget<ReaderViewport>(reader);
  final range = view.highlight!;
  expect(view.text.substring(range.start, range.end), summaryLatePoint);
  expect(range.start, greaterThan(view.text.indexOf(summaryRepeatedPhrase)));
  expect(requests, hasLength(2));
  debugPrint(
    'ZP_CONFIGURED_SUMMARY_ROUTE retry=1 saved=1 coverage=2/3 sources=3 excerptOnly=true occurrence=2',
  );
}

Future<void> _configuredSummaryCancelled(
  WidgetTester tester, {
  required bool changeSource,
}) async {
  final lateReply = Completer<String>();
  (String, CancellationToken)? sent;
  final fixture = await _prepareSummaryModelReader(
    tester,
    BookConfiguredAssistant(
      completeLocally: (request, id, token) {
        sent = (id, token);
        return lateReply.future;
      },
    ),
  );
  addTearDown(() {
    if (!lateReply.isCompleted) {
      lateReply.complete(configuredSummaryFixtureReply());
    }
  });
  await _openReviewedSummaryVolume(tester, fixture);
  await _prepareSummaryModelRequest(tester, fixture, grant: true);
  await _tapModelAction(tester, fixture, '预览请求');
  await _tapModelAction(tester, fixture, '确认执行一次');
  await fixture.waitFor(tester, () => sent != null);
  final (id, token) = sent!;
  final books = fixture.services.books;
  final book = tester
      .widget<BookReaderPage>(find.byType(BookReaderPage, skipOffstage: false))
      .book;
  if (changeSource) {
    final catalog = (await _awaitSummaryChange(
      tester,
      fixture,
      books.store.entry(book),
    ))!.chapters;
    await _awaitSummaryChange(
      tester,
      fixture,
      saveBookSummaryChapter(
        books,
        book,
        catalog[2],
        '$summaryEarlyPoint\n\n换版后的段落。',
      ),
    );
  } else {
    final policy = fixture.services.externalSharingPolicy;
    await _awaitSummaryChange(
      tester,
      fixture,
      policy.setConsent(policy.consents.single, false),
    );
  }
  await fixture.waitFor(
    tester,
    () => token.isCancelled && find.text('模型分卷提要').evaluate().isEmpty,
  );
  lateReply.complete(configuredSummaryFixtureReply());
  await tester.pump();
  final record = await _awaitSummaryChange(
    tester,
    fixture,
    books.store.readBookValue(book, 'books_assistant:${book.id}:$id'),
  );
  expect(record, containsPair('status', 'pending'));
  expect(record, isNot(contains('result')));
  expect(_finding(), findsNothing);
  debugPrint(
    'ZP_CONFIGURED_SUMMARY_CANCELLED sourceChanged=$changeSource persisted=false',
  );
}

Future<MobileAppFixture> _prepareSummaryModelReader(
  WidgetTester tester,
  BookConfiguredAssistant model,
) async {
  final fixture = MobileAppFixture();
  await tester.runAsync(
    () => fixture.initialize(
      assistant: BookReadingAssistant(
        const ExtractiveBookAssistant(),
        purposes: ExtractiveBookAssistant.purposes,
        supportsCustomPrompts: false,
      ),
      configuredAssistant: model,
    ),
  );
  addTearDown(() => fixture.finish(tester));
  final (book, first) = (await tester.runAsync(() => _saveNovel(fixture)))!;
  final catalog = (await tester.runAsync(() async {
    final books = fixture.services.books;
    await configureSummaryFixtureModel(fixture.services);
    final chapters = await saveBookSummaryFixture(books, book, first);
    await saveBookSummaryChapter(books, book, chapters.first, summaryFirstBody);
    return chapters;
  }))!;
  await _mountNovel(tester, fixture, book, catalog.first, catalog: catalog);
  return fixture;
}

Future<void> _openReviewedSummaryVolume(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  await _openReaderTools(tester, fixture, '整书提要');
  await _setSummaryReadRange(tester);
  await _generateSummaryVolume(tester, fixture);
}

Future<void> _prepareSummaryModelRequest(
  WidgetTester tester,
  MobileAppFixture fixture, {
  required bool grant,
}) async {
  final action = find.widgetWithText(OutlinedButton, '模型综合提要');
  await fixture.waitFor(
    tester,
    () =>
        action.evaluate().length == 1 &&
        tester.widget<OutlinedButton>(action).onPressed != null,
  );
  await _tapSummaryControl(tester, action);
  await fixture.waitFor(
    tester,
    () => find.text('模型授权检查').evaluate().isNotEmpty,
  );
  expect(find.text('总结'), findsOneWidget);
  if (grant) await _tapModelAction(tester, fixture, '同意此用途');
  await _tapModelAction(tester, fixture, '准备模型请求');
  await fixture.waitFor(
    tester,
    () => find.widgetWithText(AppBar, '模型分卷提要').evaluate().length == 1,
  );
}

Future<String> _previewSummaryPayload(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  await _tapModelAction(tester, fixture, '预览请求');
  final tile = find.widgetWithText(ExpansionTile, '查看完整请求内容');
  await fixture.waitFor(tester, () => tile.evaluate().length == 1);
  await tester.ensureVisible(tile);
  await tester.pump();
  await tester.tap(tile.hitTestable());
  await tester.pumpAndSettle();
  final fields = find.descendant(
    of: tile,
    matching: find.byType(SelectableText),
  );
  final reviewed = tester.widget<SelectableText>(fields).data!;
  await tester.tap(tile.hitTestable());
  await tester.pumpAndSettle();
  return reviewed;
}

Future<void> _closeSummaryModel(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  await _tapModelAction(tester, fixture, '关闭');
  await fixture.waitFor(
    tester,
    () =>
        find.widgetWithText(AppBar, '模型分卷提要').evaluate().isEmpty &&
        find.text('整书提要').evaluate().isNotEmpty,
  );
}

Finder _finding() => find.byWidgetPredicate(
  (item) => item is SelectableText && item.data == summaryModelFinding,
);
