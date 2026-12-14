part of 'book_reading_selection_test.dart';

Future<void> _summaryRollupRoute(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  final prompts = <BookAssistantPrompt>[];
  await tester.runAsync(
    () => fixture.initialize(
      assistant: BookReadingAssistant(
        FakeBookAssistantProvider((prompt, token) async {
          token.check();
          prompts.add(prompt);
          return '摘要 ${prompt.quote}';
        }),
      ),
    ),
  );
  addTearDown(() => fixture.finish(tester));
  final (book, first) = (await tester.runAsync(() => _saveNovel(fixture)))!;
  final books = fixture.services.books;
  final catalog = (await tester.runAsync(
    () => saveBookSummaryFixture(books, book, first),
  ))!;
  await _mountNovel(tester, fixture, book, catalog.first, catalog: catalog);
  final counters = PerformanceCounters.enabled;
  PerformanceCounters.enabled = true;
  addTearDown(() => PerformanceCounters.enabled = counters);
  final requests = PerformanceCounters.snapshot()['network.started'];
  await _openReaderTools(tester, fixture, '整书提要');
  expect(find.text('1 / 1 章可处理'), findsOneWidget);
  await _setSummaryReadRange(tester);
  expect(find.text('2 / 3 章可处理'), findsOneWidget);
  await _tapSummaryControl(tester, find.text('缺章明细（1）'));
  expect(find.text('第 2 章'), findsOneWidget);
  await _generateSummaryVolume(tester, fixture);
  final reviewed = [for (final prompt in prompts) prompt.quote];
  expect(reviewed, [
    'A $_quote',
    'B $_quote tail',
    summaryEarlyPoint,
    summaryLatePoint,
  ]);
  expect(find.text(summaryLaterVolume), findsNothing);
  final late = find.widgetWithText(ListTile, '摘要 $summaryLatePoint');
  await _awaitSummaryChange(
    tester,
    fixture,
    saveBookSummaryChapter(
      books,
      book,
      catalog[2],
      '$summaryEarlyPoint\n\n$summaryLatePoint 新记录。',
    ),
  );
  await _tapSummaryControl(
    tester,
    find.descendant(of: late, matching: find.text('查看第 3 章原文')),
  );
  await fixture.waitFor(
    tester,
    () => find.text('摘要出处已变化，请重新打开整书提要后生成').evaluate().isNotEmpty,
  );
  expect(find.text('整书提要'), findsOneWidget);
  expect(find.text('摘要 $summaryLatePoint'), findsNothing);
  expect(find.text('第 3 章出处已变化'), findsWidgets);
  expect(prompts, hasLength(4));
  await _tapSummaryControl(tester, find.text('关闭'));
  await fixture.waitFor(tester, () => find.text('整书提要').evaluate().isEmpty);
  await _openReaderTools(tester, fixture, '整书提要');
  await _setSummaryReadRange(tester);
  await _generateSummaryVolume(tester, fixture);
  final updated = find.widgetWithText(ListTile, '摘要 $summaryLatePoint 新记录。');
  await _tapSummaryControl(
    tester,
    find.descendant(of: updated, matching: find.text('查看第 3 章原文')),
  );
  final reader = find.byType(ReaderViewport);
  await fixture.waitFor(
    tester,
    () =>
        reader.evaluate().isNotEmpty &&
        tester.widget<ReaderViewport>(reader).highlight != null,
  );
  final view = tester.widget<ReaderViewport>(reader);
  final highlighted = view.highlight!;
  expect(
    view.text.substring(highlighted.start, highlighted.end),
    '$summaryLatePoint 新记录。',
  );
  expect(
    highlighted.start,
    greaterThan(view.text.indexOf(summaryRepeatedPhrase)),
  );
  expect(prompts.skip(4).map((prompt) => prompt.quote), [
    summaryEarlyPoint,
    '$summaryLatePoint 新记录。',
  ]);
  expect(PerformanceCounters.snapshot()['network.started'], requests);
  expect(tester.takeException(), isNull);
  debugPrint('ZP_SUMMARY_ROUTE stale=true cutoff=3 occurrence=2 network=0');
}

