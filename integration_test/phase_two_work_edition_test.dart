import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show FrameTiming;

import 'package:crypto/crypto.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/app/media_library_hub.dart';
import 'package:zero_player/app/product_app.dart';
import 'package:zero_player/core/diagnostics/performance_counters.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/core/platform/protected_book_export.dart';
import 'package:zero_player/features/settings/application/model_service_catalog.dart';
import 'package:zero_player/features/settings/data/model_scene_bindings.dart';
import 'package:zero_player/features/settings/data/model_service_store.dart';
import 'package:zero_player/features/supervision/application/external_sharing_policy.dart';
import 'package:zero_player/features/books/application/book_chapter_variants.dart';
import 'package:zero_player/features/books/application/book_reading_assistant.dart';
import 'package:zero_player/features/books/application/book_reading_snapshot.dart';
import 'package:zero_player/features/books/application/book_work_reading.dart';
import 'package:zero_player/features/books/application/book_work_stage_tasks.dart';
import 'package:zero_player/features/books/data/aoaostar_book_catalog.dart';
import 'package:zero_player/features/books/data/book_reading_cleanup.dart';
import 'package:zero_player/features/books/data/book_creative_drafts.dart';
import 'package:zero_player/features/books/data/book_download_evidence.dart';
import 'package:zero_player/features/books/data/local_book_library.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_assistant.dart';
import 'package:zero_player/features/books/domain/book_prompt_template.dart';
import 'package:zero_player/features/books/application/book_prompt_templates.dart';
import 'package:zero_player/features/books/domain/book_original.dart';
import 'package:zero_player/features/books/domain/book_story_entry.dart';
import 'package:zero_player/features/books/domain/book_story_candidate.dart';
import 'package:zero_player/features/books/domain/book_work_archive.dart';
import 'package:zero_player/features/books/domain/reading_mark.dart';
import 'package:zero_player/features/books/presentation/book_detail_page.dart';
import 'package:zero_player/features/books/presentation/book_reader_page.dart';
import 'package:zero_player/features/books/presentation/books_page.dart';
import 'package:zero_player/features/books/presentation/reader_pagination.dart';
import 'package:zero_player/features/books/presentation/reader_style.dart';
import 'package:zero_player/features/books/presentation/book_rewrite_workflow.dart';
import 'package:zero_player/features/books/presentation/book_work_trial_dialog.dart';
import 'package:zero_player/features/books/domain/book_work_trial_direction.dart';
import 'package:zero_player/features/books/presentation/reading_mark_span.dart';

import '../test_support/book_archive_output_fixture.dart';
import '../test_support/book_fixture_source.dart';
import '../test_support/book_assistant_fixture.dart';
import '../test_support/book_story_search_fixture.dart';
import '../test_support/book_work_continuity_fixture.dart';
import '../test_support/book_work_deep_branch_fixture.dart';
import '../test_support/book_work_stage_fixture.dart';
import '../test_support/book_work_stage_history_fixture.dart';
import 'phase_two_android_publication_saf_test.dart'
    show registerAndroidPublicationSafTests;

part 'phase_two_local_txt_work_route.dart';
part 'phase_two_android_txt_saf_route.dart';
part 'phase_two_android_saf_revocation_route.dart';
part 'phase_two_android_saf_relaunch_route.dart';
part 'phase_two_work_adoption_route.dart';
part 'phase_two_work_guided_route.dart';
part 'phase_two_original_work_trial.dart';
part 'phase_two_work_continuity_route.dart';
part 'phase_two_work_navigation_performance.dart';
part 'phase_two_work_story_search_route.dart';
part 'phase_two_work_story_candidates_route.dart';
part 'phase_two_work_stage_route.dart';
part 'phase_two_work_stage_tasks_route.dart';
part 'phase_two_work_trial_route.dart';
part 'phase_two_ai_workbench_route.dart';
part 'phase_two_ai_cross_chapter_route.dart';
part 'phase_two_ai_question_search_route.dart';
part 'phase_two_ai_branch_question_search_route.dart';
part 'phase_two_ai_writing_route.dart';
part 'phase_two_ai_long_writing_route.dart';
part 'phase_two_ai_outline_route.dart';

