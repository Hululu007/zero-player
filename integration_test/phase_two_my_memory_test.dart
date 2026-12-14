import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';

import 'phase_two_local_excerpt_test.dart'
    show verifyMyMemoryShortSelection, verifyNativeTranslationFixtures;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  if (Platform.isWindows) {
    setUpAll(
      () => binding.platformDispatcher.semanticsEnabledTestValue = false,
    );
    tearDownAll(binding.platformDispatcher.clearSemanticsEnabledTestValue);
  }
  testWidgets(
    'the reader confirms an anonymous short selection and enforces consent and quota',
    (tester) async {
      final useInput = Platform.isAndroid && !tester.testTextInput.isRegistered;
      if (useInput) tester.testTextInput.register();
      try {
        await verifyMyMemoryShortSelection(tester);
      } finally {
        if (useInput) tester.testTextInput.unregister();
      }
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
  if (const bool.fromEnvironment('PHASE_TWO_TRANSLATION_WORKFLOWS')) {
    testWidgets(
      'the reader and tasks resume offline translation fixtures across three scopes',
      verifyNativeTranslationFixtures,
      timeout: const Timeout(Duration(minutes: 6)),
    );
  }
}
