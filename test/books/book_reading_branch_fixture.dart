part of 'book_reading_selection_test.dart';

Future<void> _verifyBranch(
  WidgetTester tester,
  MobileAppFixture fixture,
  String text,
  int start,
  int end,
) async {
  await _openSelection(tester, text, start, end);
  await fixture.waitFor(tester, () => find.text('创意改写').evaluate().isNotEmpty);
  await tester.tap(find.text('创意改写'));
  await fixture.waitFor(tester, () => find.text('采用到分支').evaluate().isNotEmpty);
  expect(find.text('创建创意副本？'), findsNothing);
  await tester.enterText(find.byType(TextField), 'Revision😊');
  await tester.tap(find.text('采用到分支'));
  await fixture.waitFor(
    tester,
    () => find.text('对照并采用试写').evaluate().isNotEmpty,
  );
  await tester.tap(find.text('创建全书分支'));
  await fixture.waitFor(
    tester,
    () => find.text('全书分支名称').evaluate().isNotEmpty,
  );
  await tester.enterText(find.widgetWithText(TextField, '全书分支名称'), '第二处试写');
  await tester.pump();
  await tester.tap(find.text('创建'));
  await fixture.waitFor(
    tester,
    () =>
        tester
            .widgetList<ReaderViewport>(find.byType(ReaderViewport))
            .lastOrNull
            ?.text
            .contains('B Revision😊 tail') ==
        true,
  );
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('阅读菜单'));
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('标注与笔记'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('本章版本'));
  await fixture.waitFor(tester, () => find.text('第二处试写').evaluate().isNotEmpty);
  await tester.tap(find.text('第二处试写'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('版本 1'));
  await fixture.waitFor(
    tester,
    () => find.textContaining('B Revision😊 tail').evaluate().isNotEmpty,
  );
  await tester.tap(find.text('原作正文'));
  await tester.pumpAndSettle();
  expect(find.textContaining('B Twin😊 tail'), findsWidgets);
  await _verifyBranchNotes(tester, fixture);
  await _includeCurrentChapter(tester, fixture);
  await tester.tap(find.text('另存为文件'));
  await tester.pumpAndSettle();
  expect(find.text('另存选定版本'), findsOneWidget);
  expect(find.text('Markdown (.md)'), findsOneWidget);
  await tester.tap(find.text('取消'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('关闭'));
  await tester.pumpAndSettle();
  await _checkWorkBranchHistory(tester, fixture);
}

Future<void> _includeCurrentChapter(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  await tester.tap(find.text('加入全书分支'));
  await fixture.waitFor(
    tester,
    () => find.text('全书分支名称').evaluate().isNotEmpty,
  );
  await tester.enterText(find.widgetWithText(TextField, '全书分支名称'), '第二条故事线');
  await tester.pump();
  await tester.tap(find.text('加入章节版本'));
  await fixture.waitFor(
    tester,
    () => find.text('已加入全书分支').evaluate().isNotEmpty,
  );
}

Future<void> _checkWorkBranchHistory(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  final notes = find.byTooltip('标注与笔记');
  if (notes.evaluate().isEmpty) {
    await tester.tap(find.byTooltip('阅读菜单'));
    await tester.pumpAndSettle();
  }
  await tester.tap(notes);
  await tester.pumpAndSettle();
  await tester.tap(find.text('本章版本'));
  await fixture.waitFor(tester, () => find.text('全书分支').evaluate().isNotEmpty);
  await tester.tap(find.text('全书分支'));
  final work = find.widgetWithText(ListTile, '第二条故事线');
  await fixture.waitFor(tester, () => work.evaluate().isNotEmpty);
  await _createEmptyWorkBranch(tester, fixture);
  await tester.tap(work);
  final version = find.widgetWithText(ListTile, '版本 1');
  await fixture.waitFor(tester, () => version.evaluate().isNotEmpty);
  await tester.tap(version);
  await _createHistoricalWorkBranch(tester, fixture);
  await tester.tap(work);
  await fixture.waitFor(tester, () => version.evaluate().isNotEmpty);
  await tester.tap(version);
  final chapter = find.descendant(
    of: find.byType(AlertDialog).last,
    matching: find.widgetWithText(ListTile, '序章'),
  );
  await fixture.waitFor(
    tester,
    () => find.text('第二条故事线 · 版本 1').evaluate().isNotEmpty,
  );
  expect(find.text('备份作品包'), findsOneWidget);
  await tester.tap(find.text('备份作品包'));
  await tester.pumpAndSettle();
  expect(find.text('全部分支'), findsOneWidget);
  expect(find.text('仅当前分支'), findsOneWidget);
  await tester.tapAt(const Offset(8, 8));
  await tester.pumpAndSettle();
  await tester.tap(find.text('跨章设定与提纲'));
  await fixture.waitFor(
    tester,
    () => find.textContaining('提纲 · 已锁定 · 待核对').evaluate().isNotEmpty,
  );
  expect(find.text('第二段收束'), findsOneWidget);
  await tester.tap(
    find.descendant(
      of: find.byType(AlertDialog).last,
      matching: find.text('关闭'),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(chapter);
  await fixture.waitFor(
    tester,
    () => find.textContaining('B Revision😊 tail').evaluate().isNotEmpty,
  );
  await tester.tap(find.widgetWithText(TextButton, '关闭').hitTestable());
  await tester.pumpAndSettle();
  await _readLiveWorkEdition(tester, fixture);
  await _editWorkStoryFromEdition(tester, fixture);
  for (var dialog = 0; dialog < 2; dialog++) {
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog).last,
        matching: find.text('关闭'),
      ),
    );
    await tester.pumpAndSettle();
  }
}