const _replacement = '第一版改写😊。';
const _modelTranslation = '离线译文 合成正文 2。';
const _proofreadTranslation = '校对后的第二章。🙂';
const _markQuote = '重复😊';
const _lastLine = '书尾$_markQuote。';
final _archiveOriginal = [
  '开头$_markQuote。',
  ...List.filled(900, '这里是用于翻页的合成正文。'),
  _lastLine,
].join('\n\n');

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  if (Platform.isWindows) {
    // Keep host accessibility subscriptions from changing the test handle count.
    setUpAll(
      () => binding.platformDispatcher.semanticsEnabledTestValue = false,
    );
    tearDownAll(binding.platformDispatcher.clearSemanticsEnabledTestValue);
  }
  if (const bool.fromEnvironment('PHASE_TWO_STORY_EVIDENCE_ONLY')) {
    _registerStoryEvidenceTests();
    return;
  }
  if (Platform.isAndroid &&
      const bool.fromEnvironment('ZERO_PLAYER_ANDROID_SAF_RELAUNCH_TEST')) {
    testWidgets(
      'Android restarts without abandoned book staging and preserves committed originals',
      _androidSafRelaunch,
      timeout: const Timeout(Duration(minutes: 5)),
    );
    return;
  }
  const androidRevocation = bool.fromEnvironment(
    'ZERO_PLAYER_ANDROID_SAF_REVOCATION_TEST',
  );
  if (Platform.isAndroid && androidRevocation) {
    testWidgets(
      'DocumentsUI and an active provider obey shelf and vault revocation',
      _androidSafRevocation,
      timeout: const Timeout(Duration(minutes: 8)),
    );
    return;
  }
  const androidTxt = bool.fromEnvironment('ZERO_PLAYER_ANDROID_TXT_SAF_TEST');
  if (Platform.isAndroid && androidTxt) {
    testWidgets(
      'DocumentsUI imports, exports and restores an offline TXT edition',
      _androidTxtRoundTrip,
      timeout: const Timeout(Duration(minutes: 10)),
    );
    registerAndroidPublicationSafTests(run: true);
    return;
  }
  testWidgets(
    'work edition trial dispatches only the reviewed range and keeps the draft offline',
    _reviewWorkTrial,
    timeout: const Timeout(Duration(minutes: 3)),
  );
  testWidgets(
    'a live work draft compares, adopts and forks its selected historical text',
    _acceptLiveWorkDraft,
    timeout: const Timeout(Duration(minutes: 3)),
  );
  testWidgets(
    'guided work trial previews and confirms each request before adopting the chosen direction',
    _guidedWorkTrial,
    timeout: const Timeout(Duration(minutes: 3)),
  );
  testWidgets(
    'original reading previews and adopts the first work branch only after confirmation',
    _originalWorkTrial,
    timeout: const Timeout(Duration(minutes: 3)),
  );
  _registerScopedWorkStoryTests();
  testWidgets(
    'reader story candidates use separate consent and save only selected cited facts',
    _workStoryCandidatesRoute,
    timeout: const Timeout(Duration(minutes: 4)),
  );
  testWidgets(
    'stage outline runs independent chapters, resumes approved dependencies and adopts together',
    _workStageRoute,
    timeout: const Timeout(Duration(minutes: 5)),
  );
  testWidgets(
    'downloads task resumes disk progress and reviews a changed branch before forking',
    _workStageTasksRoute,
    timeout: const Timeout(Duration(minutes: 6)),
  );
  testWidgets(
    'a rolled back edition saves an outline and reads offline',
    _readEdition,
  );
  testWidgets(
    'an offline recovered history opens an exact mark and exports the edition',
    _exportRecoveredHistory,
    skip: !Platform.isWindows,
  );
  testWidgets(
    'a recovered work opens the proofread translation and its prior version offline',
    _readRecoveredTranslation,
  );
  testWidgets(
    'the TXT reader adopts a branch and restores both the edition and original',
    _localTxtWorkRoundTrip,
    skip: !Platform.isWindows,
  );
}

