import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/platform/android_speech_background.dart';
import 'package:zero_player/core/platform/desktop_speech_window.dart';
import 'package:zero_player/features/books/application/reader_offline_speech.dart';

const _channel = MethodChannel('zero_player/platform');
const _androidChannel = MethodChannel('zero_player/android_speech_background');

void main() {
  testWidgets(
    'pausing, stepping and revoking use the current UTF-16 sentence',
    _transportControls,
  );
  testWidgets(
    'a missing language offers feedback and sends no body to speech',
    _missingLanguage,
  );
  testWidgets(
    'new chapter staging waits for the old pause to release native audio',
    _waitForOldChapter,
  );
  testWidgets(
    'the stop timer survives pause, can be cancelled and prevents expired handoffs',
    _scheduledStop,
  );
  testWidgets(
    'an admitted departure keeps the utterance and follows independent content access',
    _departedSpeech,
  );
  testWidgets(
    'a page closed during departure verification cannot leave an audio session behind',
    _cancelledDeparture,
  );
  testWidgets(
    'a chapter revision during departure verification keeps control in the reader',
    _revisionDuringDeparture,
  );
  testWidgets(
    'a stopped speech request cannot take audio from a later player',
    _staleAudioHandoff,
  );
  testWidgets(
    'a watched desktop keeps hidden speech until the current session is blocked',
    (tester) => _desktopHiddenSpeech(tester, 'ready'),
  );
  testWidgets(
    'a desktop with no session watch stops detached speech on concealment',
    (tester) => _desktopHiddenSpeech(tester, 'unavailable'),
  );
  testWidgets(
    'Android background admission follows only the explicit session',
    _androidDetachedSpeech,
  );
  testWidgets(
    'pausing releases the Android service and resuming keeps the sentence',
    _androidPauseResume,
  );
  testWidgets(
    'private Android speech leaves its page within the app and stops outside it',
    _androidPrivateSpeech,
  );
  testWidgets(
    'closing the reader during Android service startup releases the old request',
    _androidCancelledStart,
  );
  testWidgets(
    'Android service refusal keeps in-app controls and stops outside the app',
    _androidDeniedStart,
  );
  testWidgets(
    'a native status arriving before the Android callback preserves the stop reason',
    _androidStatusBeforeCallback,
  );
  testWidgets(
    'a queued sentence waits for speech start and stops when the engine stalls',
    _waitForNativeSentenceStart,
  );
}

Future<void> _waitForNativeSentenceStart(WidgetTester tester) async {
  const body = 'First 😊. Next sentence.';
  final spoken = <String>[];
  final stopped = <Object?>[];
  var nativeStatus = 'preparing';
  _backgroundVoice(
    tester,
    (call) {
      spoken.add((call.arguments as Map)['text'] as String);
      nativeStatus = 'preparing';
      return true;
    },
    status: (_) => nativeStatus,
    stop: stopped.add,
  );
  final player = ReaderOfflineSpeech(now: tester.binding.clock.now);
  addTearDown(player.dispose);
  final playing = player.start(
    body: body,
    start: 0,
    allowed: () => true,
    access: CancellationToken(),
    voice: (id: 'en', name: 'Installed', language: 'en-US'),
  );
  await tester.pump();
  expect(spoken, ['First 😊.']);
  expect(player.status, ReaderSpeechStatus.preparing);

  nativeStatus = 'speaking';
  await tester.pump(const Duration(milliseconds: 150));
  expect(player.status, ReaderSpeechStatus.playing);
  expect(body.substring(player.range!.start, player.range!.end), 'First 😊.');

  nativeStatus = 'complete';
  await tester.pump(const Duration(milliseconds: 150));
  expect(spoken, ['First 😊.', 'Next sentence.']);
  expect(player.status, ReaderSpeechStatus.preparing);
  expect(stopped, isEmpty);

  await tester.pump(const Duration(seconds: 9));
  await playing;
  expect(player.status, ReaderSpeechStatus.failed);
  expect(player.message, '系统语音长时间未开始，已停止朗读');
  expect(player.range, isNull);
  expect(stopped, hasLength(1));
}