Future<void> _editWorkStoryFromEdition(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  final story = find.widgetWithText(TextButton, '跨章设定与提纲').hitTestable();
  await tester.pumpAndSettle();
  await fixture.waitFor(
    tester,
    () =>
        story.evaluate().length == 1 &&
        tester.widget<TextButton>(story).onPressed != null,
  );
  await tester.tap(story);
  final add = find.widgetWithText(TextButton, '添加提纲').hitTestable();
  await fixture.waitFor(tester, () => add.evaluate().isNotEmpty);
  await tester.tap(add);
  await tester.pumpAndSettle();
  await tester.enterText(find.widgetWithText(TextField, '提纲名称'), '分支独立提纲');
  await tester.enterText(find.widgetWithText(TextField, '提纲内容'), '沿河继续侦察。');
  await tester.pump();
  await tester.tap(find.widgetWithText(FilledButton, '保存').hitTestable());
  final second = find.widgetWithText(ListTile, '版本 2').hitTestable();
  await fixture.waitFor(tester, () => second.evaluate().isNotEmpty);
  await tester.tap(second);
  await fixture.waitFor(tester, () => story.evaluate().isNotEmpty);
  await tester.tap(story);
  await fixture.waitFor(
    tester,
    () => find.text('分支独立提纲').evaluate().isNotEmpty,
  );
  await tester.pumpAndSettle();
  final lock = find.byTooltip('锁定条目');
  expect(lock, findsOneWidget);
  await tester.ensureVisible(lock);
  await tester.pumpAndSettle();
  await tester.tap(lock.hitTestable());
  final third = find.widgetWithText(ListTile, '版本 3').hitTestable();
  await fixture.waitFor(tester, () => third.evaluate().isNotEmpty);
  await tester.tap(third);
  await fixture.waitFor(tester, () => story.evaluate().isNotEmpty);
}

Future<void> _readLiveWorkEdition(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  final action = find.widgetWithText(FilledButton, '阅读此版本').hitTestable();
  await tester.tap(action);
  final viewport = find.byWidgetPredicate(
    (widget) =>
        widget is ReaderViewport && widget.text.contains('B Revision😊 tail'),
  );
  await fixture.waitFor(tester, () => viewport.evaluate().isNotEmpty);
  await tester.pumpAndSettle();
  final view = tester.widget<ReaderViewport>(viewport);
  expect(view.text, contains('A Twin😊'));
  expect(view.onReadSelection, isNotNull);
  expect(view.readingSelectionLabel, '创意改写');
  await tester.tap(find.byTooltip('阅读菜单').hitTestable());
  await tester.pumpAndSettle();
  expect(find.text('第二条故事线 · 版本 1 · 分支正文'), findsOneWidget);
  await tester.tap(find.byType(BackButton).hitTestable());
  await fixture.waitFor(tester, () => action.evaluate().isNotEmpty);
}

Future<void> _createHistoricalWorkBranch(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  final create = find.widgetWithText(TextButton, '从此版本新建分支').hitTestable();
  await fixture.waitFor(tester, () => create.evaluate().isNotEmpty);
  await tester.tap(create);
  await tester.pumpAndSettle();
  await tester.enterText(find.widgetWithText(TextField, '全书分支名称'), '从版本试写');
  await tester.pump();
  await tester.tap(find.widgetWithText(FilledButton, '创建'));
  final heading = find.text('从版本试写').hitTestable();
  await fixture.waitFor(tester, () => heading.evaluate().isNotEmpty);
  expect(find.widgetWithText(ListTile, '版本 1'), findsOneWidget);
  await tester.tap(find.text('返回分支列表'));
  await tester.pumpAndSettle();
  expect(find.textContaining('从版本 1 分出'), findsOneWidget);
}

