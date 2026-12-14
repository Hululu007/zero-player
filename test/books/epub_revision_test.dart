import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart' show XmlDocument, XmlFindExtension;
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/diagnostics/performance_counters.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/platform/protected_book_export.dart';
import 'package:zero_player/features/books/application/book_reading_assistant.dart';
import 'package:zero_player/features/books/data/book_creative_drafts.dart';
import 'package:zero_player/features/books/data/epub_source.dart';
import 'package:zero_player/features/books/data/rich_book.dart';
import 'package:zero_player/features/books/domain/book.dart' show BookKind;
import 'package:zero_player/features/books/domain/book_story_entry.dart';
import 'package:zero_player/features/books/domain/rich_document_access.dart';
import 'package:zero_player/features/books/domain/rich_work_history.dart';
import 'package:zero_player/features/books/presentation/epub_html_viewport.dart';
import 'package:zero_player/features/books/presentation/reader_style.dart';
import 'package:zero_player/features/books/presentation/rich_reader_page.dart';
import 'package:zero_player/features/publications/application/publication_library.dart';
import 'package:zero_player/features/publications/application/publication_backup.dart';
import 'package:zero_player/features/publications/application/publication_output.dart';
import 'package:zero_player/features/publications/application/publication_workflow.dart';
import 'package:zero_player/features/publications/data/publication_store.dart'
    show newPublicationId;
import 'package:zero_player/features/publications/data/publication_work_file.dart';
import 'package:zero_player/features/publications/data/publication_zip.dart';
import 'package:zero_player/features/publications/domain/publication.dart';
import 'package:zero_player/features/publications/presentation/publications_page.dart';
import 'package:zero_player/features/settings/data/backup_service.dart';
import 'package:zero_player/features/settings/data/model_scene_bindings.dart';
import 'package:zero_player/features/supervision/application/external_sharing_policy.dart';

import '../../test_support/book_assistant_fixture.dart';
import '../../test_support/local_book_fixtures.dart';
import '../../test_support/mobile_app_fixture.dart';
import '../../test_support/model_service_fixture.dart';

part 'epub_work_editions_cases.dart';
part 'epub_work_editions_route.dart';
part 'epub_published_work_route.dart';
part 'epub_question_route.dart';
part 'epub_question_search_route.dart';

const _quote = 'Twin😊';
const _edited = 'Revised < & 😊';
const _firstParagraph = 'Alpha $_quote stop';
const _paragraph = 'Beta $_quote tail';
const _twoParagraphDraft = 'ends\nBegins';
const _chapter = 'book/one.xhtml';

