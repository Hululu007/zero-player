import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';

import 'phase_two_local_excerpt_test.dart' show verifyReaderTlsRevocation;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  testWidgets(
    'reader translation recovers from revoked uploads and interrupted result storage',
    (tester) async {
      final useInput = Platform.isAndroid && !tester.testTextInput.isRegistered;
      if (useInput) tester.testTextInput.register();
      if (Platform.isWindows) {
        binding.platformDispatcher.semanticsEnabledTestValue = false;
      }
      try {
        await verifyReaderTlsRevocation(tester);
      } finally {
        if (useInput) tester.testTextInput.unregister();
        if (Platform.isWindows) {
          binding.platformDispatcher.clearSemanticsEnabledTestValue();
        }
      }
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
