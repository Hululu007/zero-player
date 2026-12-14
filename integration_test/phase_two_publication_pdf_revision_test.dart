import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/diagnostics/performance_counters.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/application/book_reading_assistant.dart';
import 'package:zero_player/features/books/data/book_creative_drafts.dart';
import 'package:zero_player/features/books/data/local_pdf_document.dart';
import 'package:zero_player/features/books/data/pdf_text_revision.dart';
import 'package:zero_player/features/books/domain/book.dart' show BookKind;
import 'package:zero_player/features/books/domain/book_story_entry.dart';
import 'package:zero_player/features/books/domain/rich_work_history.dart';
import 'package:zero_player/features/books/presentation/rich_reader_page.dart';
import 'package:zero_player/features/publications/application/publication_library.dart';
import 'package:zero_player/features/publications/application/publication_workflow.dart';
import 'package:zero_player/features/publications/data/publication_store.dart'
    show newPublicationId;
import 'package:zero_player/features/publications/data/publication_work_file.dart';
import 'package:zero_player/features/publications/domain/publication.dart';
import 'package:zero_player/features/publications/presentation/publications_page.dart';
import 'package:zero_player/features/settings/data/model_scene_bindings.dart';
import 'package:zero_player/features/supervision/application/external_sharing_policy.dart';

import '../test_support/book_assistant_fixture.dart';
import '../test_support/local_book_fixtures.dart';
import '../test_support/model_service_fixture.dart';
import '../test_support/pdf_question_fixtures.dart';
import '../test_support/pdf_reader_selection.dart';
import '../test_support/vertical_pdf_fixture.dart';

part 'phase_two_publication_pdf_editions.dart';
part 'phase_two_publication_pdf_android_editions.dart';
part 'phase_two_publication_pdf_columns.dart';
part 'phase_two_publication_pdf_vertical.dart';
part 'phase_two_publication_pdf_question.dart';
part 'phase_two_publication_pdf_question_search.dart';
part 'phase_two_publication_pdf_published.dart';

const _multilineQuote = 'WIDE TONE Tail\nOther';
const _multilineDraft = 'BIG MARK End\nNew';
const _multilineRevision =
    'Original WIDE TONE\nTag BIG MARK End\nNew line\nKeep SPLITWORD';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  if (_registerPublishedPdfRoundTrip(binding)) return;
  if (const String.fromEnvironment('PDF_QUESTION_SCENARIO').isNotEmpty) {
    _registerPdfQuestionTests();
    return;
  }
  testWidgets(
    'PDFium preserves horizontal rows and text objects when rewriting in memory',
    (tester) => _verifySplitEdits(
      Uint8List.fromList(samplePdf(splitTextObjects: true)),
    ),
    skip: !(Platform.isWindows || Platform.isAndroid),
  );
  testWidgets(
    'the Windows publication PDF reader exports a two-line revision',
    _verifyWindowsMultiline,
    skip: !Platform.isWindows,
  );
  _registerPdfQuestionTests();
  testWidgets(
    'PDFium assembles disjoint edits on one text object and across pages',
    (_) => _verifyPdfEditionWriter(),
    skip: !(Platform.isWindows || Platform.isAndroid),
  );
  testWidgets(
    'PDFium aligns a selection before omitted trailing page spaces',
    (_) => _verifyPdfTrailingSpaces(),
    skip: !(Platform.isWindows || Platform.isAndroid),
  );
  testWidgets(
    'PDFium rewrites continuous text through separated horizontal columns',
    (_) => _verifyPdfColumnWriter(),
    skip: !(Platform.isWindows || Platform.isAndroid),
  );
  testWidgets(
    'PDFium rewrites embedded vertical text and rejects overlapping columns',
    (_) => _verifyVerticalPdfWriter(),
    skip: !(Platform.isWindows || Platform.isAndroid),
  );
  testWidgets(
    'the Windows publication shelf restores PDF editions, original and locked fact offline',
    _verifyPdfEditionRoundTrip,
    skip: !Platform.isWindows,
  );
  testWidgets(
    'the publication shelf edits, saves and restores a PDF selection across columns',
    (tester) => _verifyPdfEditionRoundTrip(
      tester,
      layout: _PdfRoundTripLayout.horizontalColumns,
    ),
    skip: !(Platform.isWindows || Platform.isAndroid),
    timeout: const Timeout(Duration(minutes: 5)),
  );
  testWidgets(
    'the publication shelf edits and restores an original-format vertical PDF',
    (tester) => _verifyPdfEditionRoundTrip(
      tester,
      layout: _PdfRoundTripLayout.verticalColumns,
    ),
    skip: !(Platform.isWindows || Platform.isAndroid),
    timeout: const Timeout(Duration(minutes: 5)),
  );
  testWidgets(
    'the Android publication shelf restores a PDF branch and reads it in PDFium',
    _verifyAndroidPdfEditionRoundTrip,
    skip: !Platform.isAndroid,
  );
  testWidgets(
    'the publication PDF reader exports an independently readable revision',
    (tester) => _verifyRevision(tester, revoke: false),
    skip: !Platform.isAndroid,
  );
  testWidgets(
    'revoking publications during a PDF revision picker prevents writing',
    (tester) => _verifyRevision(tester, revoke: true, split: true),
    skip: !Platform.isAndroid,
  );
  testWidgets(
    'a repeated PDF selection across font objects rewrites only the selected line',
    (tester) => _verifyRevision(tester, revoke: false, split: true),
    skip: !Platform.isAndroid,
  );
  testWidgets(
    'the Android system picker can cancel and then save a two-line PDF revision',
    _verifySystemPicker,
    skip:
        !Platform.isAndroid ||
        !const bool.fromEnvironment('RUN_PDF_SYSTEM_PICKER'),
  );
}

