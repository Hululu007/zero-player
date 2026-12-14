import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/platform/offline_speech_inventory.dart';
import 'package:zero_player/features/books/application/reader_offline_speech.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'installed SAPI voice accepts and completes a local sample',
    (tester) async {
      await tester.runAsync(() async {
        final inventory = await OfflineSpeechInventory.query();
        expect(inventory.status, OfflineSpeechStatus.available);
        final english = inventory.voices.firstWhere(
          (voice) => voice.language.startsWith('en'),
        );
        final states = <ReaderSpeechStatus>[];
        final reader = ReaderOfflineSpeech();
        reader.addListener(() => states.add(reader.status));
        try {
          await reader
              .start(
                body: 'This is a local reading test.',
                start: 0,
                voice: english,
                allowed: () => true,
                access: CancellationToken(),
              )
              .timeout(const Duration(seconds: 16));
          expect(
            states,
            containsAllInOrder([
              ReaderSpeechStatus.preparing,
              ReaderSpeechStatus.playing,
              ReaderSpeechStatus.idle,
            ]),
          );
          expect(states, isNot(contains(ReaderSpeechStatus.failed)));
        } finally {
          await reader.stop();
          reader.dispose();
        }
      });
    },
    skip: !Platform.isWindows,
  );
}
