import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/core/platform/protected_book_export.dart';
import 'package:zero_player/features/books/data/local_book_library.dart';
import 'package:zero_player/features/books/data/pdf_text_revision.dart';
import 'package:zero_player/features/books/data/rich_book.dart';
import 'package:zero_player/features/books/presentation/epub_html_viewport.dart';
import 'package:zero_player/features/books/presentation/rich_reader_page.dart';
import '../test_support/local_book_fixtures.dart';
import '../test_support/pdf_reader_selection.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  _pdfTextRevisions();
  if (const bool.fromEnvironment('PDF_REVISION_ONLY')) return;
  testWidgets(
    'PDF native render, outline, text search, zoom and page navigation',
    (tester) async {
      await _withServices(tester, (services) async {
        final file = await File(
          '${services.root.path}/sample.pdf',
        ).writeAsBytes(samplePdf());
        final book = await services.books.importLocal(file);
        final doc = await PdfDocument.openFile(file.path);
        expect(doc.pages, hasLength(2));
        expect((await doc.loadOutline()).single.title, 'Second chapter');
        expect(
          (await doc.pages.first.loadText())?.fullText,
          contains('Hello Technical Book'),
        );
        final image = await doc.pages.first.render(width: 300, height: 400);
        expect(image, isNotNull);
        expect(image!.pixels.length, greaterThan(1000));
        image.dispose();
        await doc.dispose();
        await tester.pumpWidget(
          MaterialApp(
            home: RichReaderPage(
              repository: services.books,
              book: book,
              file: services.books.documentFile(book, 'pdf'),
            ),
          ),
        );
        await _wait(tester, () => find.byTooltip('阅读菜单').evaluate().isNotEmpty);
        await tester.pumpAndSettle();
        expect(
          tester.getSize(find.byType(PdfViewer)),
          MediaQuery.sizeOf(tester.element(find.byType(RichReaderPage))),
        );
        final pdf = tester
            .widget<PdfViewer>(find.byType(PdfViewer))
            .controller!;
        await pdf.goTo(
          pdf.calcMatrixForFit(pageNumber: 1),
          duration: Duration.zero,
        );
        await tester.pumpAndSettle();
        final page = pdf.pages.first;
        final text = await page.loadStructuredText();
        final glyph = text.charRects.first.toRectInDocument(
          page: page,
          pageRect: pdf.layout.pageLayouts.first,
        );
        final textPoint = pdf.documentToGlobal(glyph.center)!;
        expect(
          tester.getRect(find.byType(PdfViewer)).contains(textPoint),
          isTrue,
        );
        await tester.tapAt(textPoint);
        await _wait(tester, () => find.byType(TextField).evaluate().isNotEmpty);
        await tester.enterText(find.byType(TextField), 'Technical');
        await _wait(tester, () => find.text('2 项').evaluate().isNotEmpty);
        await _checkPdfPaperModes(tester);
        await _checkPdfSearchRetention(tester);
        await tester.tap(find.byTooltip('PDF 显示'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('放大'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('下一页'));
        await tester.pumpAndSettle();
        expect(find.text('2 / 2'), findsOneWidget);
        await _wait(tester, () => find.byTooltip('阅读菜单').evaluate().isNotEmpty);
        final saved = await services.books.store.entry(book);
        expect(saved!.last, saved.chapters[1].id);
        await tester.tap(find.byTooltip('阅读菜单'));
        await tester.pumpAndSettle();
        expect(find.widgetWithText(TextField, 'Technical'), findsOneWidget);
        await tester.tap(find.byTooltip('退出检索'));
        await tester.pumpAndSettle();
        expect(find.text('2 项'), findsNothing);
        await tester.tap(find.byTooltip('跳转页码'));
        await tester.pumpAndSettle();
        await tester.enterText(find.widgetWithText(TextFormField, '页码'), '1');
        await tester.tap(find.widgetWithText(FilledButton, '跳转'));
        await _wait(tester, () => find.text('1 / 2').evaluate().isNotEmpty);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      });
    },
  );
  _pdfAnchors();
  _pdfWorkPackage();
  _epubSample();
  _epubSearchAndContents();
}

void _pdfTextRevisions() {
  testWidgets(
    'PDF text revision preserves outline and the other page',
    (tester) => _withServices(tester, _checkPdfTextRevision),
  );
  testWidgets(
    'the PDF reader saves the edited selection without changing the original',
    (tester) => _withServices(
      tester,
      (services) => _checkPdfReaderEdition(tester, services),
    ),
    skip: !Platform.isWindows,
  );
}

Future<void> _checkPdfTextRevision(AppServices services) async {
  await pdfrxFlutterInitialize();
  final fixture = samplePdf(secondPageText: 'Technical remains on this page');
  final original = await File(
    '${services.root.path}/native-original.pdf',
  ).writeAsBytes(fixture);
  final document = await PdfDocument.openFile(original.path);
  final String text;
  final List<PdfOutlineNode> outline;
  try {
    text = (await document.pages.first.loadStructuredText()).fullText;
    outline = await document.loadOutline();
  } finally {
    await document.dispose();
  }
  const quote = 'Technical';
  final start = text.indexOf(quote);
  expect(start, greaterThanOrEqualTo(0));
  final edit = (
    section: 0,
    displayed: text,
    quote: quote,
    start: start,
    end: start + quote.length,
    replacement: 'Edited',
  );
  await expectLater(
    writePdfTextRevision(Uint8List.fromList(fixture), (
      section: 0,
      displayed: text,
      quote: quote,
      start: start,
      end: start + quote.length,
      replacement:
          'Very long original-band-overflowing phrase for the demonstration',
    ), () {}),
    throwsFormatException,
  );
  final bytes = await writePdfTextRevision(
    Uint8List.fromList(fixture),
    edit,
    () {},
  );
  final target = await File(
    '${services.root.path}/native-revised.pdf',
  ).writeAsBytes(bytes);
  final reopened = await PdfDocument.openFile(target.path);
  try {
    expect(reopened.pages, hasLength(2));
    expect(await reopened.loadOutline(), outline);
    expect(
      (await reopened.pages.first.loadStructuredText()).fullText,
      contains('Hello Edited Book'),
    );
    expect(
      (await reopened.pages.last.loadStructuredText()).fullText,
      contains('Technical remains on this page'),
    );
    final image = await reopened.pages.first.render(width: 200, height: 250);
    expect(image, isNotNull);
    image!.dispose();
    expect(await original.readAsBytes(), fixture);
  } finally {
    await reopened.dispose();
  }
}

Future<void> _checkPdfReaderEdition(
  WidgetTester tester,
  AppServices services,
) async {
  final original = await File(
    '${services.root.path}/sample.PDF',
  ).writeAsBytes(samplePdf());
  final target = File('${services.root.path}/different.PDF');
  final book = await services.books.importLocal(original);
  final retained = services.books.documentFile(book, 'pdf');
  final picker = FileSelectorPlatform.instance;
  FileSelectorPlatform.instance = _PdfEditionPicker(target.path);
  try {
    await tester.pumpWidget(
      MaterialApp(
        home: RichReaderPage(
          repository: services.books,
          book: book,
          file: retained,
        ),
      ),
    );
    await _wait(tester, () => find.byTooltip('阅读菜单').evaluate().isNotEmpty);
    final viewer = tester.widget<PdfViewer>(find.byType(PdfViewer)).controller!;
    await viewer.goTo(
      viewer.calcMatrixForFit(pageNumber: 1),
      duration: Duration.zero,
    );
    await tester.pumpAndSettle();
    await selectDesktopPdfText(tester, viewer, 'Technical');
    debugPrint('PDF revision fixture selected the intended word');
    await _wait(tester, () => find.text('创意改写').evaluate().isNotEmpty);
    await tester.tap(find.text('创意改写'));
    await _wait(tester, () => find.text('创建创意副本').evaluate().isNotEmpty);
    await tester.tap(find.text('创建创意副本'));
    await _wait(tester, () => find.text('保存草稿').evaluate().isNotEmpty);
    await tester.enterText(find.byType(TextField), 'Edited');
    await tester.tap(find.text('保存草稿'));
    await _wait(tester, () => find.text('草稿已保存').evaluate().isNotEmpty);
    debugPrint('PDF revision fixture saved its draft');
    await tester.tap(find.text('另存修改版 PDF'));
    await _wait(tester, () => find.text('已另存修改版').evaluate().isNotEmpty);
    debugPrint('PDF revision fixture published its separate file');
    final result = await PdfDocument.openFile(target.path);
    try {
      expect(
        (await result.pages.first.loadText())?.fullText,
        contains('Hello Edited Book'),
      );
      expect(
        (await result.pages.last.loadText())?.fullText,
        contains('Hello Technical Book'),
      );
    } finally {
      await result.dispose();
    }
    expect(await retained.readAsBytes(), await original.readAsBytes());
  } finally {
    FileSelectorPlatform.instance = picker;
  }
}

final class _PdfEditionPicker extends FileSelectorPlatform {
  _PdfEditionPicker(this.target);
  final String target;

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    expect(options.suggestedName, 'sample - 修改版.PDF');
    return FileSaveLocation(target);
  }
}