Future<void> _readRecoveredTranslation(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('zero-adopted-edition-');
  var calls = 0;
  final source = AppServices.scoped(
    await Directory('${root.path}/source').create(),
    AppDatabase.memory(),
    bookReadingAssistant: BookReadingAssistant(
      FakeBookAssistantProvider((prompt, token) async {
        token.check();
        calls++;
        return '离线译文 ${prompt.quote}';
      }),
    ),
  );
  AppServices? destination;
  final counters = PerformanceCounters.enabled;
  try {
    PerformanceCounters.enabled = true;
    final started = PerformanceCounters.snapshot()['network.started'] ?? 0;
    final (book, chapters) = await _seedBook(source);
    await tester.pumpWidget(
      MaterialApp(
        home: BookReaderPage(
          repository: source.books,
          book: book,
          chapters: chapters,
          initial: chapters.last,
        ),
      ),
    );
    await _until(
      tester,
      () => _viewport(tester)?.text.contains('合成正文 2。') ?? false,
    );
    await _translateForRecovery(tester, () => calls);
    expect(calls, 1);
    await _proofreadEditionTranslation(tester);
    expect(calls, 1);
    final token = CancellationToken();
    final variants = BookChapterVariants(source.books, book, chapters.first);
    final branch = (await variants.workBranches(token)).single;
    final archive = File('${root.path}/translation.zpwork');
    await _saveWorkAt(
      archive,
      (output) => variants.backupWorkBranch(
        branch,
        token,
        visible: () => true,
        output: output,
      ),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await source.close();
    final recovered = destination = AppServices.scoped(
      await Directory('${root.path}/destination').create(),
      AppDatabase.memory(),
    );
    await recovered.settings.load();
    await recovered.supervision.load();
    expect(
      recovered.books.readingAssistant?.supports(
        BookAssistantPurpose.translation,
      ),
      isNot(true),
    );
    final library = recovered.books.localBooks;
    final preview = await library.previewArchive(archive, token);
    expect(preview.work.translations.single.chapter, chapters.last.id);
    expect(preview.work.translations.single.hasRevisions, isTrue);
    expect(preview.work.translations.single.hasOrigins, isTrue);
    final restored = await library.restoreArchive(preview, token);
    await _verifyAdoptedTranslationVersions(tester, recovered, restored);
    final copy = File('${root.path}/repacked.zpwork');
    await _saveWorkAt(
      copy,
      (output) => library.backupRecoveredArchive(
        restored,
        token,
        visible: () => true,
        output: output,
      ),
    );
    final repacked = await library.previewArchive(copy, token);
    expect(repacked.work.translations, preview.work.translations);
    expect(calls, 1);
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, started);
  } finally {
    PerformanceCounters.enabled = counters;
    await tester.pumpWidget(const SizedBox.shrink());
    await source.close();
    await destination?.close();
    await root.delete(recursive: true);
  }
}

Future<void> _translateForRecovery(
  WidgetTester tester,
  int Function() callCount,
) async {
  const platform = MethodChannel('zero_player/platform');
  final metered =
      Platform.isAndroid &&
      await platform.invokeMethod<bool>('isMetered') == true;
  await _chooseReadingTool(tester, '翻译本章');
  await _startFixtureTranslation(tester);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  if (metered) {
    await _until(
      tester,
      () => find.textContaining('当前为计费网络，章节翻译已暂停').evaluate().isNotEmpty,
      failure: () => _visibleTxtLabels(tester),
    );
    expect(callCount(), 0);
    debugPrintSynchronously('ZP_STORY_RECOVERY_METERED_BLOCKED');
    messenger.setMockMethodCallHandler(platform, (call) async {
      if (call.method == 'isMetered') return false;
      final response = await messenger.delegate.send(
        platform.name,
        platform.codec.encodeMethodCall(call),
      );
      if (response == null) throw MissingPluginException();
      return platform.codec.decodeEnvelope(response);
    });
  }
  try {
    if (metered) await _startFixtureTranslation(tester);
    await _tap(tester, find.text('采用本章译文'));
    await _until(tester, () => find.text('已采用本章译文').evaluate().isNotEmpty);
  } finally {
    if (metered) messenger.setMockMethodCallHandler(platform, null);
  }
}

Future<void> _startFixtureTranslation(WidgetTester tester) async {
  final button = find.widgetWithText(FilledButton, '开始翻译').hitTestable();
  await _until(
    tester,
    () =>
        button.evaluate().length == 1 &&
        tester.widget<FilledButton>(button).onPressed != null,
    failure: () => _visibleTxtLabels(tester),
  );
  await _tap(tester, button);
}

Future<void> _proofreadEditionTranslation(WidgetTester tester) async {
  await _tap(tester, find.text('关闭'));
  await _chooseReadingTool(tester, '已采用译文');
  await _tap(tester, find.text('校对译文'));
  final input = find.byType(TextField).hitTestable();
  expect(find.text('合成正文 2。').hitTestable(), findsOneWidget);
  await tester.enterText(input, '取消的译文。');
  await _tap(tester, find.text('取消'));
  expect(find.text(_modelTranslation), findsOneWidget);
  await _tap(tester, find.text('修订记录'));
  await _until(
    tester,
    () => find.widgetWithText(ListTile, '修订 1').evaluate().isNotEmpty,
  );
  expect(find.widgetWithText(ListTile, '修订 2'), findsNothing);
  await _tap(tester, find.text('关闭').hitTestable());

  await _tap(tester, find.text('校对译文'));
  await tester.enterText(input, _proofreadTranslation);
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
        find.text('已保存修订 2').evaluate().isNotEmpty &&
        find.byType(TextField).evaluate().isEmpty,
    failure: () => tester
        .widgetList<Text>(find.byType(Text))
        .map((item) => item.data)
        .nonNulls
        .join(' · '),
  );
  expect(
    find.widgetWithText(SelectableText, _proofreadTranslation),
    findsOneWidget,
  );
  await _tap(tester, find.text('原文'));
  expect(find.text(_proofreadTranslation), findsNothing);
  expect(find.text('合成正文 2。'), findsOneWidget);
  await _tap(tester, find.text('仅译文'));
  expect(find.text(_proofreadTranslation), findsOneWidget);
  expect(find.text('合成正文 2。'), findsNothing);
  await _tap(tester, find.text('关闭'));
}

