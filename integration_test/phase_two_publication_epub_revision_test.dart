import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zero_player/features/publications/domain/publication.dart';

import '../test/books/epub_revision_test.dart'
    show
        verifyNestedPublicationEpubExport,
        verifyPublicationEpubEditionRoute,
        verifyPublicationEpubQuestion,
        verifyPublicationQuestionSearch;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'the native publication reader reopens an EPUB revision across nested containers',
    (tester) => verifyNestedPublicationEpubExport(tester, keepEvidence: true),
    skip: !Platform.isWindows,
  );
  testWidgets(
    'the native publication shelf restores an EPUB edition, original, and locked fact',
    (tester) => verifyPublicationEpubEditionRoute(tester, keepEvidence: true),
    skip: !Platform.isWindows,
  );
  testWidgets(
    'the native EPUB reader reviews and cites a publication question',
    verifyPublicationEpubQuestion,
    skip: !Platform.isWindows,
  );
  testWidgets(
    'the native EPUB reader searches and cites another chapter',
    (tester) => verifyPublicationQuestionSearch(tester, PublicationFormat.epub),
    skip: !Platform.isWindows,
  );
}