void _pdfWorkPackage() {
  testWidgets('a PDF restored from a work package reopens without the source', (
    tester,
  ) async {
    await _withServices(tester, (services) async {
      final root = services.root.path;
      final bytes = samplePdf();
      final source = await File('$root/original.PDF').writeAsBytes(bytes);
      final archive = File('$root/restorable.zpwork');
      final book = await services.books.importLocal(source);
      final library = services.books.localBooks;
      final token = CancellationToken();
      await library.backupWork(
        book,
        token,
        output: ProtectedBookExport(
          android: false,
          chooseLocation: (_) async => archive.path,
          temporaryDirectory: () async => services.root,
        ),
      );
      await source.delete();
      await library.removeLocalBook(book);
      final managed = library.documentFile(book, 'pdf');
      expect(await managed.exists(), isFalse);
      final preview = await library.previewWork(archive, token);
      expect(preview.original.extension, '.PDF');
      final restored = await library.restoreWork(preview, token);
      expect(restored.id, book.id);
      expect(await managed.readAsBytes(), bytes);
      final reopened = await PdfDocument.openFile(managed.path);
      try {
        expect(reopened.pages, hasLength(2));
        expect(
          (await reopened.pages.first.loadText())!.fullText,
          contains('Hello Technical Book'),
        );
      } finally {
        await reopened.dispose();
      }
    });
  });
}