Future<void> _verifyAdoptedTranslationVersions(
  WidgetTester tester,
  AppServices services,
  Book book,
) async {
  for (final version in [1, 2, 0]) {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      MaterialApp(
        home: BookDetailPage(services: services, initial: book),
      ),
    );
    if (version == 0) {
      await _tap(tester, find.widgetWithText(FilledButton, '开始阅读'));
    } else {
      await _tap(tester, find.text('阅读分支'));
      if (version == 1) {
        await _tap(tester, find.widgetWithText(SimpleDialogOption, '版本 1'));
        await _tap(tester, find.widgetWithText(FilledButton, '阅读此版本'));
      } else {
        await _tap(tester, find.widgetWithText(FilledButton, '阅读此分支'));
      }
    }
    final first = version == 0 ? '合成正文 1。' : _replacement;
    await _until(
      tester,
      () => _viewport(tester)?.text.contains(first) ?? false,
    );
    await _tap(tester, find.byTooltip('阅读菜单'));
    await _tap(tester, find.byTooltip('下一章'));
    final requested = version == 2 ? '回退前的第二章改写。' : '合成正文 2。';
    await _until(
      tester,
      () => _viewport(tester)?.text.contains(requested) ?? false,
    );
    await _chooseReadingTool(tester, '已采用译文');
    final result = version == 2 ? '当前正文版本还没有已采用的译文' : _proofreadTranslation;
    await _until(tester, () => find.text(result).evaluate().isNotEmpty);
    if (version == 1) {
      await _tap(tester, find.text('修订记录'));
      await _tap(tester, find.widgetWithText(ListTile, '修订 1'));
      await _until(
        tester,
        () => find.text(_modelTranslation).evaluate().isNotEmpty,
      );
      expect(find.text(_proofreadTranslation), findsNothing);
      await _tap(tester, find.text('返回当前译文'));
      await _tap(tester, find.text('双语朗读'));
      await _until(tester, () => _viewport(tester)?.text == result);
      await _tap(tester, find.text('原译按段交替'));
      await _until(
        tester,
        () => _viewport(tester)?.text == '合成正文 2。\n\n$result',
      );
    }
  }
}

Future<void> _saveWorkAt(
  File file,
  Future<void> Function(ProtectedBookExport) save,
) {
  if (Platform.isAndroid) return withBookArchiveOutput(file, save);
  return save(
    ProtectedBookExport(
      chooseLocation: (_) async => file.path,
      temporaryDirectory: () async => file.parent,
    ),
  );
}

Future<void> _chooseReadingTool(WidgetTester tester, String label) async {
  if (find.byTooltip('标注与笔记').hitTestable().evaluate().isEmpty) {
    await _tap(tester, find.byTooltip('阅读菜单'));
  }
  await _tap(tester, find.byTooltip('标注与笔记'));
  await _tap(tester, find.text(label));
}