Future<void> _verifyWindowsMultiline(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp(
    'publication-pdf-multiline-',
  );
  final services = AppServices.scoped(
    root,
    AppDatabase(File('${root.path}/library.sqlite')),
  );
  final fixture = samplePdf(
    secondPageText: 'Technical remains on this page',
    splitTextObjects: true,
  );
  final original = await File('${root.path}/Manual.PDF').writeAsBytes(fixture);
  final target = File('${root.path}/edition.PDF');
  final previousPicker = FileSelectorPlatform.instance;
  final picker = _RevisionPicker(target.path);
  FileSelectorPlatform.instance = picker;
  try {
    await _openReader(tester, services, original);
    final retained = tester
        .widget<RichReaderPage>(find.byType(RichReaderPage))
        .file;
    final viewer = tester.widget<PdfViewer>(find.byType(PdfViewer)).controller!;
    await _showFirstPdfPage(tester, viewer);
    await selectDesktopPdfText(tester, viewer, _multilineQuote);
    expect((await _openPdfCreativeDraft(tester))?.trim(), _multilineQuote);

    await _savePdfDraftText(tester, 'All on one line');
    await _expectPdfExport(tester, '请为 PDF 的每个选中原行保留一行草稿');
    expect(picker.suggestedNames, isEmpty);
    expect(await target.exists(), isFalse);

    await _savePdfDraftText(tester, _multilineDraft);
    await _expectPdfExport(tester, '已另存修改版');
    expect(picker.suggestedNames, ['Manual - 修改版.PDF']);
    await _checkReopened(target, _multilineRevision);
    expect(await retained.readAsBytes(), fixture);
    expect(await original.readAsBytes(), fixture);
    debugPrint('PDF multiline revision evidence: ${root.path}');
  } finally {
    FileSelectorPlatform.instance = previousPicker;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await services.close();
  }
}

final class _RevisionPicker extends FileSelectorPlatform {
  _RevisionPicker(this.path);
  final String path;
  final suggestedNames = <String?>[];

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    suggestedNames.add(options.suggestedName);
    return FileSaveLocation(path);
  }
}