Future<void> _createEmptyWorkBranch(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  await tester.tap(find.text('新建空分支'));
  await tester.pumpAndSettle();
  await tester.enterText(find.widgetWithText(TextField, '全书分支名称'), '空白试写');
  await tester.pump();
  await tester.tap(find.text('创建'));
  final empty = find.widgetWithText(ListTile, '空白试写');
  await fixture.waitFor(tester, () => empty.evaluate().isNotEmpty);
  await tester.tap(empty);
  await fixture.waitFor(
    tester,
    () => find.text('此分支还没有章节修订。').evaluate().isNotEmpty,
  );
  await _manageEmptyWorkBranch(tester, fixture);
}

Future<void> _manageEmptyWorkBranch(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  Future<void> choose(String action) async {
    await tester.tap(find.text('分支管理').hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(SimpleDialogOption, action).hitTestable(),
    );
    await tester.pumpAndSettle();
  }

  await choose('重命名分支');
  final name = find.widgetWithText(TextField, '全书分支名称');
  expect(tester.widget<TextField>(name).controller!.text, '空白试写');
  await tester.enterText(name, '已更名的试写');
  await tester.pump();
  await tester.tap(find.widgetWithText(FilledButton, '保存名称').hitTestable());
  final branch = find.widgetWithText(ListTile, '已更名的试写').hitTestable();
  await fixture.waitFor(
    tester,
    () => find.text('已更名的试写').hitTestable().evaluate().isNotEmpty,
  );
  await choose('归档分支');
  await fixture.waitFor(tester, () => branch.evaluate().isNotEmpty);
  expect(find.text('已归档分支'), findsOneWidget);
  await tester.tap(branch);
  await fixture.waitFor(
    tester,
    () => find.text('分支管理').hitTestable().evaluate().isNotEmpty,
  );
  await choose('删除分支');
  await tester.tap(find.widgetWithText(TextButton, '取消').hitTestable());
  await tester.pumpAndSettle();
  expect(find.text('已更名的试写').hitTestable(), findsOneWidget);
  await choose('恢复分支');
  await fixture.waitFor(tester, () => branch.evaluate().isNotEmpty);
  expect(find.text('已归档分支'), findsNothing);
  await tester.tap(branch);
  await fixture.waitFor(
    tester,
    () => find.text('分支管理').hitTestable().evaluate().isNotEmpty,
  );
  await choose('归档分支');
  await fixture.waitFor(tester, () => branch.evaluate().isNotEmpty);
  await tester.tap(branch);
  await fixture.waitFor(
    tester,
    () => find.text('分支管理').hitTestable().evaluate().isNotEmpty,
  );
  await choose('删除分支');
  await tester.tap(find.widgetWithText(FilledButton, '删除分支').hitTestable());
  await fixture.waitFor(
    tester,
    () => find.text('暂无归档分支').evaluate().isNotEmpty,
  );
  expect(branch, findsNothing);
  await tester.tap(find.text('返回当前分支').hitTestable());
  await tester.pumpAndSettle();
}

Future<void> _verifyBranchNotes(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  await tester.tap(find.text('设定与提纲'));
  await fixture.waitFor(
    tester,
    () => find.text('暂无书写记录').evaluate().isNotEmpty,
  );
  await tester.tap(find.text('添加提纲'));
  await tester.pumpAndSettle();
  await tester.enterText(find.widgetWithText(TextField, '提纲名称'), '第二段收束');
  await tester.enterText(find.widgetWithText(TextField, '提纲内容'), '沿原路返回。');
  await tester.pump();
  await tester.tap(find.text('保存'));
  await fixture.waitFor(
    tester,
    () => find.textContaining('提纲 · 待核对').evaluate().isNotEmpty,
  );
  await tester.tap(find.byTooltip('锁定条目'));
  await fixture.waitFor(
    tester,
    () => find.byTooltip('解除锁定').evaluate().isNotEmpty,
  );
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(ListTile, '第二段收束'));
  await tester.pumpAndSettle();
  expect(
    tester.widget<TextField>(find.widgetWithText(TextField, '提纲内容')).readOnly,
    isTrue,
  );
  expect(find.text('保存'), findsNothing);
  final closeTopDialog = find.descendant(
    of: find.byType(AlertDialog).last,
    matching: find.text('关闭'),
  );
  await tester.tap(closeTopDialog);
  await tester.pumpAndSettle();
  await tester.tap(closeTopDialog);
  await tester.pumpAndSettle();
}