Future<void> _exportRecoveredHistory(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('zero-edition-export-');
  final services = AppServices.scoped(root, AppDatabase.memory());
  final counters = PerformanceCounters.enabled;
  final picker = FileSelectorPlatform.instance;
  try {
    PerformanceCounters.enabled = true;
    final started = PerformanceCounters.snapshot()['network.started'] ?? 0;
    final restored = await _restoreEditionFixture(tester, services, root);
    final target = File('${root.path}/edition.md');
    FileSelectorPlatform.instance = _EditionSaveLocation(target.path);
    await tester.pumpWidget(
      MaterialApp(
        home: BookDetailPage(services: services, initial: restored),
      ),
    );
    await _tap(tester, find.text('阅读分支'));
    await _tap(tester, find.widgetWithText(SimpleDialogOption, '版本 1'));
    await _tap(tester, find.widgetWithText(FilledButton, '阅读此版本'));
    await _until(
      tester,
      () => tester
          .widgetList<ReaderViewport>(find.byType(ReaderViewport))
          .any((view) => view.text.contains(_replacement)),
    );
    await tester.pumpAndSettle();
    await _tap(tester, find.byTooltip('阅读菜单'));
    await _readRecoveredBookmark(tester);
    await _tap(tester, find.byTooltip('标注与笔记'));
    await _tap(tester, find.text('另存选定版本'));
    await _tap(tester, find.text('Markdown (.md)'));
    await _until(tester, () => find.text('已保存 2 章').evaluate().isNotEmpty);
    expect(
      await target.readAsString(),
      '# 版本样书\n\n\n\n## 第 1 章\n\n$_replacement\n\n## 第 2 章\n\n$_archiveOriginal\n\n',
    );
    await _verifyRecoveredMark(tester, services);
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, started);
  } finally {
    FileSelectorPlatform.instance = picker;
    PerformanceCounters.enabled = counters;
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _readRecoveredBookmark(WidgetTester tester) async {
  await _tap(tester, find.byTooltip('标注与笔记'));
  await _tap(tester, find.text('书签与笔记'));
  await _tap(tester, find.text('原书库第一版的笔记'));
  await tester.pumpAndSettle();
  if (find.byTooltip('标注与笔记').hitTestable().evaluate().isEmpty) {
    await _tap(tester, find.byTooltip('阅读菜单'));
  }
}

Future<Book> _restoreEditionFixture(
  WidgetTester tester,
  AppServices services,
  Directory root,
) async {
  final (book, chapters) = await _seedBook(
    services,
    secondBody: _archiveOriginal,
  );
  await _markSourceEdition(tester, services, book, chapters);
  final variants = BookChapterVariants(services.books, book, chapters.first);
  final token = CancellationToken();
  final branch = (await variants.workBranches(token)).single;
  final first = (await variants.workHistory(branch.id, token)).last;
  final scope = liveWorkReadingScope(branch.id, first.id);
  final chapter = chapters.first;
  await services.books.store.saveReadingPosition(
    book,
    chapter,
    0,
    0,
    editionScope: scope,
  );
  await services.books.store.addAnnotation(book, {
    'id': 'original-library-bookmark',
    'chapter': chapter.id,
    'title': chapter.title,
    'position': 0.0,
    'offset': 0,
    'quote': '',
    'note': '原书库第一版的笔记',
  }, editionScope: scope);
  final archive = File('${root.path}/work.zpwork');
  await variants.backupWorkBranch(
    branch,
    token,
    visible: () => true,
    output: ProtectedBookExport(
      chooseLocation: (_) async => archive.path,
      temporaryDirectory: () async => root,
    ),
  );
  await services.books.blockSource(
    bookFixtureSource('edition-fixture.example'),
  );
  final library = services.books.localBooks;
  return library.restoreArchive(
    await library.previewArchive(archive, token),
    token,
  );
}

Future<void> _markSourceEdition(
  WidgetTester tester,
  AppServices services,
  Book book,
  List<BookChapter> chapters,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: BookReaderPage(
        repository: services.books,
        book: book,
        chapters: chapters,
        initial: chapters.first,
      ),
    ),
  );
  await _until(tester, () => find.byType(ReaderViewport).evaluate().isNotEmpty);
  await _tap(tester, find.byTooltip('阅读菜单'));
  await _tap(tester, find.byTooltip('标注与笔记'));
  await _tap(tester, find.text('本章版本'));
  await _tap(tester, find.text('全书分支'));
  await _tap(tester, find.widgetWithText(ListTile, '离线分支'));
  await _tap(tester, find.widgetWithText(ListTile, '版本 1'));
  await _tap(tester, find.widgetWithText(FilledButton, '阅读此版本'));
  await _until(
    tester,
    () => _viewport(tester)?.text.contains(_replacement) ?? false,
  );
  await _tap(tester, find.byTooltip('阅读菜单'));
  await _tap(tester, find.byTooltip('下一章'));
  await _until(
    tester,
    () => find
        .textContaining('开头$_markQuote。', findRichText: true)
        .hitTestable()
        .evaluate()
        .isNotEmpty,
  );
  await tester.pumpAndSettle();
  await tester.sendKeyEvent(LogicalKeyboardKey.end);
  await tester.pumpAndSettle();
  await _selectLastMark(tester, '添加标注');
  await _tap(tester, find.text('背景高亮'));
  await _tap(tester, find.byTooltip('蓝色'));
  await _tap(tester, find.text('关联书签'));
  await _tap(tester, find.text('保存标注'));
  await _until(tester, () => _viewport(tester)?.marks.length == 1);
  final view = _viewport(tester)!;
  final start = view.text.lastIndexOf(_markQuote);
  expect(view.marks.single.range, (
    start: start,
    end: start + _markQuote.length,
  ));
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}