Future<void> _checkPdfPaperModes(WidgetTester tester) async {
  final viewer = find.byType(PdfViewer);
  final paper = find.ancestor(of: viewer, matching: find.byType(ColorFiltered));
  final original = tester.widget<ColorFiltered>(paper).colorFilter;
  Future<void> choose(String label) async {
    await tester.tap(find.byTooltip('PDF 显示'));
    await tester.pumpAndSettle();
    final item = find.ancestor(
      of: find.text(label),
      matching: find.byWidgetPredicate(
        (widget) => widget is CheckedPopupMenuItem,
      ),
    );
    await tester.tap(item);
    await tester.pumpAndSettle();
  }

  await choose('原色 · 深色背景');
  expect(
    tester.widget<PdfViewer>(viewer).params.backgroundColor,
    const Color(0xFF18191B),
  );
  expect(tester.widget<ColorFiltered>(paper).colorFilter, original);
  await choose('全页反色（含插图与选区）');
  expect(tester.widget<ColorFiltered>(paper).colorFilter, isNot(original));
  await choose('原色');
  expect(tester.widget<ColorFiltered>(paper).colorFilter, original);
}

Future<void> _checkPdfSearchRetention(WidgetTester tester) async {
  await tester.tap(find.byTooltip('阅读菜单'));
  await tester.pumpAndSettle();
  expect(find.byType(TextField), findsNothing);
  await tester.tap(find.byTooltip('阅读菜单'));
  await tester.pumpAndSettle();
  expect(find.widgetWithText(TextField, 'Technical'), findsOneWidget);
  expect(find.text('第 1 条'), findsOneWidget);
  expect(
    tester
        .widget<IconButton>(
          find.byWidgetPredicate(
            (widget) => widget is IconButton && widget.tooltip == '上一个结果',
          ),
        )
        .onPressed,
    isNull,
  );
  await tester.tap(find.byTooltip('下个结果'));
  await _wait(tester, () => find.text('第 2 条').evaluate().isNotEmpty);
  expect(
    tester
        .widget<IconButton>(
          find.byWidgetPredicate(
            (widget) => widget is IconButton && widget.tooltip == '下个结果',
          ),
        )
        .onPressed,
    isNull,
  );
  await tester.tap(find.byTooltip('上一个结果'));
  await _wait(tester, () => find.text('第 1 条').evaluate().isNotEmpty);
}

