import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/platform/offline_speech_inventory.dart';
import 'package:zero_player/features/books/application/reader_offline_speech.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Android reports its offline speech capability and uses an installed voice when available',
    (tester) async => tester.runAsync(_exerciseDevice),
    skip: !Platform.isAndroid,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

Future<void> _exerciseDevice() async {
  final inventory = await OfflineSpeechInventory.query();
  debugPrint(
    'Android offline speech ${inventory.status.name}, ${inventory.voices.length} voices',
  );
  final reader = ReaderOfflineSpeech();
  final states = <ReaderSpeechStatus>[];
  reader.addListener(() => states.add(reader.status));
  const body = 'This is a local reading test. The second sentence follows.';
  try {
    if (inventory.voices.isEmpty) {
      final requiredMessage = switch (inventory.status) {
        OfflineSpeechStatus.noEngine => '设备没有可用的系统语音引擎',
        OfflineSpeechStatus.noOfflineVoices => '设备没有已安装的离线音色',
        _ => fail(
          'The emulator did not report a valid offline speech inventory',
        ),
      };
      await reader.start(
        body: body,
        start: 0,
        allowed: () => true,
        access: CancellationToken(),
      );
      expect(reader.status, ReaderSpeechStatus.failed);
      expect(reader.message, requiredMessage);
      expect(states, isNot(contains(ReaderSpeechStatus.playing)));
      return;
    }
    final voice =
        inventory.voices
            .where((voice) => voice.language.startsWith('en'))
            .firstOrNull ??
        inventory.voices.first;
    final ranges = <String>[];
    reader.addListener(() {
      final range = reader.range;
      if (reader.status == ReaderSpeechStatus.playing && range != null) {
        ranges.add(body.substring(range.start, range.end));
      }
    });
    await reader
        .start(
          body: body,
          start: 0,
          voice: voice,
          allowed: () => true,
          access: CancellationToken(),
        )
        .timeout(const Duration(seconds: 32));
    expect(
      states,
      containsAllInOrder([
        ReaderSpeechStatus.preparing,
        ReaderSpeechStatus.playing,
        ReaderSpeechStatus.idle,
      ]),
    );
    expect(states, isNot(contains(ReaderSpeechStatus.failed)));
    expect(ranges.toSet(), {
      'This is a local reading test.',
      'The second sentence follows.',
    });
    await _stopDuringOutput(reader, voice, body);
  } finally {
    await reader.stop();
    reader.dispose();
  }
}

Future<void> _stopDuringOutput(
  ReaderOfflineSpeech reader,
  OfflineSpeechVoice voice,
  String body,
) async {
  final access = CancellationToken();
  final stopped = Completer<void>();
  var starts = 0;
  void observe() {
    if (reader.status == ReaderSpeechStatus.playing) {
      starts++;
      access.cancel();
    }
    if (reader.status == ReaderSpeechStatus.idle &&
        starts > 0 &&
        !stopped.isCompleted) {
      stopped.complete();
    }
  }

  reader.addListener(observe);
  try {
    await reader
        .start(
          body: body,
          start: 0,
          voice: voice,
          allowed: () => true,
          access: access,
        )
        .timeout(const Duration(seconds: 20));
    await stopped.future.timeout(const Duration(seconds: 5));
    expect(starts, 1);
    expect(reader.range, isNull);
  } finally {
    reader.removeListener(observe);
  }
}