Future<void> _verifyRecoveredMark(
  WidgetTester tester,
  AppServices services,
) async {
  await _openMarkList(tester);
  await _tap(tester, find.widgetWithText(ListTile, _markQuote));
  await _until(
    tester,
    () => _lastParagraph.hitTestable().evaluate().length == 1,
  );
  final view = _viewport(tester)!;
  final mark = view.marks.single;
  final selected = view.text.lastIndexOf(_markQuote);
  expect(mark.range, (start: selected, end: selected + _markQuote.length));
  expect(mark.style, ReadingMarkStyle.highlight);
  expect(mark.color, 3);
  expect(mark.bookmark, isTrue);
  await _selectLastMark(tester, '波浪线');
  await _until(tester, () {
    final marks = _viewport(tester)?.marks;
    return marks?.length == 1 && marks!.single.style == ReadingMarkStyle.wave;
  });
  expect(_viewport(tester)!.marks.single.identity, mark.identity);
  await services.books.readingCleanup.save([
    const ReadingCleanupRule(text: '开头', replacement: '起始'),
  ]);
  await _until(tester, () => _viewport(tester)?.text.contains('起始') ?? false);
  expect(_viewport(tester)!.marks, isEmpty);
  await _openMarkList(tester);
  await _tap(tester, find.widgetWithText(ListTile, _markQuote));
  await _until(tester, () => find.text('原文版本已变更，无法定位').evaluate().isNotEmpty);
}

Future<void> _openMarkList(WidgetTester tester) async {
  if (find.byTooltip('标注与笔记').hitTestable().evaluate().isEmpty) {
    await _tap(tester, find.byTooltip('阅读菜单'));
  }
  await _tap(tester, find.byTooltip('标注与笔记'));
  await _tap(tester, find.text('标注与关联书签'));
}

ReaderViewport? _viewport(WidgetTester tester) =>
    tester.widgetList<ReaderViewport>(find.byType(ReaderViewport)).lastOrNull;

Finder get _lastParagraph => find.textContaining(_lastLine, findRichText: true);

Future<void> _selectLastMark(WidgetTester tester, String action) =>
    _selectLastQuote(tester, _lastParagraph, _markQuote, action);