Future<void> _androidDetachedSpeech(WidgetTester tester) async {
  final native = _AndroidBackgroundFixture(tester);
  final rules = ValueNotifier(true);
  final page = CancellationToken();
  final player = ReaderOfflineSpeech(
    androidBackground: AndroidSpeechBackground(),
  );
  addTearDown(rules.dispose);
  addTearDown(player.dispose);
  final play = _startAndroidVoice(player, page, rules);
  await tester.pump();
  expect(native.starts, isEmpty);
  expect(native.spoken, hasLength(1));
  expect(await player.continueAway(page), isTrue);
  final lease = native.starts.single;
  final id = lease['id'] as String;
  expect(lease, {'id': id, 'utterance': native.spoken.single['id']});
  page.cancel();
  player.didChangeAppLifecycleState(AppLifecycleState.hidden);
  player.didChangeAppLifecycleState(AppLifecycleState.paused);
  expect(player.playing, isTrue);
  native.finished = native.spoken.single['id'];
  await tester.pump(const Duration(milliseconds: 150));
  expect(native.spoken.last['text'], 'Next sentence.');
  expect(native.spoken.last['background'], id);
  await native.end('stale', 'deviceLock');
  expect(player.playing, isTrue);
  await native.end(id, 'audioFocus');
  await tester.pump(const Duration(milliseconds: 150));
  await play;
  expect(player.interruption, ReaderSpeechInterruption.audioFocus);
  expect(player.status, ReaderSpeechStatus.idle);
  expect(native.released, [id]);
  expect(native.stopped, [native.spoken.last['id']]);
}

Future<void> _androidPauseResume(WidgetTester tester) async {
  final native = _AndroidBackgroundFixture(tester);
  final rules = ValueNotifier(true);
  final page = CancellationToken();
  final player = ReaderOfflineSpeech(
    androidBackground: AndroidSpeechBackground(),
  );
  addTearDown(rules.dispose);
  addTearDown(player.dispose);
  await _startAndroidVoice(player, page, rules, paused: true);
  expect(await player.continueAway(page), isTrue);
  expect(native.starts, isEmpty);
  final first = player.resume();
  await tester.pump();
  final old = native.starts.single['id'] as String;
  final range = player.range;
  await player.pause();
  expect(player.range, range);
  expect(native.released, [old]);
  await tester.pump(const Duration(milliseconds: 150));
  await first;
  final second = player.resume();
  await tester.pump();
  final next = native.starts.last['id'] as String;
  expect(next, isNot(old));
  expect(native.spoken.last['background'], next);
  expect(player.range, range);
  await native.end(old, 'deviceLock');
  expect(player.playing, isTrue);
  await native.end(next, 'deviceLock');
  await tester.pump(const Duration(milliseconds: 150));
  await second;
  expect(player.interruption, ReaderSpeechInterruption.deviceLock);
  expect(native.released, [old, next]);
}

Future<void> _androidPrivateSpeech(WidgetTester tester) async {
  final native = _AndroidBackgroundFixture(tester);
  final rules = ValueNotifier(true);
  final page = CancellationToken();
  final player = ReaderOfflineSpeech(
    androidBackground: AndroidSpeechBackground(),
  );
  addTearDown(rules.dispose);
  addTearDown(player.dispose);
  final play = _startAndroidVoice(player, page, rules, isPrivate: true);
  await tester.pump();
  expect(await player.continueAway(page), isTrue);
  expect(player.title, '私密朗读');
  expect(native.starts, isEmpty);
  player.didChangeAppLifecycleState(AppLifecycleState.paused);
  await tester.pump(const Duration(milliseconds: 150));
  await play;
  expect(player.status, ReaderSpeechStatus.idle);
  expect(player.interruption, ReaderSpeechInterruption.appBackground);
  expect(native.spoken, hasLength(1));
  expect(native.stopped, hasLength(1));
}

