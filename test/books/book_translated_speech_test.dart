import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/application/reader_local_speech.dart';
import 'package:zero_player/features/books/application/reader_offline_speech.dart';
import 'package:zero_player/features/books/application/reader_speech_clip_output.dart';
import 'package:zero_player/features/books/presentation/book_translated_speech_page.dart';
import 'package:zero_player/features/books/presentation/reader_pagination.dart';
import 'package:zero_player/features/books/presentation/reader_style.dart';
import 'package:zero_player/features/playback/domain/player_engine.dart';
import 'package:zero_player/media/cache/segment_store.dart';
import 'package:zero_player/media/gateway/offline_server.dart';

import '../../test_support/fake_player_engine.dart';
import '../../test_support/local_voice_fixture.dart';

void main() {
  testWidgets(
    'translated speech defaults to the translation and alternates installed languages',
    _translatedSpeech,
  );
  testWidgets(
    'local sentence clips follow the chosen bilingual order and stop on withdrawal',
    _translatedLocalSpeech,
  );
  testWidgets(
    'scrolling in the speech page moves the start away from the entry paragraph',
    _startAfterScroll,
  );
  testWidgets(
    'the stop menu keeps playing and the deadline survives changing bilingual order',
    _translatedTimerHandoff,
  );
  testWidgets(
    'revocation while stopping the old audio discards the bilingual chapter turn',
    _cancelChapterTurn,
  );
}

List<MethodCall> _mockInstalledVoices(
  WidgetTester tester,
  bool Function() complete, {
  Future<void> Function()? stop,
}) {
  final calls = <MethodCall>[];
  const channel = MethodChannel('zero_player/platform');
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    calls.add(call);
    if (call.method == 'offlineSpeechStop') {
      await stop?.call();
      return null;
    }
    return switch (call.method) {
      'offlineSpeechInventory' => {
        'status': 'available',
        'voices': [
          {'id': 'english', 'name': 'English', 'language': 'en-US'},
          {'id': 'chinese', 'name': 'Chinese', 'language': 'zh-CN'},
        ],
      },
      'offlineSpeechSpeak' => true,
      'offlineSpeechStatus' => complete() ? 'complete' : 'speaking',
      _ => throw MissingPluginException(),
    };
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  return calls;
}

Future<void> _cancelChapterTurn(WidgetTester tester) async {
  final release = Completer<void>();
  final calls = _mockInstalledVoices(
    tester,
    () => false,
    stop: () => release.future,
  );
  final speech = ReaderOfflineSpeech();
  final allowed = ValueNotifier(true);
  addTearDown(speech.dispose);
  addTearDown(allowed.dispose);
  final outcomes = <BilingualSpeechChapterTurn?>[];
  await _openTranslatedSpeech(
    tester,
    speech,
    allowed,
    title: '双语换章夹具',
    blocks: const [(original: 'Original.', translated: '译文。')],
    neighbors: (previous: false, next: true),
    onClose: outcomes.add,
  );
  try {
    await tester.tap(find.text('开始朗读'));
    await tester.pump();
    expect(speech.status, ReaderSpeechStatus.playing);
    await tester.tap(find.byTooltip('朗读下一章'));
    await tester.pump();
    expect(
      calls.where((call) => call.method == 'offlineSpeechStop'),
      hasLength(1),
    );
    expect(outcomes, isEmpty);
    allowed.value = false;
    await tester.pumpAndSettle();
    expect(outcomes, [null]);
    allowed.value = true;
    release.complete();
    await tester.pump(const Duration(milliseconds: 150));
    expect(speech.status, ReaderSpeechStatus.idle);
    expect(outcomes, [null]);
    expect(
      calls.where((call) => call.method == 'offlineSpeechSpeak'),
      hasLength(1),
    );
  } finally {
    if (!release.isCompleted) release.complete();
  }
}

