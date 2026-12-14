import 'dart:async';
import 'dart:io';

import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zero_player/app/shell.dart';
import 'package:zero_player/core/diagnostics/performance_counters.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/application/book_chapter_summary.dart';
import 'package:zero_player/features/books/application/book_reading_assistant.dart';
import 'package:zero_player/features/books/application/book_reading_snapshot.dart';
import 'package:zero_player/features/books/application/book_prompt_templates.dart';
import 'package:zero_player/features/books/application/book_summary_overview.dart';
import 'package:zero_player/features/books/application/book_translation_tasks.dart';
import 'package:zero_player/features/books/application/extractive_book_assistant.dart';
import 'package:zero_player/features/books/application/book_text_model_request.dart';
import 'package:zero_player/features/books/data/book_creative_drafts.dart';
import 'package:zero_player/features/books/data/book_reading_cleanup.dart';
import 'package:zero_player/features/books/data/book_store.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_assistant.dart';
import 'package:zero_player/features/books/domain/book_prompt_template.dart';
import 'package:zero_player/features/books/presentation/book_reader_page.dart';
import 'package:zero_player/features/books/presentation/reader_pagination.dart';
import 'package:zero_player/features/books/presentation/reader_style.dart';
import 'package:zero_player/features/books/presentation/reading_mark_span.dart';
import 'package:zero_player/features/settings/data/model_scene_bindings.dart';
import 'package:zero_player/features/supervision/application/external_sharing_policy.dart';

import '../../test_support/book_fixture_source.dart';
import '../../test_support/book_assistant_fixture.dart';
import '../../test_support/book_summary_fixture.dart';
import '../../test_support/mobile_app_fixture.dart';
import '../../test_support/model_service_fixture.dart';

part 'book_prompt_reader_route.dart';
part 'book_model_reader_route.dart';

part 'book_reading_branch_fixture.dart';
part 'book_summary_reader_route.dart';
part 'book_branch_summary_route.dart';
part 'book_configured_summary_route.dart';
part 'book_summary_batch_cases.dart';

