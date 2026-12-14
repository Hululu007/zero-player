import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/diagnostics/performance_counters.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/header_policy.dart';
import 'package:zero_player/core/network/request_trace.dart';
import 'package:zero_player/core/platform/platform_services.dart';
import 'package:zero_player/features/books/application/book_adopted_translations.dart';
import 'package:zero_player/features/books/application/book_my_memory_request.dart';
import 'package:zero_player/features/books/application/book_translation_glossary.dart';
import 'package:zero_player/features/books/application/book_translation_tasks.dart';
import 'package:zero_player/features/books/application/book_reading_assistant.dart';
import 'package:zero_player/features/books/application/book_reading_snapshot.dart';
import 'package:zero_player/features/books/application/book_prompt_templates.dart';
import 'package:zero_player/features/books/data/book_assistant_usage_store.dart';
import 'package:zero_player/features/books/data/reading_marks_store.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_assistant.dart';
import 'package:zero_player/features/books/domain/book_prompt_template.dart';
import 'package:zero_player/features/books/presentation/book_reader_page.dart';
import 'package:zero_player/features/books/presentation/book_translation_tasks_page.dart';
import 'package:zero_player/features/books/presentation/books_page.dart';
import 'package:zero_player/features/books/presentation/reader_pagination.dart';
import 'package:zero_player/features/books/presentation/reader_style.dart';
import 'package:zero_player/features/books/presentation/reading_mark_span.dart';
import 'package:zero_player/features/settings/data/model_scene_bindings.dart';
import 'package:zero_player/features/settings/data/model_service_store.dart';
import 'package:zero_player/features/supervision/application/external_sharing_policy.dart';

import '../test_support/book_fixture_source.dart';
import '../test_support/book_assistant_fixture.dart';
import '../test_support/book_summary_fixture.dart';
import '../test_support/model_http_fixture.dart';
import '../test_support/model_tls_fixture.dart';
import '../test_support/model_upload_fixture.dart';

part 'phase_two_configured_chapter_route.dart';
part 'phase_two_chapter_relaunch_route.dart';
part 'phase_two_configured_whole_route.dart';
part 'phase_two_hundred_translation_route.dart';
part 'phase_two_long_chapter_route.dart';
part 'phase_two_azure_translation_route.dart';
part 'phase_two_reader_tls_route.dart';
part 'phase_two_my_memory_route.dart';
part 'phase_two_library_translation_route.dart';
part 'phase_two_translation_settings_route.dart';
part 'phase_two_translation_navigation_route.dart';
part 'phase_two_summary_overview_route.dart';
part 'phase_two_configured_summary_route.dart';
part 'phase_two_summary_rollup_route.dart';
part 'phase_two_summary_throughput_route.dart';

