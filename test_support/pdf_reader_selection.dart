import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';

Future<void> selectDesktopPdfText(
  WidgetTester tester,
  PdfViewerController viewer,
  String quote, {
  bool vertical = false,
  int pageNumber = 1,
  bool lastOccurrence = false,
}) async {
  final page = viewer.pages[pageNumber - 1];
  final text = await page.loadStructuredText();
  final start = lastOccurrence
      ? text.fullText.lastIndexOf(quote)
      : text.fullText.indexOf(quote);
  expect(start, greaterThanOrEqualTo(0));
  final pageRect = viewer.layout.pageLayouts[pageNumber - 1];
  final first = text.charRects[start].toRectInDocument(
    page: page,
    pageRect: pageRect,
  );
  final last = text.charRects[start + quote.length - 1].toRectInDocument(
    page: page,
    pageRect: pageRect,
  );
  final from = viewer.documentToGlobal(
    vertical
        ? Offset(first.center.dx, first.top + .1)
        : Offset(first.left + .1, first.center.dy),
  )!;
  final to = viewer.documentToGlobal(
    vertical
        ? Offset(last.center.dx, last.bottom - .1)
        : Offset(last.right - .1, last.center.dy),
  )!;
  final viewerRect = tester.getRect(find.byType(PdfViewer));
  expect(viewerRect.contains(from), isTrue);
  expect(viewerRect.contains(to), isTrue);
  final startsAtLineEdge = start == 0 || text.fullText[start - 1] == '\n';
  // Enter the word first so the down event hits text at the line edge.
  final inset = startsAtLineEdge ? 25.0 : -25.0;
  final drag = await tester.startGesture(
    from + (vertical ? Offset(0, inset) : Offset(inset, 0)),
    kind: PointerDeviceKind.mouse,
  );
  await drag.moveTo(from);
  await tester.pump(const Duration(milliseconds: 60));
  await drag.moveTo(Offset.lerp(from, to, .5)!);
  await tester.pump(const Duration(milliseconds: 80));
  await drag.moveTo(to);
  await drag.up();
  await tester.pump();
  expect(
    (await viewer.textSelectionDelegate.getSelectedText()).trim(),
    quote,
    reason: 'Drag from $from to $to within $viewerRect',
  );
  if (find.text('创意改写').evaluate().isEmpty) {
    final context = await tester.startGesture(
      viewer.documentToGlobal(first.center)!,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await context.up();
    await tester.pumpAndSettle();
  }
}