void main() {
  _registerConfiguredSummaryTests();
  _registerLocalSummaryBatchTests();
  testWidgets(
    'historical branch summaries isolate the cache and jump within their edition',
    _branchSummaryRoute,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
  testWidgets(
    'the reader anchors the second repeated emoji selection and drops stale UI',
    _verifySelection,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
  testWidgets(
    'the local extractive assistant answers and cites the second matching selection',
    _localExtractiveRoute,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
  testWidgets(
    'the chapter translation dialog resumes after the reader goes into background',
    _chapterTranslationRoute,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
  testWidgets(
    'the reader adopts a full translation and checks current rules before showing an old original',
    _adoptedTranslationRoute,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
  testWidgets(
    'the reader edits a glossary and resumes an older task with its frozen terms',
    _glossaryReaderRoute,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
  testWidgets(
    'book prompt editing changes selection work and a resumed task keeps its original template',
    _promptReaderRoute,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
  _registerWorkbenchTests();
  testWidgets(
    'a reader override checks the exact model for a verified selection and records limited consent',
    _configuredModelReaderRoute,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
  testWidgets(
    'configured translation and question use a reviewed request and cite the selected occurrence',
    _configuredRequestReaderRoute,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
  testWidgets(
    'backgrounding a configured request cancels the provider and exposes the pending retry',
    _configuredRequestBackground,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
  testWidgets(
    'chapter summaries cite the real repeated passage and reuse completed blocks',
    _chapterSummaryRoute,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
  testWidgets(
    'the book overview reports missing chapters and opens only saved chapter summaries',
    _bookOverviewRoute,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
  testWidgets(
    'the book overview clips volumes, rejects a changed anchor, and jumps to the exact saved block',
    _summaryRollupRoute,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
  testWidgets(
    'changing display rules cancels a pending volume summary and discards its late answer',
    _summaryRollupRevocation,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
  testWidgets(
    'a chosen direction prepares a local draft for the selected passage without changing the original',
    _creativeDirectionRoute,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
  testWidgets(
    'the download hub opens a saved translation task in its reader',
    _translationTaskHub,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
  testWidgets(
    'an imported TXT selection can be saved as a full revision from the reader',
    _importedTextRevision,
    skip: !Platform.isWindows,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
}

Future<void> _localExtractiveRoute(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  await tester.runAsync(
    () => fixture.initialize(
      assistant: BookReadingAssistant(
        const ExtractiveBookAssistant(),
        purposes: ExtractiveBookAssistant.purposes,
      ),
    ),
  );
  addTearDown(() => fixture.finish(tester));
  final (book, chapter) = (await tester.runAsync(() => _saveNovel(fixture)))!;
  await _mountNovel(tester, fixture, book, chapter);
  final before = PerformanceCounters.enabled;
  addTearDown(() => PerformanceCounters.enabled = before);
  PerformanceCounters.enabled = true;
  final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;
  final reader = find.byType(ReaderViewport);
  final text = tester.widget<ReaderViewport>(reader).text;
  final start = text.lastIndexOf(_quote);
  final end = start + _quote.length;
  await _openSelection(tester, text, start, end);
  await fixture.waitFor(tester, () => find.text('阅读助手').evaluate().isNotEmpty);
  await tester.tap(find.text('阅读助手'));
  await tester.pumpAndSettle();
  expect(find.text('本机摘录 · 从可见原文提取相关句子'), findsOneWidget);
  expect(find.widgetWithText(ChoiceChip, '翻译'), findsNothing);
  await tester.enterText(find.byType(TextField), 'Where is Twin?');
  await tester.pump();
  await tester.tap(find.text('提交问题'));
  final origin = find.text('查看原文出处').hitTestable();
  await fixture.waitFor(tester, () => origin.evaluate().isNotEmpty);
  expect(
    tester.widget<SelectableText>(find.byType(SelectableText)).data,
    _quote,
  );
  await tester.tap(origin);
  await fixture.waitFor(
    tester,
    () => tester.widget<ReaderViewport>(reader).highlight != null,
  );
  expect(
    tester.widget<ReaderViewport>(reader).highlight,
    TextRange(start: start, end: end),
  );
  expect(PerformanceCounters.snapshot()['network.started'] ?? 0, requests);
}

Future<void> _translationTaskHub(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  final calls = <BookAssistantPrompt>[];
  final provider = FakeBookAssistantProvider((prompt, token) async {
    token.check();
    calls.add(prompt);
    return '译文 ${prompt.quote}';
  });
  await tester.runAsync(
    () => fixture.initialize(assistant: BookReadingAssistant(provider)),
  );
  final book = await tester.runAsync(() async {
    final (book, chapter) = await _saveNovel(fixture);
    await BookTranslationTasks(fixture.services.books.store).begin(
      book: book,
      chapters: [chapter],
      whole: false,
      provider: provider.id,
      language: '英语',
      check: () {},
    );
    return book;
  });
  await fixture.pump(tester);
  GoRouter.of(tester.element(find.byType(AppShell))).go('/downloads');
  final button = find.widgetWithText(TextButton, '阅读助手任务').hitTestable();
  await fixture.waitFor(tester, () => button.evaluate().isNotEmpty);
  await tester.tap(button);
  final task = find.widgetWithText(ListTile, book!.title).hitTestable();
  await fixture.waitFor(tester, () => task.evaluate().isNotEmpty);
  await tester.tap(task);
  await fixture.waitFor(tester, () => find.text('本章翻译').evaluate().isNotEmpty);
  expect(find.byType(BookReaderPage), findsOneWidget);
  expect(
    tester.widget<TextField>(find.byType(TextField)).controller!.text,
    '英语',
  );
  expect(calls, isEmpty);
  await tester.tap(find.text('开始翻译'));
  await fixture.waitFor(
    tester,
    () => find.text('本章翻译完成').evaluate().isNotEmpty,
  );
  expect(calls, hasLength(3));
}

Future<void> _importedTextRevision(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  await tester.runAsync(fixture.initialize);
  addTearDown(() => fixture.finish(tester));
  final books = fixture.services.books;
  final source = File('${fixture.directory.path}/原件.TXT');
  final target = File('${fixture.directory.path}/修改.TXT');
  const body = '第一章\nA $_quote\n\nB $_quote tail\n第二章\n未改动。';
  final (book, catalog) = (await tester.runAsync(() async {
    await source.writeAsString(body);
    final book = await books.importLocal(source);
    await books.store.write(
      'books_reader_preferences',
      const ReaderPreferences(mode: ReaderTurnMode.scroll).toJson(),
    );
    return (book, (await books.store.entry(book))!.chapters);
  }))!;
  final beforePicker = FileSelectorPlatform.instance;
  FileSelectorPlatform.instance = _RevisionPicker(target.path);
  addTearDown(() => FileSelectorPlatform.instance = beforePicker);
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    paths,
    (_) async => fixture.directory.path,
  );
  addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
  await _mountNovel(tester, fixture, book, catalog.first, catalog: catalog);
  final visible = tester
      .widget<ReaderViewport>(find.byType(ReaderViewport))
      .text;
  final start = visible.lastIndexOf(_quote);
  await _openSelection(
    tester,
    visible,
    start,
    start + _quote.length,
    menuLabel: '创意改写',
  );
  await fixture.waitFor(
    tester,
    () => find.text('创建创意副本？').evaluate().isNotEmpty,
  );
  await tester.tap(find.text('创建创意副本'));
  await fixture.waitFor(tester, () => find.text('保存草稿').evaluate().isNotEmpty);
  await tester.enterText(find.byType(TextField), 'Revised😊');
  await tester.pump();
  final saveFile = find.widgetWithText(FilledButton, '另存修改版 TXT');
  expect(tester.widget<FilledButton>(saveFile).onPressed, isNull);
  await tester.tap(find.text('保存草稿'));
  await fixture.waitFor(
    tester,
    () => tester.widget<FilledButton>(saveFile).onPressed != null,
  );
  await tester.tap(saveFile);
  await fixture.waitFor(
    tester,
    () => find.text('已另存修改版').evaluate().isNotEmpty,
  );
  expect(
    await tester.runAsync(target.readAsString),
    contains('A $_quote\n\nB Revised😊 tail'),
  );
  expect(await tester.runAsync(source.readAsString), body);
  expect(tester.takeException(), isNull);
}

final class _RevisionPicker extends FileSelectorPlatform {
  _RevisionPicker(this.destination);
  final String destination;

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async => FileSaveLocation(destination);
}

Future<void> _chapterTranslationRoute(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  final prompts = <BookAssistantPrompt>[];
  final provider = FakeBookAssistantProvider((prompt, token) async {
    prompts.add(prompt);
    if (prompts.length == 2) {
      final paused = Completer<String>();
      final detach = token.listen(
        () => paused.completeError(const RequestCancelled()),
      );
      try {
        return await paused.future;
      } finally {
        detach();
      }
    }
    return '译文 ${prompt.quote}';
  });
  await tester.runAsync(
    () => fixture.initialize(assistant: BookReadingAssistant(provider)),
  );
  addTearDown(() => fixture.finish(tester));
  final (book, chapter) = (await tester.runAsync(() => _saveNovel(fixture)))!;
  final second = BookChapter('第二章', book.uri.replace(path: '/second'));
  final catalog = [chapter, second];
  await tester.runAsync(
    () => _saveExtraChapter(fixture, book, catalog, second),
  );
  await _mountNovel(tester, fixture, book, chapter, catalog: catalog);
  await tester.tap(find.byTooltip('阅读菜单'));
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('标注与笔记'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('翻译本章'));
  await tester.pumpAndSettle();
  expect(find.text('本章翻译'), findsOneWidget);
  await tester.enterText(find.byType(TextField), '英语');
  await tester.pump();
  await _configureTranslationUsage(tester, fixture);
  expect(prompts, isEmpty);
  await tester.tap(find.text('开始翻译'));
  await fixture.waitFor(
    tester,
    () => prompts.length == 2 && find.text('1 / 3 段').evaluate().isNotEmpty,
  );
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  await fixture.waitFor(
    tester,
    () => find.textContaining('已暂停').evaluate().isNotEmpty,
  );
  expect(find.text('采用本章译文'), findsNothing);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.pump();
  await tester.tap(find.text('关闭'));
  await tester.pumpAndSettle();
  await _openTranslationTasks(tester, fixture);
  final paused = find.textContaining('已记录 0 / 1 章');
  expect(paused, findsOneWidget);
  await tester.tap(paused);
  await fixture.waitFor(tester, () => find.text('开始翻译').evaluate().isNotEmpty);
  expect(
    tester.widget<TextField>(find.byType(TextField)).controller!.text,
    '英语',
  );
  await fixture.waitFor(
    tester,
    () => find.textContaining('今日用量（UTC） 2/5 次').evaluate().isNotEmpty,
  );
  await tester.tap(find.text('开始翻译'));
  await fixture.waitFor(
    tester,
    () => find.text('本章翻译完成').evaluate().isNotEmpty,
  );
  expect(find.text('3 / 3 段'), findsOneWidget);
  expect(find.text('译文 A $_quote'), findsOneWidget);
  expect(find.text('A $_quote'), findsOneWidget);
  expect(prompts.map((prompt) => prompt.quote), [
    '序章',
    'A $_quote',
    'A $_quote',
    'B $_quote tail',
  ]);
  expect(prompts[1].id, prompts[2].id);
  expect(prompts.map((prompt) => prompt.input).toSet(), {'英语'});
  expect(tester.takeException(), isNull);
  await tester.tap(find.text('双语朗读'));
  await tester.pumpAndSettle();
  expect(find.text('开始朗读'), findsOneWidget);
  await tester.tap(find.byType(BackButton).last);
  await tester.pumpAndSettle();
  await _verifyWholeBookDialog(tester, fixture, prompts);
  await tester.tap(find.text('关闭'));
  await tester.pumpAndSettle();
  await _openTranslationTasks(tester, fixture);
  expect(find.textContaining('已完成'), findsNWidgets(2));
  expect(find.text('整书翻译'), findsOneWidget);
  await fixture.finish(tester);
}

Future<void> _adoptedTranslationRoute(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  var calls = 0;
  var available = true;
  final provider = FakeBookAssistantProvider((prompt, token) async {
    calls++;
    token.check();
    if (!available) throw StateError('fixture provider offline');
    return '译文 ${prompt.quote}';
  });
  await tester.runAsync(
    () => fixture.initialize(assistant: BookReadingAssistant(provider)),
  );
  addTearDown(() => fixture.finish(tester));
  final (book, chapter) = (await tester.runAsync(() => _saveNovel(fixture)))!;
  await _mountNovel(tester, fixture, book, chapter);
  await _openTranslationItem(tester, '翻译本章');
  await tester.tap(find.text('开始翻译'));
  await fixture.waitFor(
    tester,
    () => find.text('采用本章译文').hitTestable().evaluate().isNotEmpty,
  );
  expect(calls, 3);
  await tester.tap(find.text('采用本章译文'));
  await fixture.waitFor(
    tester,
    () => find.text('已采用本章译文').evaluate().isNotEmpty,
  );
  expect(calls, 3);
  final store = fixture.services.books.store;
  await tester.runAsync(
    () => store.db.write('DELETE FROM app_meta WHERE key GLOB ?', [
      'books_assistant:${book.id}:*',
    ]),
  );
  available = false;
  await tester.tap(find.text('关闭'));
  await tester.pumpAndSettle();
  await tester.pumpWidget(const SizedBox.shrink());
  await _mountNovel(tester, fixture, book, chapter);
  await _openTranslationItem(tester, '已采用译文');
  final text = find.text('译文 A $_quote').hitTestable();
  await fixture.waitFor(tester, () => text.evaluate().isNotEmpty);
  expect(find.text('A $_quote'), findsOneWidget);
  await tester.tap(find.text('仅译文'));
  await tester.pumpAndSettle();
  expect(text, findsOneWidget);
  expect(find.text('A $_quote'), findsNothing);
  await _verifyAdoptedSpeech(tester);
  await tester.tap(find.text('校对译文').hitTestable());
  await tester.pumpAndSettle();
  final editor = find.byType(TextField).hitTestable();
  await tester.enterText(editor, '此修订还未保存。');
  await tester.runAsync(
    () => fixture.services.books.readingCleanup.save([
      const ReadingCleanupRule(text: 'tail', replacement: '显示已变'),
    ]),
  );
  await fixture.waitFor(
    tester,
    () => find.text('当前规则限制访问').evaluate().isNotEmpty,
  );
  expect(text, findsNothing);
  expect(editor, findsNothing);
  expect(find.text('保存修订').hitTestable(), findsNothing);
  await tester.tap(find.text('关闭').hitTestable().last);
  await fixture.waitFor(
    tester,
    () => find.widgetWithText(AlertDialog, '校对译文').evaluate().isEmpty,
  );
  final viewer = find.widgetWithText(AlertDialog, '已采用译文');
  final closeViewer = find
      .descendant(of: viewer, matching: find.text('关闭'))
      .hitTestable();
  await fixture.waitFor(tester, () => closeViewer.evaluate().length == 1);
  await tester.tap(closeViewer);
  await fixture.waitFor(
    tester,
    () =>
        tester
            .widgetList<ReaderViewport>(find.byType(ReaderViewport))
            .any((view) => view.text.contains('显示已变')) &&
        viewer.evaluate().isEmpty,
  );
  await _openTranslationItem(tester, '已采用译文');
  await fixture.waitFor(
    tester,
    () => find.text('有旧正文译文，但原文在当前阅读规则下暂不可对照').evaluate().isNotEmpty,
  );
  expect(viewer, findsNothing);
  expect(text, findsNothing);
  expect(calls, 3);
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.runAsync(() => _verifyAdoptedTranslationMigrates(store, book));
}

Future<void> _verifyAdoptedSpeech(WidgetTester tester) async {
  await tester.tap(find.text('双语朗读'));
  await tester.pumpAndSettle();
  final page = find.byType(ReaderViewport).last;
  expect(
    tester.widget<ReaderViewport>(page).text,
    '译文 序章\n\n译文 A $_quote\n\n译文 B $_quote tail',
  );
  await tester.tap(find.text('原译按段交替'));
  await tester.pumpAndSettle();
  expect(
    tester.widget<ReaderViewport>(page).text,
    '序章\n\n译文 序章\n\nA $_quote\n\n译文 A $_quote\n\nB $_quote tail\n\n译文 B $_quote tail',
  );
  await tester.tap(find.byType(BackButton).last);
  await tester.pumpAndSettle();
}

Future<void> _verifyAdoptedTranslationMigrates(
  BookStore store,
  Book book,
) async {
  final rows = await store.db.rows(
    'SELECT key FROM app_meta WHERE key GLOB ?',
    ['books_variants:${book.id}:translations:*'],
  );
  final key = rows.single['key'] as String;
  final adopted = await store.read(key);
  expect(adopted, isNotNull);
  await store.vault.create('test-vault-124');
  await store.moveToVault(book);
  expect(await store.read(key), isNull);
  expect(await store.vault.read(key), adopted);
  store.vault.lock();
  expect(await store.readBookValue(book, key), isNull);
}

Future<void> _openTranslationItem(WidgetTester tester, String label) async {
  if (find.byTooltip('标注与笔记').hitTestable().evaluate().isEmpty) {
    await tester.tap(find.byTooltip('阅读菜单'));
    await tester.pumpAndSettle();
  }
  await tester.tap(find.byTooltip('标注与笔记'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(label));
  await tester.pump();
}

Future<void> _configureTranslationUsage(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  await tester.tap(find.text('估算用量'));
  await fixture.waitFor(
    tester,
    () => find.textContaining('全量估算 3 次').evaluate().isNotEmpty,
  );
  final limits = find.text('调整用量上限').hitTestable();
  await fixture.waitFor(tester, () => limits.evaluate().isNotEmpty);
  await tester.tap(limits);
  await tester.pumpAndSettle();
  final fields = find.descendant(
    of: find.widgetWithText(AlertDialog, '每日用量上限'),
    matching: find.byType(TextField),
  );
  await tester.enterText(fields.at(0), '5');
  await tester.enterText(fields.at(1), '500');
  await tester.pump();
  await tester.tap(find.text('保存上限'));
  await fixture.waitFor(
    tester,
    () => find.textContaining('今日用量（UTC） 0/5 次').evaluate().isNotEmpty,
  );
}

Future<void> _glossaryReaderRoute(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  final prompts = <BookAssistantPrompt>[];
  final provider = FakeBookAssistantProvider((prompt, token) async {
    token.check();
    prompts.add(prompt);
    final term = prompt.glossary.singleOrNull?.translation;
    return term == null ? '译文 ${prompt.quote}' : '$term ${prompt.quote}';
  });
  await tester.runAsync(
    () => fixture.initialize(assistant: BookReadingAssistant(provider)),
  );
  addTearDown(() => fixture.finish(tester));
  final (book, chapter) = (await tester.runAsync(() => _saveNovel(fixture)))!;
  await _mountNovel(tester, fixture, book, chapter);
  await _openReaderTools(tester, fixture, '本书术语表');
  await tester.tap(find.text('添加术语'));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField).at(0), _quote);
  await tester.enterText(find.byType(TextField).at(1), '英语');
  await tester.enterText(find.byType(TextField).at(2), '孪星');
  await tester.tap(find.text('保存术语'));
  await fixture.waitFor(
    tester,
    () => find.text('英语 · 孪星').evaluate().isNotEmpty,
  );
  await tester.tap(find.byTooltip('锁定术语'));
  await fixture.waitFor(
    tester,
    () => find.byTooltip('解除锁定').evaluate().isNotEmpty,
  );
  await _closeGlossaryDialog(tester);

  await _openReaderTools(tester, fixture, '翻译本章');
  await tester.enterText(find.byType(TextField), '英语');
  await _completeGlossaryTranslation(tester, fixture);
  expect(prompts, hasLength(3));
  expect(prompts.where((prompt) => prompt.glossary.isNotEmpty), hasLength(2));
  expect(prompts.last.glossary.single, (source: _quote, translation: '孪星'));
  await _closeGlossaryDialog(tester);

  await _openReaderTools(tester, fixture, '本书术语表');
  await tester.tap(find.byTooltip('解除锁定'));
  await fixture.waitFor(
    tester,
    () => find.byTooltip('锁定术语').evaluate().isNotEmpty,
  );
  await tester.tap(find.text(_quote));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField).at(2), '双生星');
  await tester.tap(find.text('保存术语'));
  await fixture.waitFor(
    tester,
    () => find.text('英语 · 双生星').evaluate().isNotEmpty,
  );
  await _closeGlossaryDialog(tester);

  await _openTranslationTasks(tester, fixture);
  await tester.tap(find.textContaining('已完成'));
  await fixture.waitFor(tester, () => find.text('开始翻译').evaluate().isNotEmpty);
  await _completeGlossaryTranslation(tester, fixture);
  expect(find.text('孪星 A $_quote'), findsOneWidget);
  expect(prompts, hasLength(3));
  await _closeGlossaryDialog(tester);
  await _openReaderTools(tester, fixture, '翻译本章');
  await tester.enterText(find.byType(TextField), '英语');
  await _completeGlossaryTranslation(tester, fixture);
  expect(prompts, hasLength(5));
  expect(prompts.last.glossary.single, (source: _quote, translation: '双生星'));
  expect(find.text('双生星 A $_quote'), findsOneWidget);
  expect(tester.takeException(), isNull);
  await fixture.finish(tester);
}

Future<void> _chapterSummaryRoute(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  final prompts = <BookAssistantPrompt>[];
  final provider = FakeBookAssistantProvider((prompt, token) async {
    token.check();
    prompts.add(prompt);
    return '摘要 ${prompt.quote}';
  });
  await tester.runAsync(
    () => fixture.initialize(assistant: BookReadingAssistant(provider)),
  );
  addTearDown(() => fixture.finish(tester));
  final (book, chapter) = (await tester.runAsync(() => _saveNovel(fixture)))!;
  await _mountNovel(tester, fixture, book, chapter);
  await _openReaderTools(tester, fixture, '本章摘要');
  expect(prompts, isEmpty);
  expect(find.text('0 / 2 段'), findsOneWidget);
  await tester.tap(find.text('开始总结'));
  await fixture.waitFor(
    tester,
    () => find.text('2 / 2 段').evaluate().isNotEmpty,
  );
  expect(
    prompts.map((prompt) => prompt.purpose),
    List.filled(2, BookAssistantPurpose.summary),
  );
  expect(prompts.map((prompt) => prompt.quote), [
    'A $_quote',
    'B $_quote tail',
  ]);
  final citations = find.text('查看原文出处').hitTestable();
  expect(citations, findsNWidgets(2));
  await tester.tap(citations.last);
  final viewport = find.byType(ReaderViewport);
  await fixture.waitFor(
    tester,
    () => tester.widget<ReaderViewport>(viewport).highlight != null,
  );
  final reader = tester.widget<ReaderViewport>(viewport);
  final start = reader.text.indexOf('B $_quote tail');
  expect(
    reader.highlight,
    TextRange(start: start, end: start + 'B $_quote tail'.length),
  );

  await _openReaderTools(tester, fixture, '本章摘要');
  await tester.tap(find.text('开始总结'));
  await fixture.waitFor(
    tester,
    () => find.text('2 / 2 段').evaluate().isNotEmpty,
  );
  expect(prompts, hasLength(2));
  expect(tester.takeException(), isNull);
  await fixture.finish(tester);
}

Future<void> _creativeDirectionRoute(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  final prompts = <BookAssistantPrompt>[];
  const generated = '指路人把信交给了第二个人🙂';
  const direction = '让信落到第二个人手里';
  final provider = FakeBookAssistantProvider((prompt, token) async {
    token.check();
    prompts.add(prompt);
    return generated;
  });
  await tester.runAsync(
    () => fixture.initialize(assistant: BookReadingAssistant(provider)),
  );
  addTearDown(() => fixture.finish(tester));
  final (book, chapter) = (await tester.runAsync(() => _saveNovel(fixture)))!;
  await _mountNovel(tester, fixture, book, chapter);
  final body = tester.widget<ReaderViewport>(find.byType(ReaderViewport)).text;
  final start = body.lastIndexOf(_quote);
  await _openSelection(tester, body, start, start + _quote.length);
  await fixture.waitFor(tester, () => find.text('创意改写').evaluate().isNotEmpty);
  await tester.tap(find.text('创意改写'));
  final generate = find.text('按方向试写');
  await fixture.waitFor(tester, () => generate.evaluate().isNotEmpty);
  await tester.pumpAndSettle();
  await tester.tap(generate);
  await tester.pumpAndSettle();
  await tester.tap(find.text('取消'));
  await tester.pumpAndSettle();
  expect(prompts, isEmpty);
  final store = fixture.services.books.store;
  final storageKey = BookCreativeDrafts.storageKey(book);
  expect(
    await tester.runAsync(() => store.readBookValue(book, storageKey)),
    isNull,
  );

  await tester.tap(generate);
  await tester.pumpAndSettle();
  await tester.enterText(
    find.widgetWithText(TextField, '希望在选区里改写什么'),
    direction,
  );
  await tester.pump();
  await tester.tap(find.text('开始试写'));
  await fixture.waitFor(
    tester,
    () => find.text('试写已生成，可编辑后保存或采用').evaluate().isNotEmpty,
  );
  expect(prompts.single.purpose, BookAssistantPurpose.creative);
  expect(prompts.single.template, 'selection-rewrite-v1');
  expect(prompts.single.input, direction);
  expect(prompts.single.quote, _quote);
  expect(
    tester
        .widget<TextField>(find.widgetWithText(TextField, '本机试写'))
        .controller!
        .text,
    generated,
  );
  expect(
    await tester.runAsync(() => store.readBookValue(book, storageKey)),
    isNull,
  );
  await tester.tap(find.text('保存草稿'));
  await fixture.waitFor(tester, () => find.text('草稿已保存').evaluate().isNotEmpty);
  final draft = await tester.runAsync(
    () => store.readBookValue(book, storageKey),
  );
  expect(draft.toString(), contains(generated));
  expect(
    (await tester.runAsync(() => store.provenText(book, chapter)))!.body,
    _body,
  );
  expect(tester.takeException(), isNull);
  await fixture.finish(tester);
}

Future<void> _bookOverviewRoute(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  final requests = <BookAssistantPrompt>[];
  final provider = FakeBookAssistantProvider((prompt, token) async {
    token.check();
    requests.add(prompt);
    return '摘要 ${prompt.quote}';
  });
  await tester.runAsync(
    () => fixture.initialize(assistant: BookReadingAssistant(provider)),
  );
  addTearDown(() => fixture.finish(tester));
  final (book, first) = (await tester.runAsync(() => _saveNovel(fixture)))!;
  final second = BookChapter('第二章', book.uri.replace(path: '/summary-second'));
  final missing = BookChapter(
    '第三章',
    book.uri.replace(path: '/summary-missing'),
  );
  final catalog = [first, second, missing];
  await tester.runAsync(
    () => _saveExtraChapter(fixture, book, catalog, second),
  );
  await _mountNovel(tester, fixture, book, first, catalog: catalog);
  await _openReaderTools(tester, fixture, '整书提要');
  expect(find.text('1 / 1 章可处理'), findsOneWidget);
  expect(requests, isEmpty);
  await tester.tap(find.text('整本书'));
  await tester.pumpAndSettle();
  expect(find.text('2 / 3 章可处理'), findsOneWidget);
  await tester.tap(find.text('总结可处理章节'));
  await fixture.waitFor(
    tester,
    () => find.text('已完成 2 / 2 章').evaluate().isNotEmpty,
  );
  expect(requests.map((prompt) => prompt.quote), [
    'A $_quote',
    'B $_quote tail',
    '第二章正文。',
  ]);
  await _tapSummaryControl(tester, find.text('查看本章 1 段摘要'));
  await fixture.waitFor(
    tester,
    () => find.text('1 / 1 段').evaluate().isNotEmpty,
  );
  expect(
    find.byWidgetPredicate(
      (widget) => widget is SelectableText && widget.data == '摘要 第二章正文。',
    ),
    findsOneWidget,
  );
  expect(requests, hasLength(3));
  expect(tester.takeException(), isNull);
  await fixture.finish(tester);
}

Future<void> _openReaderTools(
  WidgetTester tester,
  MobileAppFixture fixture,
  String action,
) async {
  final notes = find.byTooltip('标注与笔记').hitTestable();
  if (notes.evaluate().isEmpty) await tester.tap(find.byTooltip('阅读菜单'));
  await fixture.waitFor(tester, () => notes.evaluate().isNotEmpty);
  await tester.tap(notes);
  await tester.pumpAndSettle();
  await tester.tap(find.text(action));
  await fixture.waitFor(
    tester,
    () => find.byType(AlertDialog).evaluate().isNotEmpty,
  );
  await tester.pumpAndSettle();
}

Future<void> _closeGlossaryDialog(WidgetTester tester) async {
  await tester.tap(find.text('关闭'));
  await tester.pumpAndSettle();
}

Future<void> _completeGlossaryTranslation(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  await tester.pump();
  await tester.tap(find.text('开始翻译'));
  await fixture.waitFor(
    tester,
    () => find.text('本章翻译完成').evaluate().isNotEmpty,
  );
}

Future<void> _openTranslationTasks(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  if (find.byTooltip('标注与笔记').evaluate().isEmpty) {
    await tester.tap(find.byTooltip('阅读菜单'));
    await tester.pumpAndSettle();
  }
  await tester.tap(find.byTooltip('标注与笔记'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('翻译任务'));
  await fixture.waitFor(
    tester,
    () => find.widgetWithText(AlertDialog, '翻译任务').evaluate().isNotEmpty,
  );
}

Future<void> _saveExtraChapter(
  MobileAppFixture fixture,
  Book book,
  List<BookChapter> catalog,
  BookChapter chapter,
) async {
  final books = fixture.services.books;
  await books.store.saveBook(book, chapters: catalog, favorite: true);
  final proof = await books.downloadGuard.capture(book, chapter, book, chapter);
  await books.store.saveProvenText(
    book,
    chapter,
    '第二章正文。',
    proof,
    () => books.downloadGuard.validate(proof),
  );
}

Future<void> _verifyWholeBookDialog(
  WidgetTester tester,
  MobileAppFixture fixture,
  List<BookAssistantPrompt> prompts,
) async {
  await tester.tap(find.text('关闭'));
  await tester.pumpAndSettle();
  if (find.byTooltip('标注与笔记').evaluate().isEmpty) {
    await tester.tap(find.byTooltip('阅读菜单'));
    await tester.pumpAndSettle();
  }
  await tester.tap(find.byTooltip('标注与笔记'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('翻译整书'));
  await tester.pumpAndSettle();
  expect(find.text('整书翻译'), findsOneWidget);
  await tester.enterText(find.byType(TextField), '英语');
  await tester.pump();
  await tester.tap(find.text('开始翻译'));
  await fixture.waitFor(
    tester,
    () => find.text('整书翻译完成').evaluate().isNotEmpty,
  );
  expect(find.text('第 2 / 2 章'), findsOneWidget);
  expect(find.text('译文 第二章正文。'), findsOneWidget);
  expect(prompts, hasLength(5));
  expect(prompts.last.quote, '第二章正文。');
}

Future<void> _verifySelection(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  final prompts = <BookAssistantPrompt>[];
  final provider = FakeBookAssistantProvider((prompt, token) async {
    token.check();
    prompts.add(prompt);
    return switch (prompt.purpose) {
      BookAssistantPurpose.translation => '双生😊',
      BookAssistantPurpose.question => '此处写的是第二处双生。',
      BookAssistantPurpose.terminology => '双生是本段术语。',
      BookAssistantPurpose.summary => '这段再次提到双生。',
      BookAssistantPurpose.creative => '本机试写😊',
      BookAssistantPurpose.creativeDirections ||
      BookAssistantPurpose.stageOutline ||
      BookAssistantPurpose.storyFacts => throw StateError(
        'Unexpected directions request',
      ),
    };
  });
  await tester.runAsync(
    () => fixture.initialize(assistant: BookReadingAssistant(provider)),
  );
  addTearDown(() => fixture.finish(tester));
  final books = fixture.services.books;
  final (book, chapter) = (await tester.runAsync(() => _saveNovel(fixture)))!;
  await _mountNovel(tester, fixture, book, chapter);
  final reader = find.byType(ReaderViewport);
  final viewport = tester.widget<ReaderViewport>(reader);
  expect(viewport.onReadSelection, isNotNull);
  final text = viewport.text;
  expect(text, '序章\n\nA $_quote\n\nB $_quote tail');
  final start = text.lastIndexOf(_quote);
  final end = start + _quote.length;
  await _openSelection(tester, text, start, end);
  await fixture.waitFor(tester, () => find.text('定位原文').evaluate().isNotEmpty);
  expect(
    tester.widget<SelectableText>(find.byType(SelectableText)).data,
    _quote,
  );
  await tester.tap(find.text('定位原文'));
  await fixture.waitFor(
    tester,
    () => tester.widget<ReaderViewport>(reader).highlight != null,
  );
  expect(
    tester.widget<ReaderViewport>(reader).highlight,
    TextRange(start: start, end: end),
  );

  await _verifyAssistant(tester, fixture, prompts, text, start, end);
  await _verifyBranch(tester, fixture, text, start, end);
  await _openSelection(tester, text, start, end);
  await fixture.waitFor(tester, () => find.text('定位原文').evaluate().isNotEmpty);
  await tester.runAsync(
    () => books.readingCleanup.save([const ReadingCleanupRule(text: 'tail')]),
  );
  await fixture.waitFor(tester, () => find.text('定位原文').evaluate().isEmpty);
  expect(tester.takeException(), isNull);
  final saved = await tester.runAsync(
    () => books.store.provenText(book, chapter),
  );
  expect(saved?.body, _body);
  await fixture.finish(tester);
}

Future<void> _mountNovel(
  WidgetTester tester,
  MobileAppFixture fixture,
  Book book,
  BookChapter chapter, {
  List<BookChapter>? catalog,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: BookReaderPage(
        repository: fixture.services.books,
        book: book,
        chapters: catalog ?? [chapter],
        initial: chapter,
      ),
    ),
  );
  await fixture.waitFor(
    tester,
    () => find.byType(ReaderViewport).evaluate().isNotEmpty,
  );
}

const _quote = 'Twin😊';
const _body = '序章\n\n\nA $_quote\n\nB $_quote tail';

Future<(Book, BookChapter)> _saveNovel(MobileAppFixture fixture) async {
  final books = fixture.services.books;
  final source = bookFixtureSource('selection.example');
  final book = Book(
    source.id,
    BookKind.text,
    '选区定位样书',
    '测试作者',
    source.endpoint.resolve('/book'),
  );
  final chapter = BookChapter('序章', source.endpoint.resolve('/chapter'));
  await books.importSources([source]);
  await books.saveSource(source, {'enabled': true});
  await books.store.saveBook(book, chapters: [chapter], favorite: true);
  await books.store.write(
    'books_reader_preferences',
    const ReaderPreferences(
      mode: ReaderTurnMode.scroll,
      justify: false,
    ).toJson(),
  );
  final evidence = await books.downloadGuard.capture(
    book,
    chapter,
    book,
    chapter,
  );
  final lease = books.downloadGuard.lease();
  await books.store.saveProvenText(
    book,
    chapter,
    _body,
    evidence,
    () => books.downloadGuard.validate(evidence, expected: lease),
  );
  return (book, chapter);
}

Future<void> _verifyAssistant(
  WidgetTester tester,
  MobileAppFixture fixture,
  List<BookAssistantPrompt> prompts,
  String text,
  int start,
  int end,
) async {
  final reader = find.byType(ReaderViewport);
  await _openSelection(tester, text, start, end);
  await fixture.waitFor(tester, () => find.text('阅读助手').evaluate().isNotEmpty);
  await tester.tap(find.text('阅读助手'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('翻译选区'));
  await fixture.waitFor(tester, () => find.text('双生😊').evaluate().isNotEmpty);
  expect(prompts.single.quote, text.substring(start, end));
  await tester.tap(find.text('问答'));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField), '这处提到什么？');
  await tester.tap(find.text('提交问题'));
  await fixture.waitFor(
    tester,
    () => find.text('查看原文出处').evaluate().isNotEmpty,
  );
  expect(prompts, hasLength(2));
  await tester.tap(find.text('术语'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('提取术语'));
  await fixture.waitFor(
    tester,
    () => find.text('双生是本段术语。').evaluate().isNotEmpty,
  );
  expect(prompts.last.template, 'selection-terms-v1');
  await tester.tap(find.text('总结'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('总结选区'));
  await fixture.waitFor(
    tester,
    () => find.text('这段再次提到双生。').evaluate().isNotEmpty,
  );
  expect(prompts.last.template, 'selection-summary-v1');
  await tester.tap(find.text('查看原文出处'));
  await tester.pumpAndSettle();
  expect(
    tester.widget<ReaderViewport>(reader).highlight,
    TextRange(start: start, end: end),
  );
}

Future<void> _openSelection(
  WidgetTester tester,
  String text,
  int start,
  int end, {
  String menuLabel = '阅读选区',
}) async {
  final target = find.text(text, findRichText: true);
  final paragraph = tester.renderObject<RenderParagraph>(target);
  final bounds = paragraph
      .getBoxesForSelection(TextSelection(baseOffset: start, extentOffset: end))
      .map((box) => box.toRect())
      .reduce((a, b) => a.expandToInclude(b));
  final from = paragraph.localToGlobal(
    Offset(bounds.left + .1, bounds.center.dy),
  );
  final to = paragraph.localToGlobal(
    Offset(bounds.right - .1, bounds.center.dy),
  );
  final drag = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
  await tester.pump(const Duration(milliseconds: 20));
  await drag.moveTo(Offset.lerp(from, to, .55)!);
  await tester.pump(const Duration(milliseconds: 20));
  await drag.moveTo(to);
  await tester.pump(const Duration(milliseconds: 20));
  await drag.up();
  await tester.pump();
  final selected = tester.allRenderObjects
      .whereType<ReadingMarkBox>()
      .map((box) => box.selected)
      .nonNulls
      .toSet();
  expect(selected, hasLength(1));
  expect(selected.single.startOffset, start);
  expect(selected.single.endOffset, end);
  final click = await tester.startGesture(
    Offset.lerp(from, to, .5)!,
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await click.up();
  await tester.pumpAndSettle();
  await tester.tap(find.text(menuLabel));
  await tester.pump();
}
