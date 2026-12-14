import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/live/domain/live_channel.dart';
import 'package:zero_player/features/music/domain/music_track.dart';
import 'package:zero_player/features/radio/domain/radio_subscription.dart';

import '../../test_support/fake_player_engine.dart';

void main() {
  test(
    'media suspension cancels loopback requests and releases audio engines',
    _suspendMedia,
  );
}

Future<void> _suspendMedia() async {
  final root = await Directory.systemTemp.createTemp('media-modules-');
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final origin = Uri(scheme: 'http', host: '127.0.0.1', port: server.port);
  final requests = <String>[];
  final ready = Completer<void>();
  final release = Completer<void>();
  server.listen((request) async {
    requests.add(request.uri.path);
    if (requests.length == 2) ready.complete();
    await release.future;
    try {
      request.response.statusCode = HttpStatus.serviceUnavailable;
      await request.response.close();
    } on SocketException {
      // The client aborted before the synthetic response could be delivered.
    }
  });
  final radioEngine = FakePlayerEngine();
  final musicEngine = FakePlayerEngine();
  final services = AppServices.scoped(
    root,
    AppDatabase.memory(),
    allowPrivateNetworks: true,
    radioEngine: () => radioEngine,
    musicEngine: () => musicEngine,
  );
  try {
    await services.settings.load();
    await services.supervision.load();
    await services.settings.update({'musicAutoFallback': false});
    await _seed(services, origin);
    final (station, song) = await _startAudio(services, origin);
    expect(radioEngine.opens, 1);
    expect(musicEngine.opens, 1);
    final cancelled = throwsA(isA<RequestCancelled>());
    final radio = expectLater(services.radio.load(refresh: true), cancelled);
    final live = expectLater(
      services.live.import('Fixture', origin.resolve('/live.m3u')),
      cancelled,
    );
    await services.syncMediaModules();
    await ready.future.timeout(
      const Duration(seconds: 6),
      onTimeout: () {
        throw StateError('Missing loopback requests: $requests');
      },
    );
    final beforeDisable = List.of(requests);

    final access = services.mediaModuleAccess('/live');
    await services.settings.update({
      'cinemaEnabled': false,
      'liveEnabled': false,
      'radioEnabled': false,
      'musicEnabled': false,
    });
    await services.syncMediaModules();
    await Future.wait([radio, live]).timeout(const Duration(seconds: 6));
    expect(access.isCancelled, isTrue);
    expect(radioEngine.changes.isClosed, isTrue);
    expect(musicEngine.changes.isClosed, isTrue);
    expect(services.radioPlayer.active, isFalse);
    expect(services.musicPlayer.active, isFalse);
    await services.radioPlayer.select(station);
    await services.musicPlayer.select([song], 0);
    await expectLater(services.radio.load(refresh: true), cancelled);
    await expectLater(
      services.live.refreshEpg(origin.resolve('/epg.xml')),
      cancelled,
    );
    release.complete();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(requests, beforeDisable);
    expect(requests, hasLength(2));
    expect(
      requests,
      everyElement(isIn(['/subscription.json', '/live.m3u', '/radio.m3u'])),
    );
    expect(radioEngine.opens, 1);
    expect(musicEngine.opens, 1);
    final subscriptions = await services.sources.subscriptions();
    expect(subscriptions.single['failures'], 0);
    expect(await services.live.lists(), isEmpty);
  } finally {
    if (!release.isCompleted) release.complete();
    await services.close();
    await server.close(force: true);
    await root.delete(recursive: true);
  }
}

Future<(LiveChannel, MusicTrack)> _startAudio(
  AppServices services,
  Uri origin,
) async {
  final station = LiveChannel(
    id: 'station',
    listId: 'fixture',
    name: '本地频道',
    urls: [origin.resolve('/stream')],
  );
  final song = MusicTrack(
    id: 'song',
    title: '本地歌曲',
    artist: '测试',
    url: origin.resolve('/track.mp3'),
    fetchedAt: DateTime.now(),
  );
  await services.radioPlayer.select(station);
  await services.musicPlayer.select([song], 0);
  return (station, song);
}

Future<void> _seed(AppServices services, Uri origin) async {
  await services.sources.applySubscription(
    origin.resolve('/subscription.json'),
    'Fixture',
    '{}',
    [],
  );
  await services.db.write('UPDATE subscriptions SET last_success=0');
  await services.db.write('INSERT INTO app_meta VALUES(?,?)', [
    'radio_subscriptions',
    jsonEncode([
      RadioSubscription(
        name: 'Fixture',
        url: origin.resolve('/radio.m3u'),
      ).toJson(),
    ]),
  ]);
}
