import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/books/epub_revision_test.dart'
    show verifyPublishedEpubRoundTrip;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const path = String.fromEnvironment('PHASE_TWO_PUBLISHED_EPUB_FILE');
  const digest = String.fromEnvironment('PHASE_TWO_PUBLISHED_EPUB_SHA256');
  if (Platform.isWindows) {
    setUpAll(
      () => binding.platformDispatcher.semanticsEnabledTestValue = false,
    );
    tearDownAll(binding.platformDispatcher.clearSemanticsEnabledTestValue);
  }
  testWidgets(
    'the publication shelf restores a published EPUB with the original location absent',
    (tester) => verifyPublishedEpubRoundTrip(tester, File(path), digest),
    skip: !Platform.isWindows || path.isEmpty || digest.isEmpty,
    timeout: const Timeout(Duration(minutes: 4)),
  );
  const manual = String.fromEnvironment('PHASE_TWO_TECHNICAL_EPUB_FILE');
  const manualDigest = String.fromEnvironment(
    'PHASE_TWO_TECHNICAL_EPUB_SHA256',
  );
  testWidgets(
    'the publication shelf retains code samples and restores a technical EPUB without its source',
    (tester) => verifyPublishedEpubRoundTrip(
      tester,
      File(manual),
      manualDigest,
      technical: true,
    ),
    skip: !Platform.isWindows || manual.isEmpty || manualDigest.isEmpty,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