Future<void> _androidCancelledStart(WidgetTester tester) async {
  final reply = Completer<bool>();
  final native = _AndroidBackgroundFixture(tester, start: () => reply.future);
  final rules = ValueNotifier(true);
  final page = CancellationToken();
  final player = ReaderOfflineSpeech(
    androidBackground: AndroidSpeechBackground(),
  );
  addTearDown(rules.dispose);
  addTearDown(player.dispose);
  final play = _startAndroidVoice(player, page, rules);
  await tester.pump();
  final departure = expectLater(
    player.continueAway(page),
    throwsA(isA<RequestCancelled>()),
  );
  await tester.pump();
  page.cancel();
  reply.complete(true);
  await tester.pump(const Duration(milliseconds: 150));
  await Future.wait([play, departure]);
  expect(native.released, [native.starts.single['id']]);
  expect(player.status, ReaderSpeechStatus.idle);
  expect(player.active, isFalse);
}

Future<void> _androidDeniedStart(WidgetTester tester) async {
  final native = _AndroidBackgroundFixture(tester, start: () => false);
  final rules = ValueNotifier(true);
  final page = CancellationToken();
  final player = ReaderOfflineSpeech(
    androidBackground: AndroidSpeechBackground(),
  );
  addTearDown(rules.dispose);
  addTearDown(player.dispose);
  final play = _startAndroidVoice(player, page, rules);
  await tester.pump();
  expect(await player.continueAway(page), isTrue);
  expect(player.active, isTrue);
  expect(native.released, [native.starts.single['id']]);
  player.didChangeAppLifecycleState(AppLifecycleState.paused);
  await tester.pump(const Duration(milliseconds: 150));
  await play;
  expect(player.interruption, ReaderSpeechInterruption.appBackground);
  expect(native.stopped, [native.spoken.single['id']]);
}

Future<void> _androidStatusBeforeCallback(WidgetTester tester) async {
  final native = _AndroidBackgroundFixture(tester);
  final rules = ValueNotifier(true);
  final page = CancellationToken();
  final player = ReaderOfflineSpeech(
    androidBackground: AndroidSpeechBackground(),
  );
  addTearDown(rules.dispose);
  addTearDown(player.dispose);
  final play = _startAndroidVoice(player, page, rules);
  await tester.pump();
  expect(await player.continueAway(page), isTrue);
  final id = native.starts.single['id'] as String;
  native.terminal = 'deviceLock';
  player.didChangeAppLifecycleState(AppLifecycleState.inactive);
  await tester.pump(const Duration(milliseconds: 150));
  await play;
  await native.end(id, 'service');
  expect(player.status, ReaderSpeechStatus.idle);
  expect(player.interruption, ReaderSpeechInterruption.deviceLock);
  expect(native.spoken, hasLength(1));
}

Future<void> _startAndroidVoice(
  ReaderOfflineSpeech player,
  CancellationToken page,
  ValueNotifier<bool> rules, {
  bool paused = false,
  bool isPrivate = false,
}) => player.start(
  body: 'First sentence. Next sentence.',
  start: 0,
  allowed: () => !page.isCancelled,
  access: page,
  voice: (id: 'en', name: 'Installed', language: 'en-US'),
  startPaused: paused,
  departure: ReaderSpeechDeparture(
    () => !page.isCancelled,
    (_) async => (
      title: isPrivate ? '私密朗读' : 'Offline novel',
      isPrivate: isPrivate,
      location: (bookId: 'book', chapterId: 'chapter', edition: null),
      allowed: () => rules.value,
      rules: rules,
      revisions: const Stream<void>.empty(),
      verify: (_) async {},
    ),
  ),
);