const _passage = '守卫点起三盏灯。夜色掩住船队🙂。';
const _modelQuote = '看见船队🙂';
const _modelPassage = '甲说$_modelQuote。乙说$_modelQuote。';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  const run = String.fromEnvironment('PHASE_TWO_TRANSLATION_RELAUNCH');
  if (run.isNotEmpty) {
    _registerChapterRelaunch(binding, run);
    return;
  }
  if (const bool.fromEnvironment('PHASE_TWO_SUMMARY_THROUGHPUT')) {
    testWidgets(
      'the native reader pauses and resumes a ten-thousand-chapter local summary',
      _checkSummaryThroughput,
      timeout: const Timeout(Duration(minutes: 24)),
    );
    if (!const bool.fromEnvironment('PHASE_TWO_OVERVIEW_ONLY')) return;
  }
  if (Platform.isAndroid &&
      const bool.fromEnvironment('PHASE_TWO_OVERVIEW_ONLY')) {
    setUp(() {
      final input = TestWidgetsFlutterBinding.instance.testTextInput;
      if (input.isRegistered) return;
      input.register();
      addTearDown(input.unregister);
    });
  }
  testWidgets(
    'ordinary startup exposes local summaries and clickable sources',
    _checkSummary,
  );
  testWidgets(
    'ordinary startup rolls up available chapters by volume and highlights across chapters',
    _checkVolumeSummary,
  );
  testWidgets(
    'the native model synthesizes reviewed chapter summaries and opens the stored result without dispatch',
    _checkConfiguredSummary,
  );
  testWidgets(
    'the native model reviews a historical branch and its citation opens the same edition',
    (tester) => _checkConfiguredSummary(tester, branch: true),
  );
  testWidgets(
    'the native reader merges saved segments and reopens the volume result with exact sources',
    _checkVolumeRollup,
  );
  if (const bool.fromEnvironment('PHASE_TWO_OVERVIEW_ONLY')) return;
  testWidgets(
    'the native reader checks consent on the second occurrence without sending',
    _checkModelConsent,
  );
  for (final protocol in [
    ModelServiceProtocol.openAiCompatible,
    ModelServiceProtocol.messages,
    ModelServiceProtocol.gemini,
  ]) {
    testWidgets(
      'the native reader sends an approved ${protocol.label} question through the HTTP fixture',
      (tester) => _checkModelRequest(tester, protocol),
    );
  }
  testWidgets(
    'the native chapter route reviews requests and resumes the pending block from tasks',
    _checkConfiguredChapter,
  );
  testWidgets(
    'the native whole-book route adopts and proofreads a completed chapter, then resumes dependencies',
    _checkConfiguredWhole,
  );
  testWidgets(
    'Azure selection shows its retention terms and retries only after another confirmation',
    _checkAzureSelection,
  );
  testWidgets(
    'Azure whole-book translation keeps its language pair and resumes only missing text',
    _checkAzureWhole,
  );
  testWidgets(
    'Azure chapter translation observes the source character cap before dispatch',
    _checkAzureChapter,
  );
  testWidgets(
    'shelf, saved downloads and restored tasks adopt completed translations without opening the reader',
    _checkLibraryTranslation,
  );
  testWidgets(
    'the reader flags changed translation settings and reads an older downloaded original',
    _checkTranslationSettings,
  );
  testWidgets(
    'the reader jumps through an adopted translation bookmark to the second matching original',
    _checkTranslationNavigation,
  );
}

Future<void> verifyNativeTranslationFixtures(WidgetTester tester) async {
  await _checkAzureSelection(tester);
  await _checkAzureChapter(tester);
  await _checkAzureWhole(tester);
  await _checkConfiguredChapter(tester);
  await _checkConfiguredWhole(tester);
  debugPrintSynchronously(
    'ZP_TRANSLATION_FIXTURES_VERIFIED selection=true chapter=true whole=true',
  );
}

// Only for in-process fixtures on the offline emulator. Leave other
// platform queries and the device network settings alone.
void _useUnmeteredFixture(WidgetTester tester) {
  const platform = MethodChannel('zero_player/platform');
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMessageHandler(platform.name, (message) async {
    if (message != null &&
        platform.codec.decodeMethodCall(message).method == 'isMetered') {
      return platform.codec.encodeSuccessEnvelope(false);
    }
    return messenger.delegate.send(platform.name, message);
  });
  addTearDown(() => messenger.setMockMessageHandler(platform.name, null));
}