Future<void> _selectLastQuote(
  WidgetTester tester,
  Finder text,
  String quote,
  String action,
) async {
  final paragraph = text.hitTestable();
  await _until(tester, () {
    final element = paragraph.evaluate().singleOrNull;
    if (element == null) return false;
    if (!Platform.isAndroid) return true;
    final route = ModalRoute.of(element);
    return route?.isCurrent == true && route?.animation?.isCompleted == true;
  });
  final target = tester.renderObject<RenderParagraph>(paragraph);
  final fromOffset = target.text.toPlainText().lastIndexOf(quote);
  expect(fromOffset, isNonNegative);
  final bounds = target
      .getBoxesForSelection(
        TextSelection(
          baseOffset: fromOffset,
          extentOffset: fromOffset + quote.length,
        ),
      )
      .map((box) => box.toRect())
      .reduce((a, b) => a.expandToInclude(b));
  final from = target.localToGlobal(Offset(bounds.left + .1, bounds.center.dy));
  final to = target.localToGlobal(Offset(bounds.right - .1, bounds.center.dy));
  expect(
    tester.hitTestOnBinding(from).path.any((hit) => hit.target == target),
    isTrue,
    reason: 'The start of the selected text must be reachable at $from',
  );
  Set<SelectedContentRange> selected() => tester.allRenderObjects
      .whereType<ReadingMarkBox>()
      .where((box) => identical(box.paragraph, target))
      .map((box) => box.selected)
      .nonNulls
      .toSet();
  await _dragEditionQuote(tester, from, to);
  var selections = selected();
  if (Platform.isAndroid && selections.isEmpty) {
    // A resumed driver can deliver the first pointer sequence during a layout update.
    await tester.pump(const Duration(milliseconds: 500));
    selections = selected();
    if (selections.isEmpty) {
      await _dragEditionQuote(tester, from, to);
      selections = selected();
    }
  }
  expect(
    selections,
    hasLength(1),
    reason: 'Mouse drag $from to $to at ${tester.binding.lifecycleState}',
  );
  final selection = selections.single;
  expect(selection.startOffset, fromOffset);
  expect(selection.endOffset, fromOffset + quote.length);
  final menu = await tester.startGesture(
    Offset.lerp(from, to, .5)!,
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await menu.up();
  await tester.pumpAndSettle();
  final item = find.text(action);
  if (Platform.isAndroid && item.hitTestable().evaluate().isEmpty) {
    await _tap(
      tester,
      find.descendant(
        of: find.byType(TextSelectionToolbar),
        matching: find.byIcon(Icons.more_vert),
      ),
    );
  }
  await _tap(tester, item);
}

Future<void> _dragEditionQuote(
  WidgetTester tester,
  Offset from,
  Offset to,
) async {
  final drag = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
  await tester.pump(const Duration(milliseconds: 35));
  await drag.moveTo(Offset.lerp(from, to, .55)!);
  await tester.pump(const Duration(milliseconds: 35));
  await drag.moveTo(to);
  await tester.pump(const Duration(milliseconds: 35));
  await drag.up();
  await tester.pump();
}

final class _EditionSaveLocation extends FileSelectorPlatform {
  _EditionSaveLocation(this.path);
  final String path;

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async => FileSaveLocation(path);
}

Future<void> _readEdition(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('zero-edition-');
  final services = AppServices.scoped(root, AppDatabase.memory());
  final counters = PerformanceCounters.enabled;
  try {
    final (book, chapters) = await _seedBook(services);
    PerformanceCounters.enabled = true;
    final started = PerformanceCounters.snapshot()['network.started'] ?? 0;
    await tester.pumpWidget(
      MaterialApp(
        home: BookReaderPage(
          repository: services.books,
          book: book,
          chapters: chapters,
          initial: chapters.first,
        ),
      ),
    );
    final reader = find.byType(ReaderViewport);
    await _until(tester, () => reader.evaluate().isNotEmpty);
    expect(tester.widget<ReaderViewport>(reader).text, contains('合成正文 1。'));
    await _tap(tester, find.byTooltip('阅读菜单'));
    await _tap(tester, find.byTooltip('标注与笔记'));
    await _tap(tester, find.text('本章版本'));
    await _tap(tester, find.text('全书分支'));
    await _tap(tester, find.widgetWithText(ListTile, '离线分支'));
    await _tap(tester, find.widgetWithText(ListTile, '版本 1'));
    await _tap(tester, find.text('回退到此版本'));
    await _tap(tester, find.widgetWithText(FilledButton, '回退并生成新版本'));
    await _tap(tester, find.widgetWithText(ListTile, '版本 3'));
    await _recordOutline(tester);
    await _tap(tester, find.widgetWithText(ListTile, '版本 4'));
    await _verifyOutlineDependency(
      BookChapterVariants(services.books, book, chapters.first),
    );
    await _recordTimedFact(tester);
    await _tap(tester, find.widgetWithText(ListTile, '版本 5'));
    await _verifyFactIdentity(tester);
    await _tap(tester, find.widgetWithText(FilledButton, '阅读此版本'));
    await _until(
      tester,
      () => tester
          .widgetList<ReaderViewport>(reader)
          .any((view) => view.text.contains(_replacement)),
    );
    await tester.pumpAndSettle();
    await _tap(tester, find.byTooltip('阅读菜单'));
    expect(find.text('离线分支 · 版本 5 · 分支正文'), findsOneWidget);
    await _tap(tester, find.byTooltip('下一章'));
    await _until(
      tester,
      () => tester
          .widgetList<ReaderViewport>(reader)
          .any((view) => view.text.contains('合成正文 2。')),
    );
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, started);
    expect((await services.books.store.entry(book))?.last, chapters.first.id);
  } finally {
    PerformanceCounters.enabled = counters;
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _recordTimedFact(WidgetTester tester) async {
  await _tap(tester, find.widgetWithText(TextButton, '跨章设定与提纲'));
  await _tap(tester, find.widgetWithText(TextButton, '添加设定'));
  await _changeTxtField(tester, '人物或事物', '信号旗');
  await _changeTxtField(tester, '同名区分（可选）', '东码头旗');
  await _changeTxtField(tester, '属性或关系', '位置');
  await _changeTxtField(tester, '设定内容', '悬在码头。');
  final window = find.text('生效章节（可选）');
  await tester.ensureVisible(window);
  await _tap(tester, window);
  await tester.pumpAndSettle();
  final first = find.widgetWithText(TextField, '起始章');
  final last = find.widgetWithText(TextField, '结束章（含）');
  await tester.ensureVisible(first);
  await tester.enterText(first, '1');
  await tester.ensureVisible(last);
  await tester.enterText(last, '1');
  await _tap(tester, find.widgetWithText(FilledButton, '保存'));
}

Future<void> _verifyFactIdentity(WidgetTester tester) async {
  await _tap(tester, find.widgetWithText(TextButton, '跨章设定与提纲'));
  await _changeTxtField(tester, '检索人物、别名或提纲', '东码头旗 位置');
  final note = find.widgetWithText(ListTile, '信号旗（东码头旗） · 位置');
  await _until(tester, () => note.evaluate().length == 1);
  expect(
    find.descendant(of: note, matching: find.textContaining('悬在码头。')),
    findsOneWidget,
  );
  await _tap(tester, find.widgetWithText(TextButton, '关闭'));
}

Future<void> _recordOutline(WidgetTester tester) async {
  await _tap(tester, find.widgetWithText(TextButton, '跨章设定与提纲'));
  await _tap(tester, find.widgetWithText(TextButton, '添加提纲'));
  final title = find.widgetWithText(TextField, '提纲名称');
  final content = find.widgetWithText(TextField, '提纲内容');
  await _until(tester, () => title.hitTestable().evaluate().isNotEmpty);
  await tester.enterText(title, '回退后继续写');
  await tester.enterText(content, '同伴在下个场景重逢。');
  await tester.pump();
  final dependencies = find.text('依赖设定');
  await tester.ensureVisible(dependencies);
  await _tap(tester, dependencies);
  await _changeTxtField(tester, '查找已选范围内的设定', '规则 灯号');
  final source = find.widgetWithText(CheckboxListTile, '灯号 · 规则');
  await _until(tester, () => source.evaluate().isNotEmpty);
  await tester.ensureVisible(source);
  await _tap(tester, source);
  await _tap(tester, find.widgetWithText(FilledButton, '保存'));
}

Future<void> _verifyOutlineDependency(BookChapterVariants variants) async {
  final token = CancellationToken();
  final branch = (await variants.workBranches(token)).single;
  final index = await variants.workStory(
    branch.id,
    branch.head!,
    token,
    firstChapterId: variants.chapter.id,
    lastChapterId: variants.chapter.id,
  );
  final fact = index.notes
      .singleWhere((item) => item.entry.kind == BookStoryEntryKind.fact)
      .entry;
  final outline = index.notes
      .singleWhere((item) => item.entry.kind == BookStoryEntryKind.outline)
      .entry;
  expect(outline.dependencies, {fact.id: fact.digest});
}

Future<(Book, List<BookChapter>)> _seedBook(
  AppServices services, {
  String firstBody = '合成正文 1。',
  String secondBody = '合成正文 2。',
  String? thirdBody,
  String? fourthBody,
  bool withWork = true,
}) async {
  final books = services.books;
  await services.settings.load();
  await services.supervision.load();
  final source = bookFixtureSource('edition-fixture.example');
  await books.importSources([source]);
  await books.saveSource(source, {'enabled': true});
  final book = Book(
    source.id,
    BookKind.text,
    '版本样书',
    '',
    source.endpoint.resolve('/book'),
  );
  final bodies = [firstBody, secondBody, ?thirdBody, ?fourthBody];
  final chapters = [
    for (final (index, _) in bodies.indexed)
      BookChapter(
        '第 ${index + 1} 章',
        source.endpoint.resolve('/chapters/${index + 1}'),
      ),
  ];
  await books.store.saveBook(book, chapters: chapters, favorite: true);
  for (final (index, chapter) in chapters.indexed) {
    final proof = await books.downloadGuard.capture(
      book,
      chapter,
      book,
      chapter,
    );
    final lease = books.downloadGuard.lease();
    await books.store.saveProvenText(
      book,
      chapter,
      bodies[index],
      proof,
      () => books.downloadGuard.validate(proof, expected: lease),
    );
  }
  if (!withWork) return (book, chapters);
  final token = CancellationToken();
  final variants = BookChapterVariants(books, book, chapters.first);
  final edit = await _adopt(variants, _replacement, token);
  await variants.saveStoryEntry(
    branchId: edit.id,
    revision: edit.revisions.single,
    token: token,
    entry: const BookStoryEntry(
      kind: BookStoryEntryKind.fact,
      subject: '灯号',
      property: '规则',
      content: '两次闪光表示集合。',
      checked: true,
    ),
  );
  final work = await variants.addChapterToWorkBranch(
    chapterBranchId: edit.id,
    chapterRevision: edit.revisions.single,
    token: token,
    newName: '离线分支',
  );
  final next = BookChapterVariants(books, book, chapters[1]);
  final later = await _adopt(next, '回退前的第二章改写。', token);
  await next.addChapterToWorkBranch(
    chapterBranchId: later.id,
    chapterRevision: later.revisions.single,
    token: token,
    existing: work,
  );
  return (book, chapters);
}

Future<BookChapterBranch> _adopt(
  BookChapterVariants variants,
  String text,
  CancellationToken token,
) async {
  final snapshot = await BookReadingSnapshotReader(
    variants.books,
  ).readLocal(variants.book, variants.chapter, token);
  final selected = snapshot.anchor(
    0,
    snapshot.chapter.paragraphs.first.text.length,
  );
  return variants.adopt(
    anchor: selected,
    start: 0,
    end: selected.end,
    name: '试写',
    text: text,
    token: token,
  );
}

Future<void> _tap(
  WidgetTester tester,
  Finder finder, {
  VoidCallback? beforePress,
}) async {
  final visible = finder.hitTestable();
  await _until(
    tester,
    () => visible.evaluate().length == 1,
    failure: () => 'Missing tappable $finder. ${_visibleTxtLabels(tester)}',
  );
  beforePress?.call();
  await tester.tap(visible);
  await tester.pump();
}

Future<void> _until(
  WidgetTester tester,
  bool Function() ready, {
  String Function()? failure,
}) async {
  for (var attempts = 0; attempts < 180 && !ready(); attempts++) {
    await tester.pump(const Duration(milliseconds: 20));
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(ready(), isTrue, reason: ready() ? null : failure?.call());
}
