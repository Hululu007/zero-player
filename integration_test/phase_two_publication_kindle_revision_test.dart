import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/diagnostics/performance_counters.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/data/book_creative_drafts.dart';
import 'package:zero_player/features/books/data/epub_source.dart';
import 'package:zero_player/features/books/data/rich_book.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/presentation/epub_html_viewport.dart';
import 'package:zero_player/features/books/presentation/rich_reader_page.dart';
import 'package:zero_player/features/publications/application/publication_library.dart';
import 'package:zero_player/features/publications/data/publication_documents.dart';
import 'package:zero_player/features/publications/data/publication_transfer.dart';
import 'package:zero_player/features/publications/data/publication_work_file.dart';
import 'package:zero_player/features/publications/domain/publication.dart';
import 'package:zero_player/features/publications/presentation/publications_page.dart';

import '../test/books/epub_revision_test.dart'
    show verifyPublicationKindleQuestion, verifyPublicationQuestionSearch;
import '../test_support/local_book_fixtures.dart';

import 'phase_two_publication_work_package_test.dart' as work_package;

part 'phase_two_publication_kindle_editions.dart';

const _channel = MethodChannel('zero_player/platform');
const _quote = 'Technical';
const _edit = 'Carefully revised';
const _laterEdit = 'Later revision';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  if (Platform.isAndroid &&
      const bool.fromEnvironment('ZERO_PLAYER_INCLUDE_WORK_PACKAGE')) {
    work_package.main();
  }
  for (final extension in ['MOBI', 'AZW', 'AZW3']) {
    testWidgets(
      'the publication reader independently reopens its edited .$extension',
      (tester) => _verifyEdition(tester, extension),
      skip: !Platform.isAndroid,
    );
    testWidgets(
      'the publication shelf adopts, exports and restores a .$extension branch offline',
      (tester) => _verifyKindleBranch(tester, extension),
      skip: !(Platform.isWindows || Platform.isAndroid),
    );
    testWidgets(
      'the native publication .$extension reader cites its selected display',
      (tester) => verifyPublicationKindleQuestion(
        tester,
        PublicationFormat.fromName('Local.$extension')!,
      ),
      skip: !Platform.isWindows,
    );
    testWidgets(
      'the native publication .$extension reader searches and cites another chapter',
      (tester) => verifyPublicationQuestionSearch(
        tester,
        PublicationFormat.fromName('Local.$extension')!,
      ),
      skip: !Platform.isWindows,
    );
  }
  testWidgets(
    'the publication reader exports a historical AZW3 draft while retaining the latest',
    (tester) => _verifyEdition(tester, 'AZW3', historical: true),
    skip: !Platform.isAndroid,
  );
  testWidgets(
    'the publication shelf exports and restores a combined Kindle branch',
    (tester) => _verifyKindleBranch(tester, 'MOBI', combined: true),
    skip: !(Platform.isWindows || Platform.isAndroid),
  );
}

Future<void> _verifyEdition(
  WidgetTester tester,
  String extension, {
  bool historical = false,
}) async {
  final root = await (await getTemporaryDirectory()).createTemp(
    'kindle-edition-',
  );
  final services = AppServices.scoped(
    root,
    AppDatabase(File('${root.path}/books.sqlite')),
  );
  final selectedFormat = PublicationFormat.fromName('Local.$extension')!;
  final actualFormat = selectedFormat == PublicationFormat.azw3
      ? PublicationFormat.azw3
      : PublicationFormat.mobi;
  final kf8 = actualFormat == PublicationFormat.azw3;
  final markup =
      '<html><body><h1>第一章</h1><p>$_quote prose remains local.</p>'
      '${kf8 ? '' : '<mbp:pagebreak/>'}'
      '<h1>第二章</h1><p>Unchanged passage.</p></body></html>';
  final bytes = kf8
      ? sampleIndexedKindle(markup)
      : sampleKindle(markup: markup);
  final hash = sha256.convert(bytes).toString();
  final original = await File(
    '${root.path}/Local.$extension',
  ).writeAsBytes(bytes);
  final edited = File('${root.path}/edited.$extension');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  try {
    await _openBook(tester, services, original, hash);
    final reader = tester.widget<RichReaderPage>(find.byType(RichReaderPage));
    final managed = reader.file;
    await _enterDraft(tester);
    messenger.setMockMethodCallHandler(_channel, (call) async {
      final args = call.arguments as Map;
      switch (call.method) {
        case 'chooseProtectedBookExport':
          expect(args['name'], 'Local - 修改版.$extension');
          expect(args['mime'], selectedFormat.mimeType);
          return true;
        case 'writeProtectedBookExport':
          await File(args['path'] as String).copy(edited.path);
          return null;
        case 'finishProtectedBookExport':
          expect(args['commit'], isTrue);
          return true;
        default:
          throw MissingPluginException(call.method);
      }
    });
    if (historical) {
      await _exportHistoricalEdition(tester, services, reader.book);
    } else {
      final export = find.text('另存修改版 Kindle');
      await tester.ensureVisible(export);
      await tester.tap(export);
    }
    await _until(tester, () => find.text('已另存修改版').evaluate().isNotEmpty);
    if (historical) {
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(_draftEditor).controller!.text,
        _laterEdit,
      );
      await _expectCurrentDraft(services, reader.book);
    }
    expect(await detectPublicationFormat(edited), actualFormat);
    final reopened = await admitPublication(
      edited,
      actualFormat,
      edited.path,
      CancellationToken(),
      authorize: (_) {},
      prepareReader: true,
    );
    expect(reopened.title, 'Kindle 格式示例');
    expect(
      reopened.richSections!.first.text,
      contains('$_edit prose remains local.'),
    );
    expect(reopened.richSections!.last.text, contains('Unchanged passage.'));
    expect(await original.readAsBytes(), bytes);
    expect((await sha256.bind(managed.openRead()).single).toString(), hash);
  } finally {
    messenger.setMockMethodCallHandler(_channel, null);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await services.close();
    await root.delete(recursive: true);
  }
}

