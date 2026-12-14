part of 'phase_two_local_excerpt_test.dart';

Future<void> _checkVolumeSummary(WidgetTester tester) => _withOfflineReader(
  tester,
  _passage,
  (services) async {
    final assistant = services.books.readingAssistant!;
    Future<int> used() async =>
        (await assistant.usage(services.books.store)).requests;
    final before = await used();
    await _tap(tester, find.byTooltip('阅读菜单'));
    await _tap(tester, find.byTooltip('标注与笔记'));
    await _tap(tester, find.text('整书提要'));
    await _until(
      tester,
      () => find.widgetWithText(AlertDialog, '整书提要').evaluate().isNotEmpty,
    );
    await _tapOverview(tester, find.text('已读范围'));
    await _setNativeSummaryCutoff(tester, '3');
    await _until(tester, () => find.text('2 / 3 章可处理').evaluate().isNotEmpty);
    await _tapOverview(tester, find.text('缺章明细（1）'));
    await _until(tester, () => find.text('第 2 章').evaluate().isNotEmpty);
    await _startNativeOverview(tester);
    await _until(
      tester,
      () =>
          find.text('覆盖 2 / 3 章（66%）').evaluate().isNotEmpty &&
          find.byType(LinearProgressIndicator).evaluate().isEmpty,
    );
    expect(await used(), before + 3);
    await _tapOverview(tester, find.text('分卷提要'));
    expect(find.text(summaryFirstVolume), findsOneWidget);
    expect(find.text(summaryLaterVolume), findsNothing);
    await _tapOverview(tester, find.text('整本书'));
    await _until(tester, () => find.text('3 / 4 章可处理').evaluate().isNotEmpty);
    await _startNativeOverview(tester);
    await _until(
      tester,
      () =>
          find.text('覆盖 3 / 4 章（75%）').evaluate().isNotEmpty &&
          find.byType(LinearProgressIndicator).evaluate().isEmpty,
    );
    expect(await used(), before + 4);
    await _tapOverview(tester, find.text('分卷提要'));
    expect(find.text(summaryLaterVolume), findsOneWidget);
    await _tapOverview(tester, find.text(summaryFirstVolume));
    final tile = find.widgetWithText(ListTile, summaryLatePoint);
    await _tapOverview(
      tester,
      find.descendant(of: tile, matching: find.text('查看第 3 章原文')),
    );
    final reader = find.byType(ReaderViewport);
    await _until(
      tester,
      () =>
          reader.evaluate().isNotEmpty &&
          tester.widget<ReaderViewport>(reader).highlight != null,
    );
    final view = tester.widget<ReaderViewport>(reader);
    final range = view.highlight!;
    expect(view.text.substring(range.start, range.end), summaryLatePoint);
    expect(range.start, greaterThan(view.text.indexOf(summaryRepeatedPhrase)));
    expect(await used(), before + 4);
    debugPrint(
      'ZP_SUMMARY_OVERVIEW_VERIFIED read=2/3 whole=3/4 gap=2 saved=3 new=1 occurrence=2 network=0',
    );
  },
  fullCatalog: true,
  setupCatalog: (services, book, first) async {
    await saveBookSummaryFixture(services.books, book, first);
  },
);

Future<void> _setNativeSummaryCutoff(WidgetTester tester, String value) async {
  final field = find.widgetWithText(TextField, '最后读完的章号');
  await _tapOverview(tester, field);
  final input = tester.state<EditableTextState>(
    find.descendant(of: field, matching: find.byType(EditableText)),
  );
  input.userUpdateTextEditingValue(
    TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    ),
    SelectionChangedCause.keyboard,
  );
  input.widget.focusNode.unfocus();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  expect(input.widget.controller.text, value);
}

Future<void> _tapOverview(WidgetTester tester, Finder target) async {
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
  await _tap(tester, target);
}

Future<void> _startNativeOverview(WidgetTester tester) async {
  for (var attempt = 0; attempt < 3; attempt++) {
    await _tapOverview(tester, find.text(_summaryStart));
    await _until(
      tester,
      () => find.byType(LinearProgressIndicator).evaluate().isEmpty,
    );
    if (find.text(_summaryPaused).evaluate().isEmpty) return;
    debugPrintSynchronously(
      'ZP_SUMMARY_UI_PAUSED state=${tester.binding.lifecycleState}',
    );
    await _waitForSummaryForeground(tester);
  }
  fail('The local summary remained paused.');
}