Future<void> _withOfflineReader(
  WidgetTester tester,
  String text,
  Future<void> Function(AppServices) check, {
  Future<void> Function(AppServices)? setup,
  Future<void> Function(AppServices, Book, BookChapter)? setupCatalog,
  BookConfiguredAssistant? assistant,
  bool fullCatalog = false,
  int modelRequests = 0,
}) async {
  final root = await Directory.systemTemp.createTemp('zero-excerpt-');
  final services = await AppServices.create(
    dataDirectory: root,
    configuredBookAssistant: assistant,
  );
  final previous = PerformanceCounters.enabled;
  try {
    if (Platform.isAndroid &&
        modelRequests > 0 &&
        const bool.fromEnvironment('PHASE_TWO_OVERVIEW_ONLY')) {
      _useUnmeteredFixture(tester);
    }
    final (book, chapter) = await _saveOfflineChapter(services, text);
    await setup?.call(services);
    await setupCatalog?.call(services, book, chapter);
    final catalog = fullCatalog
        ? (await services.books.store.entry(book))!.chapters
        : [chapter];
    PerformanceCounters.enabled = true;
    final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;
    await _waitForSummaryForeground(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: BookReaderPage(
          repository: services.books,
          book: book,
          chapters: catalog,
          initial: chapter,
        ),
      ),
    );
    final reader = find.byType(ReaderViewport);
    await _until(tester, () => reader.evaluate().isNotEmpty);
    await check(services);
    expect(
      PerformanceCounters.snapshot()['network.started'] ?? 0,
      requests + modelRequests,
    );
  } finally {
    PerformanceCounters.enabled = previous;
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _checkSummary(WidgetTester tester) =>
    _withOfflineReader(tester, _passage, (_) async {
      await _tap(tester, find.byTooltip('阅读菜单'));
      await _tap(tester, find.byTooltip('标注与笔记'));
      expect(find.text('翻译本章'), findsNothing);
      await _tap(tester, find.text('本章摘要'));
      final provider = find.textContaining('本机摘录');
      await _until(tester, () => provider.evaluate().isNotEmpty);
      await _tap(tester, find.text('开始总结'));
      final cite = find.text('查看原文出处');
      await _until(tester, () => cite.hitTestable().evaluate().isNotEmpty);
      expect(find.textContaining('守卫点起三盏灯。'), findsWidgets);
      await _tap(tester, cite);
      final reader = find.byType(ReaderViewport);
      await _until(
        tester,
        () => tester.widget<ReaderViewport>(reader).highlight != null,
      );
      final view = tester.widget<ReaderViewport>(reader);
      final selected = view.highlight!;
      expect(view.text.substring(selected.start, selected.end), _passage);
    });

Future<void> _checkModelConsent(WidgetTester tester) {
  final endpoint = Uri.https('native-model.example', '/test/v1');
  return _withOfflineReader(
    tester,
    _modelPassage,
    (services) async {
      await _openNativeModelMenu(tester);
      final consent = find.widgetWithText(FilledButton, '同意此用途');
      await _until(tester, () => consent.hitTestable().evaluate().length == 1);
      expect(
        find.text('选区原文 ${_modelQuote.length} 个 UTF-16 单元'),
        findsOneWidget,
      );
      expect(
        tester
            .widgetList<SelectableText>(find.byType(SelectableText))
            .map((item) => item.data),
        contains(endpoint.toString()),
      );
      expect(services.externalSharingPolicy.consents, isEmpty);
      await _tap(tester, consent);
      final allowed = find.text('读者同意和适用的监管批准已满足');
      await _until(tester, () => allowed.evaluate().length == 1);
      final target = services.externalSharingPolicy.consents.single;
      expect(target.purpose, ExternalSharingPurpose.translation);
      await services.externalSharingPolicy.setConsent(target, false);
      await _until(tester, () => consent.hitTestable().evaluate().length == 1);
      expect(services.externalSharingPolicy.consents, isEmpty);
    },
    setup: (services) =>
        _installNativeModel(services, endpoint, ModelScene.translation),
  );
}

Future<void> _checkModelRequest(
  WidgetTester tester,
  ModelServiceProtocol protocol,
) {
  final endpoint = Uri.https('native-model.example', '/test/v1');
  const question = '后来看到什么？';
  const answer = '乙说看见了船队。';
  final path = switch (protocol) {
    ModelServiceProtocol.openAiCompatible => '/chat/completions',
    ModelServiceProtocol.messages => '/messages',
    ModelServiceProtocol.gemini =>
      '/models/local-fixture-model:generateContent',
    _ => throw ArgumentError.value(protocol),
  };
  final http = ModelHttpFixture(
    Uri.parse('$endpoint$path'),
    (_) => _nativeTextReply(protocol, answer),
  );
  return http.run(
    () => _withOfflineReader(
      tester,
      _modelPassage,
      (_) async {
        await _openNativeModelMenu(tester);
        await _tap(tester, find.byType(DropdownButtonFormField<ModelScene>));
        await tester.pumpAndSettle();
        await _tap(tester, find.text('阅读问答').last);
        await _tap(tester, find.text('同意此用途'));
        await _tap(tester, find.text('准备模型请求'));
        final input = find.byType(TextField).hitTestable();
        await _until(tester, () => input.evaluate().length == 1);
        await tester.enterText(input, question);
        await _tap(tester, find.text('预览请求'));
        final confirm = find.text('确认执行一次').hitTestable();
        await _until(tester, () => confirm.evaluate().length == 1);
        expect(http.opened, isEmpty);
        expect(find.text('确认后向上方 HTTPS 地址发送本次核对的请求。'), findsOneWidget);
        final text = tester.widgetList<SelectableText>(
          find.byType(SelectableText),
        );
        expect(
          text.map((item) => item.data),
          contains(http.endpoint.toString()),
        );
        await _tap(tester, confirm);
        await _until(
          tester,
          () => tester
              .widgetList<SelectableText>(find.byType(SelectableText))
              .any((item) => item.data == answer),
        );
        expect(http.opened, [http.endpoint]);
        final sent = http.sent.single;
        final body = utf8.decode(sent.bytes);
        const key = 'synthetic-native-test-key';
        final credentials = switch (protocol) {
          ModelServiceProtocol.openAiCompatible => {
            HttpHeaders.authorizationHeader: 'Bearer $key',
          },
          ModelServiceProtocol.messages => {
            'x-api-key': key,
            'anthropic-version': '2023-06-01',
          },
          ModelServiceProtocol.gemini => {'x-goog-api-key': key},
          _ => throw ArgumentError.value(protocol),
        };
        for (final name in [
          HttpHeaders.authorizationHeader,
          'x-api-key',
          'anthropic-version',
          'x-goog-api-key',
        ]) {
          expect(sent.headers[name], credentials[name]);
        }
        expect(body, contains(question));
        expect(body, contains(_modelQuote));
        await _tap(tester, find.text('查看原文出处'));
        final reader = find.byType(ReaderViewport);
        await _until(
          tester,
          () => tester.widget<ReaderViewport>(reader).highlight != null,
        );
        final view = tester.widget<ReaderViewport>(reader);
        final start = view.text.lastIndexOf(_modelQuote);
        expect(
          view.highlight,
          TextRange(start: start, end: start + _modelQuote.length),
        );
      },
      modelRequests: 1,
      setup: (services) => _installNativeModel(
        services,
        endpoint,
        ModelScene.question,
        protocol: protocol,
      ),
    ),
  );
}

ModelFixtureResponse _nativeTextReply(
  ModelServiceProtocol protocol,
  String text,
) => (
  status: HttpStatus.ok,
  headers: {HttpHeaders.contentTypeHeader: 'application/json'},
  body: Stream.value(utf8.encode(bookTextReplyFixture(protocol, text))),
);

Future<void> _installNativeModel(
  AppServices services,
  Uri endpoint,
  ModelScene scene, {
  ModelServiceProtocol protocol = ModelServiceProtocol.openAiCompatible,
  String? region,
}) async {
  final store = services.modelServices;
  final label = protocol == ModelServiceProtocol.azureTranslator
      ? '原生 Translator 夹具'
      : '原生模型夹具';
  await store.save(
    label: label,
    protocol: protocol,
    endpoint: endpoint,
    model: 'local-fixture-model',
    region: region,
    secret: 'synthetic-native-test-key',
  );
  final bindings = ModelSceneBindings(store);
  await bindings.assign(
    scene: scene,
    previous: await bindings.load(() {}),
    mode: ModelBindingMode.service,
    service: (await store.list()).singleWhere(
      (item) => item.protocol == protocol && item.endpoint == endpoint,
    ),
    check: () {},
  );
}

Future<void> _openNativeModelMenu(WidgetTester tester) async {
  await _openSecondQuoteExcerpt(tester);
  await _tap(tester, find.text('检查模型授权'));
}

Future<void> _openSecondQuoteExcerpt(WidgetTester tester) async {
  await _selectSecondQuote(tester);
  final item = find.text('阅读选区');
  if (Platform.isAndroid && item.hitTestable().evaluate().isEmpty) {
    final overflow = find.descendant(
      of: find.byType(TextSelectionToolbar),
      matching: find.byIcon(Icons.more_vert),
    );
    await _tap(tester, overflow);
  }
  await _tap(tester, item);
}

Future<void> _selectSecondQuote(WidgetTester tester) async {
  final finder = find
      .textContaining(_modelPassage, findRichText: true)
      .hitTestable();
  await _until(tester, () => finder.evaluate().length == 1);
  await tester.pumpAndSettle();
  final paragraph = tester.renderObject<RenderParagraph>(finder);
  final start = paragraph.text.toPlainText().lastIndexOf(_modelQuote);
  final end = start + _modelQuote.length;
  final boxes = paragraph.getBoxesForSelection(
    TextSelection(baseOffset: start, extentOffset: end),
  );
  // The second occurrence can wrap on a phone. Drag between actual glyphs.
  final first = boxes.first.toRect();
  final last = boxes.last.toRect();
  final from = paragraph.localToGlobal(
    Offset(first.left + .1, first.center.dy),
  );
  final to = paragraph.localToGlobal(Offset(last.right - .1, last.center.dy));
  final mouse = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
  await tester.pump(const Duration(milliseconds: 20));
  final middle = Offset.lerp(from, to, .55)!;
  await mouse.moveTo(middle);
  await tester.pump(const Duration(milliseconds: 20));
  await mouse.moveTo(to);
  await tester.pump(const Duration(milliseconds: 20));
  await mouse.up();
  await tester.pump();
  final marks = tester.allRenderObjects.whereType<ReadingMarkBox>().where(
    (box) => identical(box.paragraph, paragraph),
  );
  await _until(tester, () => marks.any((box) => box.selected != null));
  final selection = marks.map((box) => box.selected).nonNulls.toSet().single;
  expect(selection.startOffset, start);
  expect(selection.endOffset, end);
  final menu = await tester.startGesture(
    paragraph.localToGlobal(first.center),
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await menu.up();
  await tester.pump();
}

Future<(Book, BookChapter)> _saveOfflineChapter(
  AppServices services,
  String text,
) async {
  final books = services.books;
  final source = bookFixtureSource('extractive-fixture.example');
  await books.importSources([source]);
  await books.saveSource(source, {'enabled': true});
  final book = Book(
    source.id,
    BookKind.text,
    '摘录样书',
    '',
    source.endpoint.resolve('/book'),
  );
  final chapter = BookChapter('序章', source.endpoint.resolve('/chapter'));
  await books.store.saveBook(book, chapters: [chapter], favorite: true);
  final proof = await books.downloadGuard.capture(book, chapter, book, chapter);
  final lease = books.downloadGuard.lease();
  await books.store.saveProvenText(
    book,
    chapter,
    text,
    proof,
    () => books.downloadGuard.validate(proof, expected: lease),
  );
  return (book, chapter);
}

Future<void> _waitForSummaryForeground(WidgetTester tester) async {
  // The integration binding clears its lifecycle between tests. As in the
  // reader, wait for a resume only after an actual loss of foreground.
  if (!Platform.isAndroid ||
      !const bool.fromEnvironment('PHASE_TWO_OVERVIEW_ONLY') ||
      tester.binding.lifecycleState == null ||
      tester.binding.lifecycleState == AppLifecycleState.resumed) {
    return;
  }
  debugPrintSynchronously(
    'ZP_SUMMARY_WAIT_FOREGROUND state=${tester.binding.lifecycleState}',
  );
  await _until(
    tester,
    () => tester.binding.lifecycleState == AppLifecycleState.resumed,
    attempts: 300,
  );
}

Future<void> _tap(
  WidgetTester tester,
  Finder finder, {
  String Function()? failure,
}) async {
  await _waitForSummaryForeground(tester);
  final visible = finder.hitTestable();
  await _until(tester, () => visible.evaluate().length == 1, failure: failure);
  await tester.tap(visible);
  await tester.pump();
}

Future<void> _until(
  WidgetTester tester,
  bool Function() ready, {
  String Function()? failure,
  int attempts = 180,
}) async {
  for (var attempt = 0; attempt < attempts && !ready(); attempt++) {
    await tester.pump(const Duration(milliseconds: 20));
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  if (!ready()) {
    final message = failure?.call() ?? 'The native view did not become ready.';
    fail('$message State: ${tester.binding.lifecycleState}.');
  }
}