Future<void> _setSummaryReadRange(WidgetTester tester) async {
  await _tapSummaryControl(tester, find.text('已读范围'));
  final cutoff = find.widgetWithText(TextField, '最后读完的章号');
  await tester.enterText(cutoff, '3');
  await tester.pumpAndSettle();
}

Future<void> _summaryRollupRevocation(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  final reply = Completer<String>();
  (BookAssistantPrompt, CancellationToken)? executing;
  await tester.runAsync(
    () => fixture.initialize(
      assistant: BookReadingAssistant(
        FakeBookAssistantProvider((prompt, token) {
          executing = (prompt, token);
          return reply.future;
        }),
      ),
    ),
  );
  addTearDown(() => fixture.finish(tester));
  addTearDown(() {
    if (!reply.isCompleted) reply.complete('迟到的旧摘要');
  });
  final (book, first) = (await tester.runAsync(() => _saveNovel(fixture)))!;
  final books = fixture.services.books;
  final catalog = (await tester.runAsync(
    () => saveBookSummaryFixture(books, book, first),
  ))!;
  await _mountNovel(tester, fixture, book, catalog.first, catalog: catalog);
  await _openReaderTools(tester, fixture, '整书提要');
  await _tapSummaryControl(tester, find.text('总结可处理章节'));
  await fixture.waitFor(tester, () => executing != null);
  final (prompt, token) = executing!;
  await _awaitSummaryChange(
    tester,
    fixture,
    books.readingCleanup.save([
      ReadingCleanupRule(
        text: 'Twin',
        replacement: 'Filtered',
        bookId: book.id,
      ),
    ]),
  );
  await fixture.waitFor(
    tester,
    () => token.isCancelled && find.text('整书提要').evaluate().isEmpty,
  );
  reply.complete('迟到的旧摘要');
  await tester.pump();
  final record = await _awaitSummaryChange(
    tester,
    fixture,
    books.store.readBookValue(book, 'books_assistant:${book.id}:${prompt.id}'),
  );
  expect(record, containsPair('status', 'pending'));
  expect(record, isNot(contains('result')));
  expect(find.text('迟到的旧摘要'), findsNothing);
}

Future<T> _awaitSummaryChange<T>(
  WidgetTester tester,
  MobileAppFixture fixture,
  Future<T> pending,
) async {
  var complete = false;
  late T result;
  Object? failure;
  StackTrace? trace;
  unawaited(
    pending.then<void>(
      (value) {
        result = value;
        complete = true;
      },
      onError: (Object error, StackTrace stack) {
        failure = error;
        trace = stack;
        complete = true;
      },
    ),
  );
  await fixture.waitFor(tester, () => complete);
  if (failure case final error?) Error.throwWithStackTrace(error, trace!);
  return result;
}

Future<void> _generateSummaryVolume(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  await _tapSummaryControl(tester, find.text('总结可处理章节'));
  await fixture.waitFor(
    tester,
    () =>
        find.text('覆盖 2 / 3 章（66%）').evaluate().isNotEmpty &&
        find.byType(LinearProgressIndicator).evaluate().isEmpty,
  );
  await _tapSummaryControl(tester, find.text('分卷提要'));
  await _tapSummaryControl(tester, find.text(summaryFirstVolume));
}

Future<void> _tapSummaryControl(WidgetTester tester, Finder target) async {
  if (target.hitTestable().evaluate().isEmpty) {
    final dialog = find.widgetWithText(AlertDialog, '整书提要');
    final scroll = find
        .descendant(of: dialog, matching: find.byType(Scrollable))
        .first;
    if (target.evaluate().isEmpty) {
      await tester.scrollUntilVisible(target, 110, scrollable: scroll);
    } else {
      await tester.ensureVisible(target);
    }
    await tester.pump();
  }
  await tester.tap(target.hitTestable());
  await tester.pump();
}