void _pdfAnchors() {
  testWidgets(
    'PDF restores two page anchors and offers a readable narrow toolbar',
    (tester) async {
      await _withServices(tester, (services) async {
        final file = await File(
          '${services.root.path}/PDF with a long title for a narrow reader.pdf',
        ).writeAsBytes(samplePdf());
        final book = await services.books.importLocal(file);
        final path = services.books.documentFile(book, 'pdf');
        Widget reader({double? width, double scale = 1}) => MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: Center(
              child: SizedBox(width: width, child: child),
            ),
          ),
          home: RichReaderPage(
            repository: services.books,
            book: book,
            file: path,
          ),
        );
        Future<PdfViewerController> open(Widget screen) async {
          await tester.pumpWidget(screen);
          await _wait(
            tester,
            () => find.byTooltip('阅读菜单').evaluate().isNotEmpty,
          );
          await tester.pumpAndSettle();
          return tester.widget<PdfViewer>(find.byType(PdfViewer)).controller!;
        }

        Future<void> close() async {
          await tester.pumpWidget(const SizedBox());
          await tester.pumpAndSettle();
          await services.books.store.entry(book);
        }

        void expectPosition(
          PdfViewerController pdf,
          Offset center,
          double zoom,
        ) {
          expect(pdf.pageNumber, 1);
          expect(pdf.currentZoom, closeTo(zoom, .01));
          expect((pdf.centerPosition - center).distance, lessThan(3));
        }

        var pdf = await open(reader());
        final anchors = <({Offset center, double zoom})>[];
        for (final (y, zoom) in [(270.0, 2.1), (520.0, 2.6)]) {
          final requested = pdf.layout.pageLayouts.first.topLeft.translate(
            300,
            y,
          );
          await pdf.goTo(
            pdf.calcMatrixFor(requested, zoom: zoom),
            duration: Duration.zero,
          );
          await tester.pumpAndSettle();
          final center = pdf.centerPosition;
          expectPosition(pdf, center, zoom);
          anchors.add((center: center, zoom: zoom));
          await _savePdfBookmark(tester);
          await close();
          pdf = await open(reader());
          expectPosition(pdf, center, zoom);
        }
        expect(
          anchors.last.center.dy - anchors.first.center.dy,
          greaterThan(100),
        );
        for (var i = 1; i >= 0; i--) {
          await tester.tap(find.byTooltip('阅读菜单'));
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('书签与笔记'));
          await _wait(tester, () => find.text('第 1 页').evaluate().length == 2);
          await tester.tap(find.text('第 1 页').at(1 - i));
          await tester.pumpAndSettle();
          expectPosition(pdf, anchors[i].center, anchors[i].zoom);
        }
        await close();
        pdf = await open(reader(width: 320, scale: 2));
        expect(pdf.visibleRect.contains(anchors.first.center), isTrue);
        await _checkNarrowPdfToolbar(tester, book.title);
        await close();
      });
    },
  );
}

Future<void> _checkNarrowPdfToolbar(
  WidgetTester tester,
  String bookTitle,
) async {
  await tester.tap(find.byTooltip('阅读菜单'));
  await tester.pumpAndSettle();
  final title = find.descendant(
    of: find.byType(AppBar),
    matching: find.text(bookTitle),
  );
  expect(tester.getSize(title).width, greaterThanOrEqualTo(120));
  await tester.tap(find.byTooltip('更多阅读操作'));
  await tester.pumpAndSettle();
  for (final action in ['目录', '阅读样式', '标注与关联书签']) {
    expect(find.text(action), findsOneWidget);
  }
  expect(tester.takeException(), isNull);
}

Future<void> _savePdfBookmark(WidgetTester tester) async {
  await tester.tap(find.byTooltip('阅读菜单'));
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('书签与笔记'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('记录当前位置'));
  await _wait(tester, () => find.text('第 1 页').evaluate().isNotEmpty);
  tester.state<NavigatorState>(find.byType(Navigator)).pop();
  await tester.pumpAndSettle();
}