final class _AndroidBackgroundFixture {
  _AndroidBackgroundFixture(
    WidgetTester tester, {
    FutureOr<bool> Function()? start,
  }) : messenger = tester.binding.defaultBinaryMessenger {
    messenger.setMockMethodCallHandler(_androidChannel, (call) async {
      if (call.method == 'start') {
        starts.add(Map<Object?, Object?>.of(call.arguments as Map));
        return start == null ? true : await start();
      }
      if (call.method == 'release') released.add(call.arguments);
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(_androidChannel, null),
    );
    _backgroundVoice(
      tester,
      (call) {
        spoken.add(Map<Object?, Object?>.of(call.arguments as Map));
        return true;
      },
      status: (id) => terminal ?? (id == finished ? 'complete' : 'speaking'),
      stop: stopped.add,
    );
  }

  final TestDefaultBinaryMessenger messenger;
  final starts = <Map<Object?, Object?>>[];
  final spoken = <Map<Object?, Object?>>[];
  final stopped = <Object?>[];
  final released = <Object?>[];
  Object? finished;
  String? terminal;

  Future<void> end(String id, String reason) => messenger.handlePlatformMessage(
    _androidChannel.name,
    _androidChannel.codec.encodeMethodCall(
      MethodCall('ended', {'id': id, 'reason': reason}),
    ),
    null,
  );
}

Future<void> _desktopHiddenSpeech(
  WidgetTester tester,
  String watchStatus,
) async {
  const windowChannel = MethodChannel('zero_player/desktop_speech_window');
  final messenger = tester.binding.defaultBinaryMessenger;
  final released = <Object?>[];
  int? watchId;
  messenger.setMockMethodCallHandler(windowChannel, (call) async {
    if (call.method == 'watch') {
      watchId = call.arguments as int;
      return watchStatus;
    }
    if (call.method == 'release') released.add(call.arguments);
    return null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(windowChannel, null));
  var nativeStops = 0;
  _backgroundVoice(tester, (_) => true, stop: (_) => nativeStops++);
  final player = ReaderOfflineSpeech(desktopWindow: DesktopSpeechWindow());
  final page = CancellationToken();
  final rules = ValueNotifier(true);
  addTearDown(rules.dispose);
  addTearDown(player.dispose);
  final playing = player.start(
    body: 'A sentence for the desktop.',
    start: 0,
    allowed: () => !page.isCancelled,
    access: page,
    voice: (id: 'en', name: 'Installed', language: 'en-US'),
    departure: ReaderSpeechDeparture(
      () => !page.isCancelled,
      (_) async => (
        title: 'Offline novel',
        isPrivate: false,
        location: (bookId: 'book', chapterId: 'chapter', edition: null),
        allowed: () => rules.value,
        rules: rules,
        revisions: const Stream<void>.empty(),
        verify: (_) async {},
      ),
    ),
  );
  await tester.pump();
  expect(await player.continueAway(page), isTrue);
  page.cancel();
  expect(watchId, isNotNull);
  player.didChangeAppLifecycleState(AppLifecycleState.inactive);
  player.didChangeAppLifecycleState(AppLifecycleState.hidden);
  if (watchStatus == 'ready') {
    expect(player.playing, isTrue);
    expect(released, isEmpty);
    Future<void> block(int id) => messenger.handlePlatformMessage(
      windowChannel.name,
      windowChannel.codec.encodeMethodCall(MethodCall('blocked', id)),
      null,
    );
    await block(watchId! + 1);
    expect(player.playing, isTrue);
    await block(watchId!);
    expect(player.interruption, ReaderSpeechInterruption.desktopSession);
  } else {
    expect(player.interruption, ReaderSpeechInterruption.appBackground);
  }
  await tester.pump(const Duration(milliseconds: 150));
  await playing;
  expect(player.status, ReaderSpeechStatus.idle);
  expect(player.active, isFalse);
  expect(released, [watchId]);
  expect(nativeStops, 1);
}

Future<void> _staleAudioHandoff(WidgetTester tester) async {
  var handoffs = 0, nativeStarts = 0;
  final queue = Completer<void>();
  _backgroundVoice(tester, (_) {
    nativeStarts++;
    return true;
  });
  final player = ReaderOfflineSpeech(
    takeAudio: (current) async {
      await queue.future;
      if (current()) handoffs++;
    },
  );
  addTearDown(player.dispose);
  final access = CancellationToken();
  final pending = player.start(
    body: 'Waiting sentence.',
    start: 0,
    allowed: () => !access.isCancelled,
    access: access,
    voice: (id: 'en', name: 'Installed', language: 'en-US'),
  );
  await tester.pump();
  expect(player.status, ReaderSpeechStatus.preparing);
  access.cancel();
  queue.complete();
  await tester.pump();
  await pending;
  expect(player.status, ReaderSpeechStatus.idle);
  expect(handoffs, 0);
  expect(nativeStarts, 0);
}

Future<void> _departedSpeech(WidgetTester tester) async {
  const location = (bookId: 'book', chapterId: 'chapter', edition: null);
  final spoken = <String>[];
  final stopped = <Object?>[];
  String? currentVoiceId;
  String? finished;
  _backgroundVoice(
    tester,
    (call) {
      final arguments = call.arguments as Map;
      spoken.add(arguments['text'] as String);
      currentVoiceId = arguments['id'] as String;
      return true;
    },
    status: (id) => id == finished ? 'complete' : 'speaking',
    stop: stopped.add,
  );
  final player = ReaderOfflineSpeech(now: tester.binding.clock.now);
  final rules = ValueNotifier(true);
  final revisions = StreamController<void>.broadcast();
  final verifiedRevision = Completer<void>();
  addTearDown(revisions.close);
  addTearDown(rules.dispose);
  addTearDown(player.dispose);
  addTearDown(() {
    if (!verifiedRevision.isCompleted) verifiedRevision.complete();
  });
  final page = CancellationToken();
  var verified = 0;
  final playing = player.start(
    body: 'First sentence. Second sentence.',
    start: 0,
    allowed: () => !page.isCancelled,
    access: page,
    voice: (id: 'en', name: 'Installed', language: 'en-US'),
    departure: ReaderSpeechDeparture(() => !page.isCancelled, (active) async {
      active.check();
      return (
        title: 'Offline novel',
        isPrivate: false,
        location: location,
        allowed: () => rules.value,
        rules: rules,
        revisions: revisions.stream,
        verify: (token) async {
          token.check();
          if (++verified > 1) await verifiedRevision.future;
          token.check();
        },
      );
    }),
  );
  await tester.pump();
  expect(spoken, ['First sentence.']);
  player.setStopAfter(const Duration(minutes: 15));
  final deadline = player.stopAt;
  expect(await player.continueAway(page), isTrue);
  page.cancel();
  player.readerOpened(location);
  await tester.pump();
  expect(player.active && player.playing, isTrue);
  expect(player.owns(page), isFalse);
  expect(player.stopAt, deadline);
  expect(spoken, ['First sentence.']);
  expect(stopped, isEmpty);
  revisions.add(null);
  await tester.pump();
  expect(verified, 2);
  expect(player.active, isTrue);

  finished = currentVoiceId;
  await tester.pump(const Duration(milliseconds: 150));
  expect(spoken, ['First sentence.']);
  verifiedRevision.complete();
  await tester.pump();
  expect(spoken, ['First sentence.', 'Second sentence.']);
  rules.value = false;
  await tester.pump(const Duration(milliseconds: 150));
  await playing;
  expect(player.status, ReaderSpeechStatus.idle);
  expect(player.interruption, ReaderSpeechInterruption.access);
  expect(player.title, isEmpty);
  expect(player.stopAt, isNull);
  expect(stopped, hasLength(1));
}

Future<void> _cancelledDeparture(WidgetTester tester) async {
  _backgroundVoice(tester, (_) => true);
  final player = ReaderOfflineSpeech();
  final page = CancellationToken();
  final release = Completer<void>();
  final rules = ValueNotifier(true);
  addTearDown(player.dispose);
  addTearDown(rules.dispose);
  final playing = player.start(
    body: 'First sentence.',
    start: 0,
    allowed: () => !page.isCancelled,
    access: page,
    voice: (id: 'en', name: 'Installed', language: 'en-US'),
    departure: ReaderSpeechDeparture(() => !page.isCancelled, (_) async {
      await release.future;
      return (
        title: 'Closed chapter',
        isPrivate: false,
        location: (bookId: 'book', chapterId: 'chapter', edition: null),
        allowed: () => true,
        rules: rules,
        revisions: const Stream<void>.empty(),
        verify: (_) async {},
      );
    }),
  );
  await tester.pump();
  final leaving = expectLater(
    player.continueAway(page),
    throwsA(isA<RequestCancelled>()),
  );
  await tester.pump();
  page.cancel();
  release.complete();
  await tester.pump(const Duration(milliseconds: 150));
  await Future.wait([playing, leaving]);
  expect(player.active, isFalse);
  expect(player.status, ReaderSpeechStatus.idle);
}

Future<void> _revisionDuringDeparture(WidgetTester tester) async {
  final player = ReaderOfflineSpeech();
  final page = CancellationToken();
  final rules = ValueNotifier(true);
  final revisions = StreamController<void>.broadcast();
  final checking = Completer<void>();
  final release = Completer<void>();
  addTearDown(revisions.close);
  addTearDown(rules.dispose);
  addTearDown(player.dispose);
  await player.start(
    body: 'Saved sentence.',
    start: 0,
    allowed: () => true,
    access: page,
    startPaused: true,
    departure: ReaderSpeechDeparture(
      () => true,
      (_) async => (
        title: 'Offline novel',
        isPrivate: false,
        location: (bookId: 'book', chapterId: 'chapter', edition: null),
        allowed: () => true,
        rules: rules,
        revisions: revisions.stream,
        verify: (active) async {
          checking.complete();
          await release.future;
          active.check();
        },
      ),
    ),
  );
  final leaving = expectLater(player.continueAway(page), throwsFormatException);
  await checking.future;
  revisions.add(null);
  await tester.pump();
  release.complete();
  await leaving;
  expect(player.active, isFalse);
  expect(player.owns(page), isTrue);
  expect(player.status, ReaderSpeechStatus.paused);
}

void _backgroundVoice(
  WidgetTester tester,
  bool Function(MethodCall) speak, {
  String Function(Object?)? status,
  void Function(Object?)? stop,
}) {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_channel, (call) async {
    switch (call.method) {
      case 'offlineSpeechSpeak':
        return speak(call);
      case 'offlineSpeechStatus':
        return status?.call(call.arguments) ?? 'speaking';
      case 'offlineSpeechStop':
        stop?.call(call.arguments);
    }
    return null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
}

Future<void> _scheduledStop(WidgetTester tester) async {
  final spoken = <String>[];
  var stops = 0;
  var completed = false;
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_channel, (call) async {
    if (call.method == 'offlineSpeechSpeak') {
      spoken.add((call.arguments as Map)['text'] as String);
      return true;
    }
    if (call.method == 'offlineSpeechStatus') return 'speaking';
    if (call.method == 'offlineSpeechStop') stops++;
    return null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
  final player = ReaderOfflineSpeech(now: tester.binding.clock.now);
  addTearDown(player.dispose);
  Future<void> start(String body, {DateTime? stopAt}) => player.start(
    body: body,
    start: 0,
    voice: (id: 'en', name: 'Installed', language: 'en-US'),
    allowed: () => true,
    access: CancellationToken(),
    stopAt: stopAt,
    onComplete: () => completed = true,
  );

  final first = start('First chapter.');
  await tester.pump();
  player.setStopAfter(const Duration(seconds: 3));
  final initialDeadline = player.stopAt;
  await player.pause();
  await tester.pump(const Duration(seconds: 1));
  expect(player.stopAt, initialDeadline);
  final resumed = player.resume();
  await tester.pump();
  expect(spoken, ['First chapter.', 'First chapter.']);
  player.setStopAfter(null);
  await tester.pump(const Duration(seconds: 3));
  expect(player.status, ReaderSpeechStatus.playing);
  expect(stops, 1);
  expect(player.stopAt, isNull);

  player.setStopAfter(const Duration(seconds: 1));
  final deadline = player.stopAt!;
  await tester.pump(const Duration(seconds: 1));
  expect(player.status, ReaderSpeechStatus.idle);
  expect(player.range, isNull);
  expect(stops, 2);
  expect(completed, isFalse);
  await start('An expired next chapter.', stopAt: deadline);
  await tester.pump(const Duration(milliseconds: 150));
  await Future.wait([first, resumed]);
  expect(spoken, ['First chapter.', 'First chapter.']);
  expect(player.status, ReaderSpeechStatus.idle);
  expect(player.stopAt, isNull);
}

Future<void> _waitForOldChapter(WidgetTester tester) async {
  final release = Completer<void>();
  final spoken = <String>[];
  var stops = 0;
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_channel, (call) async {
    if (call.method == 'offlineSpeechStop') {
      if (stops++ == 0) await release.future;
      return null;
    }
    if (call.method == 'offlineSpeechSpeak') {
      spoken.add((call.arguments as Map)['text'] as String);
      return true;
    }
    if (call.method == 'offlineSpeechStatus') return 'speaking';
    return {
      'status': 'available',
      'voices': [
        {'id': 'en', 'name': 'Installed', 'language': 'en-US'},
      ],
    };
  });
  addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
  final player = ReaderOfflineSpeech();
  addTearDown(player.dispose);
  final first = player.start(
    body: 'First chapter.',
    start: 0,
    allowed: () => true,
    access: CancellationToken(),
  );
  await tester.pump();
  final pausing = player.pause();
  await tester.pump();
  expect(player.status, ReaderSpeechStatus.paused);
  expect(stops, 1);
  final next = CancellationToken();
  final handoff = player.start(
    body: 'The next chapter 🙂.',
    start: 0,
    allowed: () => !next.isCancelled,
    access: next,
    startPaused: true,
  );
  await tester.pump(const Duration(milliseconds: 160));
  expect(player.owns(next), isFalse);
  expect(spoken, ['First chapter.']);

  release.complete();
  await tester.pump();
  await Future.wait([first, pausing, handoff]);
  expect(player.owns(next), isTrue);
  expect(player.status, ReaderSpeechStatus.paused);
  expect(spoken, ['First chapter.']);
  final resumed = player.resume();
  await tester.pump();
  expect(spoken, ['First chapter.', 'The next chapter 🙂.']);
  next.cancel();
  await tester.pump(const Duration(milliseconds: 160));
  await resumed;
  expect(player.status, ReaderSpeechStatus.idle);
}

Future<void> _transportControls(WidgetTester tester) async {
  const body = 'First 😊. Second sentence.';
  final calls = <MethodCall>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_channel, (call) async {
    calls.add(call);
    return switch (call.method) {
      'offlineSpeechInventory' => {
        'status': 'available',
        'voices': [
          {'id': 'local', 'name': 'Installed', 'language': 'en-US'},
        ],
      },
      'offlineSpeechSpeak' => true,
      'offlineSpeechStatus' => 'speaking',
      'offlineSpeechStop' => null,
      _ => throw MissingPluginException(),
    };
  });
  addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
  final token = CancellationToken();
  var audioRequests = 0;
  final player = ReaderOfflineSpeech(
    takeAudio: (current) async {
      if (current()) audioRequests++;
    },
  );
  addTearDown(player.dispose);
  final running = player.start(
    body: body,
    start: 0,
    allowed: () => true,
    access: token,
  );
  await tester.pump();
  expect(player.status, ReaderSpeechStatus.playing);
  expect(body.substring(player.range!.start, player.range!.end), 'First 😊.');
  expect(
    calls
        .where((call) => call.method == 'offlineSpeechSpeak')
        .single
        .arguments['text'],
    'First 😊.',
  );
  player.setHighlight(false);
  expect(player.follow, isTrue);
  player.setFollow(false);
  player.setHighlight(true);
  expect(player.follow, isFalse);

  await player.pause();
  expect(player.status, ReaderSpeechStatus.paused);
  await player.step(1);
  expect(
    body.substring(player.range!.start, player.range!.end),
    'Second sentence.',
  );
  await tester.pump(const Duration(milliseconds: 160));
  await running;
  final resumed = player.resume();
  await tester.pump();
  expect(audioRequests, 2);
  expect(
    calls
        .where((call) => call.method == 'offlineSpeechSpeak')
        .last
        .arguments['text'],
    'Second sentence.',
  );
  token.cancel();
  await tester.pump(const Duration(milliseconds: 160));
  await resumed;
  expect(player.status, ReaderSpeechStatus.idle);
  expect(player.range, isNull);
  expect(
    calls.where((call) => call.method == 'offlineSpeechStop'),
    hasLength(2),
  );
}

Future<void> _missingLanguage(WidgetTester tester) async {
  final calls = <String>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_channel, (call) async {
    calls.add(call.method);
    return {
      'status': 'available',
      'voices': [
        {'id': 'en', 'name': 'Installed', 'language': 'en-US'},
      ],
    };
  });
  addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
  final player = ReaderOfflineSpeech();
  addTearDown(player.dispose);
  await player.start(
    body: '离线朗读。',
    start: 0,
    allowed: () => true,
    access: CancellationToken(),
  );
  expect(player.status, ReaderSpeechStatus.failed);
  expect(player.message, contains('离线音色'));
  expect(calls, ['offlineSpeechInventory']);
}
