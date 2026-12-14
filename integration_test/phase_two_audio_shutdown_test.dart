import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/file_response.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/live/domain/live_channel.dart';
import 'package:zero_player/features/music/domain/music_track.dart';
import 'package:zero_player/media/engine/media_kit_engine.dart';

import '../test_support/http_test_server.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  for (final audio in ['radio', 'music']) {
    for (final novels in [true, false]) {
      testWidgets(
        '$audio releases native audio when switching to ${novels ? 'novels only' : 'all off'}',
        (tester) =>
            _verifyShutdown(tester, radio: audio == 'radio', novels: novels),
      );
    }
  }
}

Future<void> _verifyShutdown(
  WidgetTester tester, {
  required bool radio,
  required bool novels,
}) async {
  const project = String.fromEnvironment('PROJECT_ROOT');
  expect(project, isNotEmpty);
  final audio = File('$project/test_support/generated/radio.wav');
  final root = await Directory.systemTemp.createTemp(
    'zero-native-module-audio-',
  );
  final server = await HttpTestServer.start(
    (request) => serveLocalFile(request, audio, contentType: 'audio/wav'),
  );
  final engines = <MediaKitEngine>[];
  late final AppServices services;
  MediaKitEngine newEngine() {
    final engine = MediaKitEngine(
      videoOutput: false,
      gateway: services.gateway,
    );
    engines.add(engine);
    return engine;
  }

  services = AppServices.scoped(
    root,
    AppDatabase.memory(),
    allowPrivateNetworks: true,
    radioEngine: newEngine,
    musicEngine: newEngine,
  );
  try {
    await services.settings.load();
    await services.supervision.load();
    await services.settings.update({
      'musicAutoFallback': false,
      'backgroundProbe': false,
    });
    await tester.pumpWidget(const SizedBox());
    final url = server.baseUri.resolve('audio.wav');
    final play = _playAudio(services, url, radio);
    final active = radio
        ? () => services.radioPlayer.active
        : () => services.musicPlayer.active;
    await play();
    expect(engines, hasLength(1));
    final engine = engines.single;
    final closed = engine.states.drain<void>();
    await _awaitPlayback(tester, engine);
    expect(active(), isTrue);
    expect(server.calls['/audio.wav'], greaterThan(0));
    final requests = Map.of(server.calls);
    final access = services.mediaModuleAccess(radio ? '/radio' : '/music');
    await _disableModules(services, novels);
    await closed.timeout(const Duration(seconds: 6));
    expect(access.isCancelled, isTrue);
    expect(active(), isFalse);
    await play();
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(engines, hasLength(1));
    expect(server.calls, requests);
    expect(active(), isFalse);
  } finally {
    await services.close();
    await server.close();
    await root.delete(recursive: true);
  }
}

Future<void> Function() _playAudio(AppServices services, Uri url, bool radio) {
  if (radio) {
    return () => services.radioPlayer.select(
      LiveChannel(id: 'audio', listId: 'fixture', name: '合成广播', urls: [url]),
    );
  }
  final track = MusicTrack(
    id: 'audio',
    title: '合成音频',
    artist: '夹具',
    url: url,
    fetchedAt: DateTime.now(),
  );
  return () => services.musicPlayer.select([track], 0);
}

Future<void> _disableModules(AppServices services, bool novels) async {
  await services.settings.update({
    'cinemaEnabled': false,
    'liveEnabled': false,
    'radioEnabled': false,
    'musicEnabled': false,
    'cloudResourcesEnabled': false,
    'publicationsEnabled': false,
    'localVideoEnabled': false,
    'networkNovelsEnabled': novels,
    'networkComicsEnabled': false,
    'networkAudiobooksEnabled': false,
  });
  await services.syncMediaModules();
  expect(services.settings.value.networkNovelsEnabled, novels);
}

Future<void> _awaitPlayback(WidgetTester tester, MediaKitEngine engine) async {
  bool started() =>
      engine.snapshot.playing && engine.snapshot.position.inMilliseconds >= 200;
  final watch = Stopwatch()..start();
  while (!started() && watch.elapsed < const Duration(seconds: 8)) {
    await tester.pump(const Duration(milliseconds: 50));
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(
    started(),
    isTrue,
    reason: 'The real decoder must advance before shutdown',
  );
}