Future<void> _translatedSpeech(WidgetTester tester) async {
  var completed = false;
  final calls = _mockInstalledVoices(tester, () => completed);
  final speech = ReaderOfflineSpeech();
  final allow = ValueNotifier(true);
  addTearDown(speech.dispose);
  addTearDown(allow.dispose);
  const earlierOriginal = 'First panel.';
  const earlierTranslation = '选段之前。';
  const original = 'Original 😊.';
  const translated = '译文。';
  await _openTranslatedSpeech(
    tester,
    speech,
    allow,
    title: '本机朗读夹具',
    blocks: const [
      (original: earlierOriginal, translated: earlierTranslation),
      (original: original, translated: translated),
    ],
    initialBlock: 1,
  );
  final viewport = find.byType(ReaderViewport);
  expect(
    tester.widget<ReaderViewport>(viewport).text,
    '$earlierTranslation\n\n$translated',
  );
  await tester.tap(find.text('开始朗读'));
  await tester.pump();
  Iterable<dynamic> picked(String field) => calls
      .where((call) => call.method == 'offlineSpeechSpeak')
      .map((call) => (call.arguments as Map)[field]);
  expect(picked('text'), [translated]);
  expect(picked('voice'), ['chinese']);
  expect(
    tester.widget<ReaderViewport>(viewport).highlight,
    const TextRange(
      start: earlierTranslation.length + 2,
      end: earlierTranslation.length + 2 + translated.length,
    ),
  );

  await tester.tap(find.byTooltip('句级高亮'));
  await tester.pump();
  expect(tester.widget<ReaderViewport>(viewport).highlight, isNull);
  expect(speech.follow, isTrue);
  await tester.tap(find.text('原译按段交替'));
  await tester.pump(const Duration(milliseconds: 150));
  expect(
    tester.widget<ReaderViewport>(viewport).text,
    '$earlierOriginal\n\n$earlierTranslation\n\n$original\n\n$translated',
  );
  await tester.tap(find.text('开始朗读'));
  await tester.pump();
  expect(picked('voice').last, 'english');
  expect(
    speech.range?.start,
    earlierOriginal.length + earlierTranslation.length + 4,
  );
  completed = true;
  await tester.pump(const Duration(milliseconds: 150));
  expect(picked('voice'), ['chinese', 'english', 'chinese']);
  expect(picked('text'), [translated, original, translated]);

  allow.value = false;
  await tester.pumpAndSettle();
  expect(find.text('本机朗读夹具'), findsNothing);
  expect(tester.takeException(), isNull);
}

Future<void> _translatedLocalSpeech(WidgetTester tester) async {
  final (root, gateway) = (await tester.runAsync(() async {
    final root = await Directory.systemTemp.createTemp('bilateral-speech-');
    final gateway = OfflineServer(SegmentStore(root));
    final start = await gateway.openAudioBytes(sampleSpeechWave());
    start.close();
    return (root, gateway);
  }))!;
  final engine = FakePlayerEngine();
  final output = ReaderSpeechClipOutput(gateway, () => engine);
  final speech = ReaderOfflineSpeech(clipOutput: output);
  final allowed = ValueNotifier(true);
  addTearDown(() async {
    speech.dispose();
    allowed.dispose();
    await gateway.close();
    await root.delete(recursive: true);
  });
  final sent = <String>[];
  const original = 'Original 🙂.';
  const translated = '译文。';
  await _openTranslatedSpeech(
    tester,
    speech,
    allowed,
    title: '本机双语夹具',
    blocks: const [(original: original, translated: translated)],
    localSpeech: (
      label: '本机音色',
      prepare: (_) => (text, token) async {
        token.check();
        sent.add(text);
        return ReaderSpeechClip.fromWave(sampleSpeechWave());
      },
    ),
  );
  await _selectLocal(tester);
  await _waitForSpeech(
    tester,
    () => speech.status == ReaderSpeechStatus.playing,
  );
  expect(sent, [translated]);
  await tester.tap(find.text('原译按段交替'));
  await tester.pumpAndSettle();
  await _selectLocal(tester);
  await _waitForSpeech(
    tester,
    () => speech.status == ReaderSpeechStatus.playing,
  );
  expect(sent, [translated, original]);
  engine.emit(const PlaybackSnapshot(completed: true));
  await _waitForSpeech(tester, () => sent.length == 3);
  expect(sent, [translated, original, translated]);
  expect(
    speech.range,
    const TextRange(
      start: original.length + 2,
      end: original.length + 2 + translated.length,
    ),
  );
  allowed.value = false;
  await _waitForSpeech(tester, () => !engine.snapshot.playing);
  await tester.pumpAndSettle();
  expect(find.text('本机双语夹具'), findsNothing);
  await output.close();
}