void _epubSearchAndContents() {
  testWidgets('EPUB search dismissal restores the chapter and its position', (
    tester,
  ) async {
    await _withServices(tester, (services) async {
      final archive = ZipDecoder().decodeBytes(sampleEpub(paragraphs: 100));
      final manifest = utf8.decode(archive.findFile('OEBPS/book.opf')!.content);
      archive.addFile(
        ArchiveFile.string(
          'OEBPS/book.opf',
          manifest
              .replaceFirst(
                '</manifest>',
                '<item id="b" href="second.xhtml" media-type="application/xhtml+xml"/></manifest>',
              )
              .replaceFirst('</spine>', '<itemref idref="b"/></spine>'),
        ),
      );
      archive.addFile(
        ArchiveFile.string(
          'OEBPS/second.xhtml',
          '<h1>第二章</h1>${'<p>独有正文。</p>' * 850}<p>末尾命中</p>',
        ),
      );
      final file = await File(
        '${services.root.path}/search.epub',
      ).writeAsBytes(ZipEncoder().encode(archive));
      final book = await services.books.importLocal(file);
      final store = services.books.store;
      final entry = (await store.entry(book))!;
      final key = 'rich_position_${book.id}';
      final screen = MaterialApp(
        home: RichReaderPage(
          repository: services.books,
          book: book,
          file: services.books.documentFile(book, 'epub'),
        ),
      );
      await tester.pumpWidget(screen);
      await _waitForEpubPages(tester);
      await tester.tap(find.byTooltip('下一页'));
      await tester.pumpAndSettle();
      final offset = _epubScroll(tester).offset;
      expect(offset, greaterThan(0));
      await _epubSearch(tester, '找不到的关键词');
      await tester.tap(find.byTooltip('收起阅读菜单'));
      await tester.pumpAndSettle();
      expect(_epubScroll(tester).offset, closeTo(offset, 1));
      await _epubSearch(tester, '找不到的关键词');
      await tester.tap(find.byTooltip('下一页'));
      await tester.pumpAndSettle();
      expect(find.textContaining('1/2 章'), findsOneWidget);
      expect(_epubScroll(tester).offset, closeTo(offset, 1));
      await _epubSearch(tester, '末尾命中');
      await tester.tap(find.widgetWithText(ListTile, '第二章'));
      await _wait(tester, () => find.text('1 / 1 项').evaluate().isNotEmpty);
      await _waitForEpubPages(tester);
      expect(find.text('1 / 1 项'), findsOneWidget);
      expect(_epubScroll(tester).offset, greaterThan(0));
      await tester.tap(find.byTooltip('阅读菜单'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('章节目录'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, '第一章'));
      await tester.pumpAndSettle();
      expect(_epubScroll(tester).offset, 0);
      expect((await store.read(key) as Map)['offset'], 0);
      expect((await store.entry(book))!.last, entry.chapters.first.id);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}

Future<void> _epubSearch(WidgetTester tester, String query) async {
  await tester.tap(find.byTooltip('阅读菜单'));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField), query);
  await tester.pump(const Duration(milliseconds: 220));
  await tester.pumpAndSettle();
}

ScrollController _epubScroll(WidgetTester tester) => tester
    .widget<SingleChildScrollView>(
      find.byWidgetPredicate(
        (w) => w is SingleChildScrollView && w.controller != null,
      ),
    )
    .controller!;

void _epubSample() {
  testWidgets(
    'EPUB image and code, vertical text, file above old 12 MiB limit',
    (tester) async {
      await _withServices(tester, (services) async {
        final archive = ZipDecoder().decodeBytes(
          sampleEpub(vertical: true, paragraphs: 30),
        );
        final padding = Uint8List(13 * 1024 * 1024);
        for (var i = 0; i < padding.length; i++) {
          padding[i] = i % 251;
        }
        archive.addFile(
          ArchiveFile('padding.dat', padding.length, padding)
            ..compression = CompressionType.none,
        );
        final bytes = ZipEncoder().encode(archive);
        expect(bytes.length, greaterThan(12 * 1024 * 1024));
        final file = await File(
          '${services.root.path}/vertical.epub',
        ).writeAsBytes(bytes);
        final book = await services.books.importLocal(file);
        expect(readRichEpub(bytes).single.vertical, isTrue);
        final captureKey = GlobalKey();
        final screen = RepaintBoundary(
          key: captureKey,
          child: MaterialApp(
            home: RichReaderPage(
              repository: services.books,
              book: book,
              file: services.books.documentFile(book, 'epub'),
            ),
          ),
        );
        await tester.pumpWidget(screen);
        await _wait(tester, () => find.text('漢').evaluate().isNotEmpty);
        expect(find.text('h\nà\nn'), findsOneWidget);
        await _captureEpub(captureKey, 'vertical');
        await tester.tap(find.byTooltip('下一页'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<HtmlWidget>(find.byType(HtmlWidget).first).html,
          contains('data:image/svg+xml;base64,'),
        );
        await tester.tap(find.byTooltip('下一页'));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('docker run', findRichText: true),
          findsWidgets,
        );
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await tester.pumpWidget(screen);
        await _wait(
          tester,
          () => find
              .textContaining('docker run', findRichText: true)
              .evaluate()
              .isNotEmpty,
        );
        await tester.tap(find.byTooltip('阅读菜单'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('切换横排／竖排'));
        await tester.pumpAndSettle();
        await _checkEpubPaging(tester);
        await _captureEpub(captureKey, 'horizontal');
        await tester.tap(find.byTooltip('下一页'));
        await tester.pumpAndSettle();
        final offset = _epubScroll(tester).offset;
        expect(offset, greaterThan(0));
        await tester.pump(const Duration(seconds: 3));
        final stored = await services.books.store.read(
          'rich_position_${book.id}',
        );
        expect(
          (stored as Map)['offset'],
          closeTo(offset, 1),
          reason: '$stored',
        );
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await tester.pumpWidget(screen);
        await _waitForEpubPages(tester);
        await _wait(
          tester,
          () => (_epubScroll(tester).offset - offset).abs() <= 1,
        );
        expect(_epubScroll(tester).offset, closeTo(offset, 1));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      });
    },
  );
}

Future<void> _checkEpubPaging(WidgetTester tester) async {
  await _waitForEpubPages(tester);
  final scroll = _epubScroll(tester);
  await tester.tap(find.byTooltip('下一页'));
  await tester.pumpAndSettle();
  expect(scroll.offset, greaterThan(0));
  expect(find.byTooltip('目录'), findsNothing);
  await tester.tap(find.byTooltip('上一页'));
  await tester.pumpAndSettle();
  expect(scroll.offset, 0);
}

Future<void> _waitForEpubPages(WidgetTester tester) {
  final view = find.byType(EpubHtmlViewport);
  return _wait(
    tester,
    () =>
        view.evaluate().isNotEmpty &&
        tester.state<EpubHtmlViewportState>(view).pageCount > 1,
  );
}

Future<void> _wait(
  WidgetTester tester,
  bool Function() ready, {
  int attempts = 120,
}) async {
  for (var i = 0; i < attempts && !ready(); i++) {
    await tester.pump(const Duration(milliseconds: 100));
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  expect(
    ready(),
    isTrue,
    reason: tester
        .widgetList<Text>(find.byType(Text))
        .map((w) => w.data)
        .whereType<String>()
        .take(12)
        .join('\n'),
  );
}

Future<void> _withServices(
  WidgetTester tester,
  Future<void> Function(AppServices) run,
) async {
  final parent = Platform.isAndroid
      ? await getTemporaryDirectory()
      : Directory.systemTemp;
  final root = await parent.createTemp('local-reading-formats-');
  final services = AppServices.scoped(root, AppDatabase.memory());
  try {
    await services.settings.load();
    await services.supervision.load();
    await run(services);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await services.close();
    if (Platform.isWindows &&
        const bool.fromEnvironment('PDF_REVISION_ONLY') &&
        const String.fromEnvironment('PROJECT_ROOT').isNotEmpty) {
      debugPrint('Local PDF revision evidence: ${root.path}');
    } else {
      await root.delete(recursive: true);
    }
  }
}

Future<void> _captureEpub(GlobalKey key, String name) async {
  const root = String.fromEnvironment('PROJECT_ROOT');
  if (!Platform.isWindows ||
      root.isEmpty ||
      !const bool.fromEnvironment('CAPTURE_READING_UI')) {
    return;
  }
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final image = await boundary.toImage();
  try {
    final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    await File(
      '$root/build/epub-$name.png',
    ).writeAsBytes(png.buffer.asUint8List());
  } finally {
    image.dispose();
  }
}
