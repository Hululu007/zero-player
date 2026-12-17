import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/data/book_mixed_content.dart';
import 'package:zero_player/features/books/presentation/book_image_chapter.dart';

import '../../test_support/legado_illustration_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'paginated Legado text and illustrations stay together on disk',
    checkLegadoIllustrations,
  );

  testWidgets('TEXT style keeps the illustration in its adjoining paragraph', (
    tester,
  ) async {
    final uri = Uri.parse('https://catalogue.fixture.example/inline.png');
    final parts = layoutBookIllustrations([
      const BookTextSegment('前段\n\n图前'),
      BookImageSegment(uri, style: 'TEXT'),
      const BookTextSegment('图后\n\n后段'),
    ]);
    expect(parts, hasLength(3));
    expect(parts.whereType<BookImageSegment>().single.address, uri);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BookImageChapter(
            images: [uri],
            segments: parts,
            loadImage: (_, _) async => illustrationBytes,
            onNext: null,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('前段'), findsOneWidget);
    expect(find.text('后段'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (w) => w is Text && w.textSpan?.toPlainText() == '图前\ufffc图后',
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