Future<void> _startAfterScroll(WidgetTester tester) async {
  final calls = _mockInstalledVoices(tester, () => false);
  final speech = ReaderOfflineSpeech();
  final allowed = ValueNotifier(true);
  addTearDown(speech.dispose);
  addTearDown(allowed.dispose);
  const opening = '第一句在此处🙂。';
  final padding = '读者继续沿着石板路往前走。' * 350;
  await _openTranslatedSpeech(
    tester,
    speech,
    allowed,
    title: '按位置朗读夹具',
    blocks: [
      (original: 'Opening.', translated: '$opening$padding'),
      (original: 'The chosen entry.', translated: '从后段进入。$padding'),
    ],
    initialBlock: 1,
  );
  final viewport = find.byType(ReaderViewport);
  final scroll = tester
      .widget<ListView>(
        find.descendant(of: viewport, matching: find.byType(ListView)).first,
      )
      .controller!;
  expect(scroll.offset, greaterThan(100));
  tester.state<ReaderViewportState>(viewport).jumpToOffset(0);
  await tester.pumpAndSettle();
  expect(scroll.offset, 0);
  await tester.tap(find.text('开始朗读'));
  await tester.pump();
  final output = calls
      .where((call) => call.method == 'offlineSpeechSpeak')
      .single;
  expect((output.arguments as Map)['text'], opening);
  allowed.value = false;
  await tester.pumpAndSettle();
}

Future<void> _translatedTimerHandoff(WidgetTester tester) async {
  final calls = _mockInstalledVoices(tester, () => false);
  final clock = tester.binding.clock;
  final speech = ReaderOfflineSpeech(now: clock.now);
  final allowed = ValueNotifier(true);
  addTearDown(speech.dispose);
  addTearDown(allowed.dispose);
  await _openTranslatedSpeech(
    tester,
    speech,
    allowed,
    title: '双语定时朗读夹具',
    blocks: const [(original: 'Original.', translated: '译文。')],
  );
  await tester.tap(find.text('开始朗读'));
  await tester.pump();
  await tester.tap(find.byTooltip('定时停止'));
  await tester.pumpAndSettle();
  expect(speech.status, ReaderSpeechStatus.playing);
  await tester.tap(find.text('15 分钟后'));
  await tester.pumpAndSettle();
  expect(
    speech.stopAt!.difference(clock.now()).inMinutes,
    inInclusiveRange(14, 15),
  );
  expect(find.textContaining('定时停止 '), findsOneWidget);

  speech.setStopAfter(const Duration(seconds: 10));
  final deadline = speech.stopAt!;
  await tester.pump(const Duration(seconds: 2));
  await tester.tap(find.text('原译按段交替'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('开始朗读'));
  await tester.pump();
  expect(speech.stopAt, deadline);
  expect(speech.status, ReaderSpeechStatus.playing);
  final utterances = calls
      .where((call) => call.method == 'offlineSpeechSpeak')
      .map((call) => (call.arguments as Map)['text']);
  expect(utterances, ['译文。', 'Original.']);
  await tester.pump(deadline.difference(clock.now()));
  expect(speech.status, ReaderSpeechStatus.idle);
  expect(speech.stopAt, isNull);
  expect(speech.range, isNull);
  await tester.pump(const Duration(milliseconds: 150));
  expect(utterances, ['译文。', 'Original.']);
}

Future<void> _openTranslatedSpeech(
  WidgetTester tester,
  ReaderOfflineSpeech speech,
  ValueNotifier<bool> allowed, {
  required String title,
  required List<BilingualSpeechBlock> blocks,
  int initialBlock = 0,
  BilingualLocalSpeech? localSpeech,
  BilingualSpeechNeighbors? neighbors,
  ValueChanged<BilingualSpeechChapterTurn?>? onClose,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              final result = await showBookTranslatedSpeech(
                context,
                title: title,
                blocks: blocks,
                createSpeech: () => speech,
                style: const ReaderPreferences(),
                accessChanges: allowed,
                allowed: () => allowed.value,
                localSpeech: localSpeech,
                initialBlock: initialBlock,
                neighbors: neighbors,
              );
              onClose?.call(result);
            },
            child: const Text('打开双语朗读'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开双语朗读'));
  await tester.pumpAndSettle();
}

Future<void> _selectLocal(WidgetTester tester) async {
  await tester.tap(find.text('开始朗读'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('本机合成朗读'));
  await tester.pumpAndSettle();
}

Future<void> _waitForSpeech(WidgetTester tester, bool Function() ready) async {
  for (var attempt = 0; attempt < 100 && !ready(); attempt++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }
  expect(ready(), isTrue);
}