Future<void> _verifyRevision(
  WidgetTester tester, {
  required bool revoke,
  bool split = false,
}) async {
  final root = await (await getTemporaryDirectory()).createTemp(
    'publication-pdf-edition-',
  );
  final services = AppServices.scoped(
    root,
    AppDatabase(File('${root.path}/library.sqlite')),
  );
  final fixture = samplePdf(
    secondPageText: 'Technical remains on this page',
    splitTextObjects: split,
  );
  final original = await File('${root.path}/Manual.PDF').writeAsBytes(fixture);
  final target = File('${root.path}/edition.PDF');
  const channel = MethodChannel('zero_player/platform');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  try {
    await _openReader(tester, services, original);
    final viewer = tester.widget<PdfViewer>(find.byType(PdfViewer)).controller!;
    final retained = tester
        .widget<RichReaderPage>(find.byType(RichReaderPage))
        .file;
    await _writeDraft(
      tester,
      viewer,
      quote: split ? 'WIDE TONE' : 'Technical',
      replacement: split ? 'MILD MARK' : 'Edited',
      exactSelection: split ? 'WIDE TONE ' : null,
    );

    bool? kept;
    var writes = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map;
      switch (call.method) {
        case 'chooseProtectedBookExport':
          expect(args['name'], 'Manual - 修改版.PDF');
          expect(args['mime'], 'application/pdf');
          if (revoke) {
            await services.settings.update({'publicationsEnabled': false});
          }
          return true;
        case 'writeProtectedBookExport':
          writes++;
          await File(args['path'] as String).copy(target.path);
          return null;
        case 'cancelProtectedBookExport':
          return null;
        case 'finishProtectedBookExport':
          kept = args['commit'] as bool;
          return true;
        default:
          throw MissingPluginException();
      }
    });
    final export = find.text('另存修改版 PDF');
    await tester.ensureVisible(export);
    await tester.tap(export);
    await _until(
      tester,
      () => kept != null,
      describe: () => _pdfDraftMessages(tester).map(jsonEncode).join(', '),
    );
    expect(kept, !revoke);
    expect(writes, revoke ? 0 : 1);
    expect(await target.exists(), !revoke);
    if (!revoke) {
      await _checkReopened(
        target,
        split
            ? 'Original WIDE TONE\nTag MILD MARK Tail\nOther line\nKeep SPLITWORD'
            : contains('Hello Edited Book'),
      );
    }
    if (split &&
        !revoke &&
        const bool.fromEnvironment('CAPTURE_PDF_REVISION')) {
      IntegrationTestWidgetsFlutterBinding.instance.reportData = {
        'original': base64Encode(fixture),
        'revision': base64Encode(await target.readAsBytes()),
      };
    }
    expect(await retained.readAsBytes(), fixture);
    expect(await original.readAsBytes(), fixture);
  } finally {
    messenger.setMockMethodCallHandler(channel, null);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _openReader(
  WidgetTester tester,
  AppServices services,
  File original,
) async {
  await services.settings.load();
  await services.supervision.load();
  final module = services.publications;
  await module.workflow.initialize();
  await module.workflow.importLocal(original);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: PublicationsPage(
          module: module,
          books: services.books,
          platform: services.platform,
          entry: PublicationPageEntry.library,
        ),
      ),
    ),
  );
  final openedBook = find.text('Manual').hitTestable();
  await _until(tester, () => openedBook.evaluate().isNotEmpty);
  await tester.tap(openedBook.first);
  await _until(tester, () => find.byTooltip('阅读菜单').evaluate().isNotEmpty);
  expect(find.byType(RichReaderPage), findsOneWidget);
}