Finder get _draftEditor => find.widgetWithText(TextField, '本机试写');

Future<void> _exportHistoricalEdition(
  WidgetTester tester,
  AppServices services,
  Book book,
) async {
  final save = find.text('保存草稿');
  await _typeDraft(tester, _laterEdit);
  await tester.ensureVisible(save);
  await tester.tap(save);
  await tester.pump();
  await _until(tester, () => find.text('草稿已保存').evaluate().isNotEmpty);
  await _expectCurrentDraft(services, book);
  final history = find.text('查看草稿历史');
  await tester.ensureVisible(history);
  await tester.tap(history);
  final prior = find.widgetWithText(ListTile, '草稿版本 2').hitTestable();
  await _until(tester, () => prior.evaluate().isNotEmpty);
  await tester.tap(prior);
  final export = find.text('另存此版本').hitTestable();
  await _until(tester, () => export.evaluate().isNotEmpty);
  await tester.tap(export);
}

Future<void> _typeDraft(WidgetTester tester, String text) async {
  final editor = tester.state<EditableTextState>(
    find.descendant(of: _draftEditor, matching: find.byType(EditableText)),
  );
  editor.userUpdateTextEditingValue(
    TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    ),
    SelectionChangedCause.keyboard,
  );
  await tester.pump();
  expect(tester.widget<TextField>(_draftEditor).controller!.text, text);
}

Future<void> _expectCurrentDraft(AppServices services, Book book) async {
  final raw = await services.books.store.readBookValue(
    book,
    BookCreativeDrafts.storageKey(book),
  );
  expect(BookCreativeDrafts.validateSnapshot(raw).values.single, {
    'original': _quote,
    'draft': _laterEdit,
    'history': [_quote, _edit],
  });
}

Future<void> _openBook(
  WidgetTester tester,
  AppServices services,
  File file,
  String hash,
) async {
  await services.settings.load();
  await services.supervision.load();
  final module = services.publications;
  expect(await module.workflow.importLocal(file), hash);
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
  final title = find.text('Kindle 格式示例').hitTestable();
  await _until(tester, () => title.evaluate().isNotEmpty);
  await tester.tap(title.first);
  await _until(
    tester,
    () => find.byType(EpubHtmlViewport).evaluate().isNotEmpty,
  );
  await tester.pumpAndSettle();
}

Future<void> _enterDraft(WidgetTester tester) async {
  final line = find
      .descendant(
        of: find.byType(EpubHtmlViewport),
        matching: find.textContaining(_quote, findRichText: true),
      )
      .hitTestable();
  await _until(tester, () => line.evaluate().isNotEmpty);
  final render = tester.renderObject<RenderParagraph>(line.first);
  final position = render.text.toPlainText().indexOf(_quote) + 3;
  final point = render
      .getBoxesForSelection(
        TextSelection(baseOffset: position, extentOffset: position + 1),
      )
      .first
      .toRect()
      .center;
  await tester.longPressAt(render.localToGlobal(point));
  final creative = find.text('创意改写').hitTestable();
  final overflow = find
      .descendant(
        of: find.byType(TextSelectionToolbar),
        matching: find.byIcon(Icons.more_vert),
      )
      .hitTestable();
  await _until(
    tester,
    () => creative.evaluate().isNotEmpty || overflow.evaluate().isNotEmpty,
  );
  if (creative.evaluate().isEmpty) await tester.tap(overflow);
  await _until(tester, () => creative.evaluate().isNotEmpty);
  await tester.tap(creative);
  final copy = find.text('创建创意副本').hitTestable();
  await _until(tester, () => copy.evaluate().isNotEmpty);
  await tester.tap(copy);
  final save = find.text('保存草稿').hitTestable();
  await _until(tester, () => save.evaluate().isNotEmpty);
  await tester.pumpAndSettle();
  expect(tester.widget<TextField>(_draftEditor).controller!.text, _quote);
  await _typeDraft(tester, _edit);
  await tester.tap(save);
  await _until(tester, () => find.text('草稿已保存').evaluate().isNotEmpty);
}

Future<void> _until(
  WidgetTester tester,
  bool Function() ready, {
  String Function()? description,
}) async {
  for (var attempt = 0; attempt < 180 && !ready(); attempt++) {
    await tester.pump(const Duration(milliseconds: 20));
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  expect(ready(), isTrue, reason: description?.call());
}