void main() {
  testWidgets(
    'EPUB reader exports the selected occurrence and a separate EPUB reopens',
    _readAndExport,
    skip: !Platform.isWindows,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
  testWidgets(
    'publication library EPUB exports a revision under its open document lease',
    (tester) => _readAndExport(tester, publication: true),
    skip: !Platform.isWindows,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
  testWidgets(
    'publication reader exports two adjacent EPUB paragraphs from a drag selection',
    (tester) =>
        _readAndExport(tester, publication: true, acrossParagraphs: true),
    skip: !Platform.isWindows,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
  testWidgets(
    'publication reader exports an EPUB selection across nested paragraph containers',
    verifyNestedPublicationEpubExport,
    skip: !Platform.isWindows,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
  testWidgets(
    'the publication shelf restores an EPUB branch and locked fact without its source',
    verifyPublicationEpubEditionRoute,
    skip: !Platform.isWindows,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
  _registerPublicationQuestionTests();
  test('inline formatting can be crossed within the same paragraph', () async {
    final revised = await _replacePhrase('Across nodes');
    final opened = readRichEpub(revised);
    expect(EpubSource.canonicalText(opened.first.html), contains('tailChange'));
    final archive = ZipDecoder().decodeBytes(revised);
    expect(
      utf8.decode(archive.findFile(_chapter)!.content),
      contains('<p>Change<em></em></p>'),
    );
  });
  _testEpubDeclarations();
  test(
    'text after an inline SVG retains its original selection offsets',
    () async {
      const image =
          '<svg xmlns="http://www.w3.org/2000/svg"><text>Map</text></svg>';
      final original = _fixtureEpub(body: '<p>$image$_paragraph</p>');
      final revised = await _replacePhrase(_quote, original: original);
      final chapter = _chapterXml(revised);
      expect(chapter, contains('${image}Beta Change tail'));
      expect(
        EpubSource.canonicalText(readRichEpub(revised).first.html),
        contains('\uFFFCBeta Change tail'),
      );
      await expectLater(
        _replacePhrase('\uFFFCBeta', original: original),
        throwsFormatException,
      );
    },
  );
  test(
    'EPUB editions preserve alternate chapters, locked facts, and older versions offline',
    _workEditionPackage,
    skip: !Platform.isWindows,
  );
  test(
    'an EPUB edition work package also restores the retained ZIP and member',
    () => _workEditionPackage(retainZip: true),
    skip: !Platform.isWindows,
  );
  test(
    'a revision must assign one draft line to each selected paragraph',
    () async {
      await expectLater(_replacePhrase('stopBeta'), throwsFormatException);
    },
  );
  _testParagraphFlow();
}

void _testEpubDeclarations() {
  test('a plain XHTML DOCTYPE survives an EPUB revision', () async {
    const declaration = '<!DOCTYPE html>';
    final original = _fixtureEpub(declaration: declaration);
    final revision = await _replacePhrase(_quote, original: original);
    expect(_chapterXml(revision), startsWith(declaration));
    _verifyArchive(original, revision, 'Alpha Change stop');
  });
  test(
    'EPUB revision rejects a DTD, an entity or a second declaration',
    () async {
      for (final declaration in [
        '<!DOCTYPE html SYSTEM "urn:fixture:external-dtd">',
        '<!DOCTYPE html PUBLIC "-//Fixture//DTD XHTML//EN" "urn:fixture:dtd">',
        '<!DOCTYPE html [<!ENTITY sample "bounded test value">]>',
        '<!DOCTYPE html>\n<!ENTITY sample "bounded test value">',
        '<!DOCTYPE html>\n<!DOCTYPE html>',
        '<!DOCTYPE book>',
      ]) {
        await expectLater(
          _replacePhrase(
            _quote,
            original: _fixtureEpub(declaration: declaration),
          ),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              '这个 EPUB 章节无法安全写出',
            ),
          ),
          reason: declaration,
        );
      }
    },
  );
}

void _testParagraphFlow() {
  test(
    'adjacent paragraphs retain anchors and their separating whitespace',
    () async {
      final original = _fixtureEpub(between: '\n  ');
      final revised = await _replacePhrase(
        'stop Beta',
        original: original,
        replacement: _twoParagraphDraft,
        validate: (text) =>
            expect(text, 'Alpha $_quote ends Begins $_quote tailAcross nodes'),
      );
      final archive = ZipDecoder().decodeBytes(revised);
      expect(
        utf8.decode(archive.findFile(_chapter)!.content),
        contains('ends</p>\n  <p id="continuation">Begins $_quote tail</p>'),
      );
      _verifyArchive(
        original,
        revised,
        'Alpha $_quote ends Begins $_quote tail',
      );
    },
  );
  test('a paragraph change cannot cross an unrelated block', () async {
    await expectLater(
      _replacePhrase(
        'stopBeta',
        original: _fixtureEpub(between: '<hr/>'),
        replacement: _twoParagraphDraft,
      ),
      throwsFormatException,
    );
  });
  test(
    'nested paragraph containers retain their structure and padding',
    () async {
      final original = _fixtureEpub(
        nested: true,
        between: '<!-- bridge -->\n  ',
      );
      final revised = await _replacePhrase(
        'stop Beta',
        original: original,
        replacement: _twoParagraphDraft,
        validate: (text) =>
            expect(text, 'Alpha $_quote ends Begins $_quote tailAcross nodes'),
      );
      _verifyArchive(
        original,
        revised,
        'Alpha $_quote ends Begins $_quote tail',
      );
      final chapter = _chapterXml(revised);
      _verifyNestedMarkup(chapter);
      expect(chapter, contains('</section><!-- bridge -->\n  <article'));
    },
  );
  test(
    'layout wrappers do not hide section breaks or semantic containers',
    () async {
      for (final original in [
        _fixtureEpub(
          nested: true,
          between: '<section><div><hr/></div></section>',
        ),
        _fixtureEpub(
          body:
              '<section><blockquote><p>$_firstParagraph</p></blockquote></section>'
              '<div><p>$_paragraph</p></div>',
        ),
      ]) {
        await expectLater(
          _replacePhrase(
            'stopBeta',
            original: original,
            replacement: _twoParagraphDraft,
          ),
          throwsFormatException,
        );
      }
    },
  );
}

Future<void> verifyNestedPublicationEpubExport(
  WidgetTester tester, {
  bool keepEvidence = false,
}) => _readAndExport(
  tester,
  publication: true,
  acrossParagraphs: true,
  nested: true,
  keepEvidence: keepEvidence,
);

Future<Uint8List> _replacePhrase(
  String quote, {
  Uint8List? original,
  String replacement = 'Change',
  void Function(String)? validate,
}) {
  final bytes = original ?? _fixtureEpub();
  final text = EpubSource.canonicalText(readRichEpub(bytes).first.html);
  final start = text.indexOf(quote);
  expect(start, isNonNegative);
  return writeEpubTextRevision(
    bytes: bytes,
    section: 0,
    displayed: text,
    quote: quote,
    start: start,
    end: start + quote.length,
    replacement: replacement,
    canonicalText: EpubSource.canonicalText,
    validateRevisedText: validate,
  );
}

Future<void> _readAndExport(
  WidgetTester tester, {
  bool publication = false,
  bool acrossParagraphs = false,
  bool nested = false,
  bool keepEvidence = false,
}) async {
  final fixture = MobileAppFixture();
  await tester.runAsync(fixture.initialize);
  addTearDown(() => _closeReader(tester, fixture, keepEvidence: keepEvidence));
  final books = fixture.services.books;
  final source = File('${fixture.directory.path}/source.EPUB');
  final destination = File('${fixture.directory.path}/revised.EPUB');
  final original = _fixtureEpub(nested: nested);
  await tester.runAsync(() async {
    await source.writeAsBytes(original);
    await books.store.write(
      'books_reader_preferences',
      const ReaderPreferences(mode: ReaderTurnMode.scroll).toJson(),
    );
  });
  final picker = FileSelectorPlatform.instance;
  FileSelectorPlatform.instance = _FixturePicker(destination.path);
  addTearDown(() => FileSelectorPlatform.instance = picker);
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    paths,
    (_) async => fixture.directory.path,
  );
  addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
  final managed = publication
      ? await _openFromPublicationShelf(tester, fixture, source)
      : await _openLocalReader(tester, fixture, source);
  await fixture.waitFor(
    tester,
    () => find.byType(EpubHtmlViewport).evaluate().isNotEmpty,
  );
  await _selectForRevision(tester, acrossParagraphs: acrossParagraphs);
  await tester.tap(find.text('创意改写'));
  await fixture.waitFor(
    tester,
    () => find.text('创建创意副本？').evaluate().isNotEmpty,
  );
  await tester.tap(find.text('创建创意副本'));
  await fixture.waitFor(tester, () => find.text('保存草稿').evaluate().isNotEmpty);
  if (acrossParagraphs) {
    await _saveDraft(tester, fixture, 'A single draft line');
    await _expectExportResult(tester, fixture, '跨段改写时，请为每个选中的原段落输入一行草稿');
    expect(await tester.runAsync(destination.exists), isFalse);
  }
  await _saveDraft(
    tester,
    fixture,
    acrossParagraphs ? _twoParagraphDraft : _edited,
  );
  await _expectExportResult(tester, fixture, '已另存修改版');
  final revised = (await tester.runAsync(destination.readAsBytes))!;
  expect(await tester.runAsync(source.readAsBytes), original);
  expect(await tester.runAsync(managed.readAsBytes), original);
  _verifyArchive(
    original,
    revised,
    acrossParagraphs
        ? 'Alpha $_quote endsBegins $_quote tail'
        : 'Alpha $_quote stopBeta $_edited tail',
  );
  if (acrossParagraphs) {
    final chapter = _chapterXml(revised);
    if (nested) {
      _verifyNestedMarkup(chapter);
    } else {
      expect(
        chapter,
        contains('ends</p><p id="continuation">Begins $_quote tail</p>'),
      );
    }
    await _openLocalReader(tester, fixture, destination);
    await fixture.waitFor(
      tester,
      () => find
          .text('Begins $_quote tail', findRichText: true)
          .evaluate()
          .isNotEmpty,
    );
    expect(find.text('Alpha $_quote ends', findRichText: true), findsOneWidget);
  }
  expect(tester.takeException(), isNull);
}

Future<void> _closeReader(
  WidgetTester tester,
  MobileAppFixture fixture, {
  required bool keepEvidence,
}) async {
  if (!keepEvidence) {
    await fixture.finish(tester);
    return;
  }
  await tester.pumpWidget(const SizedBox.shrink());
  await waitForAppShutdown(tester, fixture.services);
  debugPrint('EPUB revision evidence: ${fixture.directory.path}');
}

Future<void> _saveDraft(
  WidgetTester tester,
  MobileAppFixture fixture,
  String content,
) async {
  final field = find.byType(TextField);
  final editor = tester.state<EditableTextState>(
    find.descendant(of: field, matching: find.byType(EditableText)),
  );
  editor.userUpdateTextEditingValue(
    TextEditingValue(
      text: content,
      selection: TextSelection.collapsed(offset: content.length),
    ),
    SelectionChangedCause.keyboard,
  );
  await tester.pump();
  expect(tester.widget<TextField>(field).controller!.text, content);
  await tester.tap(find.text('保存草稿'));
  await fixture.waitFor(tester, () => find.text('草稿已保存').evaluate().isNotEmpty);
}

Future<void> _expectExportResult(
  WidgetTester tester,
  MobileAppFixture fixture,
  String message,
) async {
  final button = find.widgetWithText(FilledButton, '另存修改版 EPUB');
  expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
  await tester.tap(button);
  await tester.pump();
  await fixture.waitFor(
    tester,
    () => tester.widget<FilledButton>(button).onPressed != null,
  );
  final dialogText = tester
      .widgetList<Text>(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(Text),
        ),
      )
      .map((text) => text.data);
  expect(dialogText, contains(message));
}

Future<File> _openLocalReader(
  WidgetTester tester,
  MobileAppFixture fixture,
  File input,
) async {
  final books = fixture.services.books;
  final book = (await tester.runAsync(() => books.importLocal(input)))!;
  final file = books.documentFile(book, 'epub');
  await tester.pumpWidget(
    MaterialApp(
      home: RichReaderPage(repository: books, book: book, file: file),
    ),
  );
  return file;
}

Future<File> _openFromPublicationShelf(
  WidgetTester tester,
  MobileAppFixture fixture,
  File input,
) async {
  final services = fixture.services;
  final module = services.publications;
  final holding = (await tester.runAsync(() async {
    await module.workflow.importLocal(input);
    return (await module.library.holdings()).single;
  }))!;
  await tester.pumpWidget(_publicationShelf(services));
  final entry = find.widgetWithText(ListTile, holding.edition.title);
  await fixture.waitFor(tester, () => entry.evaluate().isNotEmpty);
  await tester.tap(entry);
  return module.space.managedFile(holding.digest, holding.format);
}

Widget _publicationShelf(AppServices services) => ProviderScope(
  overrides: [servicesProvider.overrideWithValue(services)],
  child: MaterialApp(
    home: Scaffold(
      body: PublicationsPage(
        module: services.publications,
        books: services.books,
        platform: services.platform,
        entry: PublicationPageEntry.library,
      ),
    ),
  ),
);

Future<void> _selectForRevision(
  WidgetTester tester, {
  required bool acrossParagraphs,
}) async {
  await tester.pumpAndSettle();
  final from = _paragraphPoint(
    tester,
    acrossParagraphs ? _firstParagraph : _paragraph,
    acrossParagraphs ? 'stop' : _quote,
    start: true,
  );
  final to = _paragraphPoint(
    tester,
    _paragraph,
    acrossParagraphs ? 'Beta' : _quote,
    start: false,
  );
  await _dragEpubQuote(
    tester,
    from,
    to,
    acrossParagraphs ? 'stopBeta' : _quote,
    menuPoint: acrossParagraphs ? from + const Offset(4, 0) : null,
  );
}

Future<void> _dragEpubQuote(
  WidgetTester tester,
  Offset from,
  Offset to,
  String quote, {
  Offset? menuPoint,
}) async {
  final drag = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
  await drag.moveTo(Offset.lerp(from, to, .55)!);
  await tester.pump(const Duration(milliseconds: 20));
  await drag.moveTo(to);
  await drag.up();
  await tester.pump();
  final viewport = tester.state<EpubHtmlViewportState>(
    find.byType(EpubHtmlViewport),
  );
  final start = viewport.widget.source.text.lastIndexOf(quote);
  expect(viewport.selectedRange, (start: start, end: start + quote.length));
  final click = await tester.startGesture(
    menuPoint ?? Offset.lerp(from, to, .5)!,
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await click.up();
  await tester.pumpAndSettle();
}

Offset _paragraphPoint(
  WidgetTester tester,
  String text,
  String words, {
  required bool start,
}) {
  final paragraph = tester.renderObject<RenderParagraph>(
    find.text(text, findRichText: true),
  );
  final from = text.indexOf(words);
  final bounds = paragraph
      .getBoxesForSelection(
        TextSelection(baseOffset: from, extentOffset: from + words.length),
      )
      .map((box) => box.toRect())
      .reduce((a, b) => a.expandToInclude(b));
  return paragraph.localToGlobal(
    Offset(start ? bounds.left + .1 : bounds.right - .1, bounds.center.dy),
  );
}

void _verifyArchive(List<int> original, List<int> revised, String expected) {
  final read = readRichEpub(revised);
  expect(read.last, readRichEpub(original).last);
  expect(EpubSource.canonicalText(read.first.html), contains(expected));
  final directory = ZipDirectory()..read(InputMemoryStream(revised));
  expect(directory.fileHeaders.first.filename, 'mimetype');
  expect(
    directory.fileHeaders.first.file!.compressionMethod,
    CompressionType.none,
  );
  final before = ZipDecoder().decodeBytes(original);
  final after = ZipDecoder().decodeBytes(revised);
  expect(
    after.files.map((file) => file.name),
    unorderedEquals(before.files.map((file) => file.name)),
  );
  for (final unchanged in before.files.where((file) => file.name != _chapter)) {
    expect(
      sha256.convert(after.findFile(unchanged.name)!.content),
      sha256.convert(unchanged.content),
    );
  }
}

String _chapterXml(Uint8List bytes) =>
    utf8.decode(ZipDecoder().decodeBytes(bytes).findFile(_chapter)!.content);

void _verifyNestedMarkup(String chapter) {
  expect(
    chapter,
    contains(
      '<section id="opening"><div class="indent"><p id="intro">Alpha $_quote ends</p></div></section>',
    ),
  );
  expect(
    chapter,
    contains(
      '<article id="body-part"><section id="turn"><p id="continuation">Begins $_quote tail</p></section></article>',
    ),
  );
  expect(chapter, contains('<p>Across <em>nodes</em></p>'));
}

Uint8List _fixtureEpub({
  String between = '',
  bool nested = false,
  String? body,
  String ending = '<p>Original ending.</p>',
  String declaration = '',
}) {
  const mime = 'application/epub+zip';
  final archive = Archive()
    ..addFile(
      ArchiveFile.noCompress('mimetype', mime.length, ascii.encode(mime)),
    );
  const xhtml = 'http://www.w3.org/1999/xhtml';
  const first = '<p id="intro">$_firstParagraph</p>';
  const second = '<p id="continuation">$_paragraph</p>';
  final paragraphs =
      body ??
      (nested
          ? '<main><section id="opening"><div class="indent">$first</div></section>'
                '$between<article id="body-part"><section id="turn">$second</section></article></main>'
          : '$first$between$second');
  final entries = {
    'META-INF/container.xml':
        '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="book/package.opf" media-type="application/oebps-package+xml"/></rootfiles></container>',
    'book/package.opf':
        '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">urn:uuid:00000000-0000-4000-8000-000000000001</dc:identifier><dc:title>Original work</dc:title><dc:language>en</dc:language><meta property="dcterms:modified">2026-11-27T00:00:00Z</meta></metadata><manifest><item id="a" href="one.xhtml" media-type="application/xhtml+xml"/><item id="b" href="two.xhtml" media-type="application/xhtml+xml"/><item id="nav" href="nav.xhtml" properties="nav" media-type="application/xhtml+xml"/><item id="s" href="book.css" media-type="text/css"/></manifest><spine><itemref idref="a"/><itemref idref="b"/></spine></package>',
    _chapter:
        '$declaration<html xmlns="$xhtml"><head><title>First chapter</title><link rel="stylesheet" href="book.css"/></head><body>$paragraphs<p>Across <em>nodes</em></p></body></html>',
    'book/two.xhtml':
        '<html xmlns="$xhtml"><head><title>Second chapter</title></head><body>$ending</body></html>',
    'book/nav.xhtml':
        '<html xmlns="$xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Contents</title></head><body><nav epub:type="toc"><ol><li><a href="one.xhtml">First chapter</a></li><li><a href="two.xhtml">Second chapter</a></li></ol></nav></body></html>',
    'book/book.css': 'em { font-style: italic; }',
  };
  for (final entry in entries.entries) {
    archive.addFile(ArchiveFile.string(entry.key, entry.value));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

final class _FixturePicker extends FileSelectorPlatform {
  _FixturePicker(this.target);
  final String target;

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    expect(options.suggestedName, 'source - 修改版.EPUB');
    return FileSaveLocation(target);
  }
}
