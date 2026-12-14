import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/platform/android_speech_clip.dart';
import 'package:zero_player/features/books/application/reader_local_speech.dart';

import '../../test_support/local_voice_fixture.dart';

final class _ClipSession {
  static const channel = MethodChannel('zero_player/android_speech_background');
  static const output = AndroidSpeechClip();
  final wave = ReaderSpeechClip.fromWave(
    sampleSpeechWave(milliseconds: 700, rate: 24000),
  );
  late CancellationToken token;
  late List<MethodCall> calls;
  late Future<Object?> Function(MethodCall) answer;
  late int started;

  Future<void> play() => output.playWave(
    wave.bytes,
    wave.duration,
    token,
    token.check,
    () => started++,
  );

  _ClipSession() {
    token = CancellationToken();
    calls = [];
    started = 0;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) {
      calls.add(call);
      return answer(call);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }
}

void main() {
  const tick = Duration(milliseconds: 40);
  late _ClipSession session;
  setUp(() => session = _ClipSession());

  testWidgets('the last PCM frame must play before advancing', (tester) async {
    var position = 16799;
    session.answer = (call) async => switch (call.method) {
      'startClip' => true,
      'clipPosition' => position,
      _ => null,
    };
    final pending = session.play();
    await tester.pump();
    final data = session.calls.single.arguments as Map;
    expect(data['rate'], 24000);
    expect(data['channels'], 1);
    expect(data['samples'], Uint8List.sublistView(session.wave.bytes, 44));
    expect(session.started, 1);
    await tester.pump(tick);
    expect(session.calls.last.method, 'clipPosition');
    position++;
    await tester.pump(tick);
    await pending;
    expect(session.calls.map((call) => call.method), [
      'startClip',
      'clipPosition',
      'clipPosition',
      'stopClip',
    ]);
    expect(
      session.calls.skip(1).map((call) => call.arguments),
      everyElement(data['id']),
    );
  });

  testWidgets('revocation beats a delayed completion and stops once', (
    tester,
  ) async {
    final position = Completer<int>();
    session.answer = (call) async => switch (call.method) {
      'startClip' => true,
      'clipPosition' => await position.future,
      _ => null,
    };
    final pending = expectLater(
      session.play(),
      throwsA(isA<RequestCancelled>()),
    );
    await tester.pump();
    await tester.pump(tick);
    final first = session.calls.last.arguments;
    session.token.cancel();
    await tester.pump();
    expect(session.calls.last.method, 'stopClip');
    expect(session.calls.last.arguments, first);
    position.complete(16800);
    await tester.pump();
    await pending;
    expect(session.calls, hasLength(3));
    session.token = CancellationToken();
    final replay = session.play();
    await tester.pump();
    await tester.pump(tick);
    await replay;
    expect(session.calls.last.arguments, isNot(first));
    expect(session.started, 2);
  });

  testWidgets('focus refusal and lost tracks cannot report EOF', (
    tester,
  ) async {
    for (final ready in [false, true]) {
      session.answer = (call) async =>
          call.method == 'startClip' ? ready : null;
      final pending = expectLater(session.play(), throwsFormatException);
      await tester.pump();
      if (ready) await tester.pump(tick);
      await pending;
      expect(session.started, ready ? 1 : 0);
      expect(session.calls.last.method, 'stopClip');
    }
  });

  testWidgets('a cancelled sentence does not reach the device', (tester) async {
    session.token.cancel();
    await expectLater(session.play(), throwsA(isA<RequestCancelled>()));
    expect(session.calls, isEmpty);
    expect(session.started, 0);
  });
}