// The driver dismisses the first Android picker and confirms the second one.
// This case uses the installed document provider and the real platform channel.
Future<void> _verifySystemPicker(WidgetTester tester) async {
  final root = await (await getTemporaryDirectory()).createTemp(
    'publication-pdf-system-picker-',
  );
  final services = AppServices.scoped(
    root,
    AppDatabase(File('${root.path}/library.sqlite')),
  );
  final fixture = samplePdf(
    secondPageText: 'Technical remains on this page',
    splitTextObjects: true,
  );
  final original = await File('${root.path}/Manual.PDF').writeAsBytes(fixture);
  try {
    await _openReader(tester, services, original);
    final viewer = tester.widget<PdfViewer>(find.byType(PdfViewer)).controller!;
    final retained = tester
        .widget<RichReaderPage>(find.byType(RichReaderPage))
        .file;
    await _writeDraft(
      tester,
      viewer,
      quote: '$_multilineQuote line',
      replacement: '$_multilineDraft line',
    );
    final export = find.widgetWithText(FilledButton, '另存修改版 PDF');
    await tester.ensureVisible(export);
    debugPrint('PDF multiline picker requesting the first destination');
    await tester.tap(export);
    await _until(
      tester,
      () => tester.widget<FilledButton>(export).onPressed == null,
    );
    await _until(
      tester,
      () => tester.widget<FilledButton>(export).onPressed != null,
      attempts: 2500,
    );
    final saved = find.text('已另存修改版');
    expect(saved, findsNothing);
    debugPrint('PDF multiline picker requesting the second destination');
    await tester.tap(export);
    await _until(tester, () => saved.evaluate().isNotEmpty, attempts: 2500);
    expect(await retained.readAsBytes(), fixture);
    expect(await original.readAsBytes(), fixture);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _writeDraft(
  WidgetTester tester,
  PdfViewerController viewer, {
  required String quote,
  required String replacement,
  String? exactSelection,
}) async {
  await _selectTouchPdfText(tester, viewer, quote);
  final selection = await _openPdfCreativeDraft(tester);
  expect(
    exactSelection == null ? selection?.trim() : selection,
    exactSelection ?? quote,
  );
  await _savePdfDraftText(tester, replacement);
}

Future<void> _selectTouchPdfText(
  WidgetTester tester,
  PdfViewerController viewer,
  String quote, {
  bool vertical = false,
}) async {
  await _showFirstPdfPage(tester, viewer);
  final page = viewer.pages.first;
  final structured = await page.loadStructuredText();
  final offset = structured.fullText.lastIndexOf(quote);
  expect(offset, isNonNegative);
  final firstWord = quote.split(RegExp(r'\s+')).first;
  final from = structured.charRects[offset + firstWord.length ~/ 2].center
      .toOffsetInDocument(
        page: page,
        pageRect: viewer.layout.pageLayouts.first,
      );
  final point = viewer.documentToGlobal(from)!;
  expect(tester.getRect(find.byType(PdfViewer)).contains(point), isTrue);
  await tester.longPressAt(point);
  await _until(tester, () => viewer.textSelectionDelegate.hasSelectedText);
  if (vertical) {
    expect(
      (await viewer.textSelectionDelegate.getSelectedText()).trim(),
      firstWord,
    );
    await _tapPdfSelectionMenu(tester, '扩选一列');
    await tester.pumpAndSettle();
  } else if (firstWord != quote) {
    await _extendSelection(
      tester,
      viewer,
      structured.charRects[offset + quote.length - 1],
      quote,
      firstWord,
    );
  }
  expect((await viewer.textSelectionDelegate.getSelectedText()).trim(), quote);
}

Future<void> _showFirstPdfPage(
  WidgetTester tester,
  PdfViewerController viewer,
) async {
  await _until(tester, () => viewer.isReady && viewer.pageNumber != null);
  await viewer.goTo(
    viewer.calcMatrixForFit(pageNumber: 1),
    duration: Duration.zero,
  );
  await tester.pumpAndSettle();
}

Future<void> _openPdfCreativeConfirmation(WidgetTester tester) async {
  await _tapPdfSelectionMenu(tester, '创意改写');
  await _until(tester, () => find.text('创建创意副本').evaluate().isNotEmpty);
}

Future<void> _tapPdfSelectionMenu(WidgetTester tester, String label) async {
  final action = find.text(label).hitTestable();
  final overflow = find
      .descendant(
        of: find.byType(TextSelectionToolbar),
        matching: find.byIcon(Icons.more_vert),
      )
      .hitTestable();
  await _until(
    tester,
    () => action.evaluate().isNotEmpty || overflow.evaluate().isNotEmpty,
  );
  if (action.evaluate().isEmpty) await tester.tap(overflow);
  await _until(tester, () => action.evaluate().isNotEmpty);
  await tester.tap(action);
}

Future<String?> _openPdfCreativeDraft(WidgetTester tester) async {
  await _openPdfCreativeConfirmation(tester);
  await tester.tap(find.text('创建创意副本'));
  await _until(tester, () => find.text('保存草稿').evaluate().isNotEmpty);
  return tester
      .widget<SelectableText>(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(SelectableText),
        ),
      )
      .data;
}

Future<void> _savePdfDraftText(WidgetTester tester, String text) async {
  final input = find.byType(TextField);
  tester
      .state<EditableTextState>(
        find.descendant(of: input, matching: find.byType(EditableText)),
      )
      .userUpdateTextEditingValue(
        TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        ),
        SelectionChangedCause.keyboard,
      );
  await tester.pump();
  expect(tester.widget<TextField>(input).controller!.text, text);
  await tester.tap(find.text('保存草稿'));
  await _until(tester, () => find.text('草稿已保存').evaluate().isNotEmpty);
}

Future<void> _expectPdfExport(WidgetTester tester, String message) async {
  final export = find.widgetWithText(FilledButton, '另存修改版 PDF');
  await tester.ensureVisible(export);
  expect(tester.widget<FilledButton>(export).onPressed, isNotNull);
  await tester.tap(export);
  await tester.pump();
  await _until(
    tester,
    () => tester.widget<FilledButton>(export).onPressed != null,
  );
  expect(_pdfDraftMessages(tester), contains(message));
}

Iterable<String?> _pdfDraftMessages(WidgetTester tester) {
  final dialog = find.descendant(
    of: find.byType(AlertDialog),
    matching: find.byType(Text),
  );
  return tester.widgetList<Text>(dialog).map((text) => text.data);
}

