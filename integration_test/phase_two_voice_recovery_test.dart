import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';

import 'phase_two_local_voice_test.dart' show verifyNativeVoiceRecovery;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  if (Platform.isWindows) {
    setUpAll(
      () => binding.platformDispatcher.semanticsEnabledTestValue = false,
    );
    tearDownAll(binding.platformDispatcher.clearSemanticsEnabledTestValue);
  }
  for (final azure in [false, true]) {
    testWidgets(
      'the reader resumes only missing ${azure ? "Azure WAV" : "OpenAI PCM"} '
      'and replays offline after reopening the library',
      (tester) => verifyNativeVoiceRecovery(tester, azure: azure),
      timeout: const Timeout(Duration(minutes: 3)),
    );
  }
}