Future<void> _extendSelection(
  WidgetTester tester,
  PdfViewerController viewer,
  PdfRect lastCharacter,
  String quote,
  String firstWord,
) async {
  expect(
    (await viewer.textSelectionDelegate.getSelectedText()).trim(),
    firstWord,
  );
  await tester.pumpAndSettle();
  final handle = find
      .byKey(const Key('anchorB'))
      .hitTestable(at: const Alignment(-.6, -.6));
  await _until(tester, () => handle.evaluate().length == 1);
  final corner = tester.getTopLeft(handle);
  final multiline = quote.contains('\n');
  final last = lastCharacter.toRectInDocument(
    page: viewer.pages.first,
    pageRect: viewer.layout.pageLayouts.first,
  );
  final target = viewer.documentToGlobal(
    multiline ? Offset(last.right - .1, last.center.dy) : last.center,
  )!;
  final gesture = await tester.startGesture(corner + const Offset(6, 6));
  await gesture.moveBy(const Offset(24, 0));
  await tester.pump(const Duration(milliseconds: 20));
  final afterStart = await viewer.textSelectionDelegate.getSelectedText();
  final anchor = multiline
      ? tester.getTopLeft(find.byKey(const Key('anchorB')))
      : corner;
  await gesture.moveBy(target - anchor);
  await tester.pump(const Duration(milliseconds: 20));
  final afterMove = await viewer.textSelectionDelegate.getSelectedText();
  await gesture.up();
  await tester.pumpAndSettle();
  expect(
    (await viewer.textSelectionDelegate.getSelectedText()).trim(),
    quote,
    reason:
        'Handle $corner via $anchor to $target. Drag selections [$afterStart] then [$afterMove].',
  );
}

Future<void> _checkReopened(File result, Object expectedFirstPage) async {
  final doc = await PdfDocument.openFile(result.path);
  try {
    expect(doc.pages, hasLength(2));
    expect((await doc.loadOutline()).single.title, 'Second chapter');
    expect(
      (await doc.pages.first.loadStructuredText()).fullText,
      expectedFirstPage,
    );
    expect(
      (await doc.pages.last.loadStructuredText()).fullText,
      contains('Technical remains on this page'),
    );
  } finally {
    await doc.dispose();
  }
}

Future<void> _verifySplitEdits(Uint8List fixture) async {
  await pdfrxFlutterInitialize();
  final original = await PdfDocument.openData(fixture);
  late final String displayed;
  try {
    displayed = (await original.pages.first.loadStructuredText()).fullText;
  } finally {
    await original.dispose();
  }
  Future<Uint8List> revise(String quote, String replacement) {
    final start = displayed.lastIndexOf(quote);
    expect(start, isNonNegative);
    return writePdfTextRevision(fixture, (
      section: 0,
      displayed: displayed,
      quote: quote,
      start: start,
      end: start + quote.length,
      replacement: replacement,
    ), () {});
  }

  await expectLater(
    revise('WIDE TONE', 'Mild Verylongword'),
    throwsFormatException,
  );
  await expectLater(revise('WIDE TONE', 'JOINED'), throwsFormatException);
  await expectLater(revise('Tail\nOther', 'Two lines'), throwsFormatException);
  await expectLater(
    revise(_multilineQuote, 'BIG MARK End\n '),
    throwsFormatException,
  );
  await expectLater(
    revise(_multilineQuote, 'BIG MARK End\nThis exceeds the lower line layout'),
    throwsFormatException,
  );
  for (final (quote, replacement) in [
    ('WIDE TONE', 'BIG MARK'),
    ('SPLITWORD', 'DRAFTNOTE'),
    (_multilineQuote, _multilineDraft),
    ('Tail\nOther', 'End\r\nNew'),
  ]) {
    final revised = await PdfDocument.openData(
      await revise(quote, replacement),
    );
    try {
      final edited = (await revised.pages.first.loadStructuredText()).fullText;
      final start = displayed.lastIndexOf(quote);
      expect(
        edited,
        displayed.replaceRange(
          start,
          start + quote.length,
          replacement.replaceAll('\r\n', '\n'),
        ),
      );
    } finally {
      await revised.dispose();
    }
  }
}

Future<void> _until(
  WidgetTester tester,
  bool Function() ready, {
  String Function()? describe,
  int attempts = 180,
}) async {
  for (var attempt = 0; attempt < attempts && !ready(); attempt++) {
    await tester.pump(const Duration(milliseconds: 20));
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  final completed = ready();
  expect(completed, isTrue, reason: completed ? null : describe?.call());
}
