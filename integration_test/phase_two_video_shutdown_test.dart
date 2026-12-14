import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/app/product_app.dart';
import 'package:zero_player/app/shell.dart';
import 'package:zero_player/core/network/file_response.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/catalog/domain/catalog_item.dart';
import 'package:zero_player/features/playback/application/playback_request.dart';
import 'package:zero_player/features/playback/presentation/playback_surface.dart';
import 'package:zero_player/media/engine/media_kit_engine.dart';

import '../test_support/fixture_project.dart';
import '../test_support/http_test_server.dart';
import '../test_support/native_mark_harness.dart' show nativeWidgetUntil;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  for (final live in [false, true]) {
    for (final novels in [true, false]) {
      testWidgets(
        '${live ? 'live' : 'cinema'} releases native video when switching to ${novels ? 'novels only' : 'all off'}',
        (tester) => _verifyShutdown(tester, live: live, novels: novels),
        timeout: const Timeout(Duration(minutes: 2)),
      );
    }
  }
}

Future<void> _verifyShutdown(
  WidgetTester tester, {
  required bool live,
  required bool novels,
}) async {
  final root = await Directory.systemTemp.createTemp(
    'zero-native-module-video-',
  );
  final file = File(
    '${fixtureProjectRoot()}/test_support/generated/content_filter/long.mp4',
  );
  final server = await HttpTestServer.start(
    (request) => serveLocalFile(request, file, contentType: 'video/mp4'),
  );
  final services = AppServices.scoped(
    root,
    AppDatabase.memory(),
    allowPrivateNetworks: true,
  );
  try {
    await services.supervision.load();
    await services.settings.load();
    await services.settings.update({
      'appHome': '/discover',
      'recommendation': 'off',
      'navigationGuideSeen': true,
      'backgroundProbe': false,
      'bookSiteAutoCheck': false,
      'startFullscreen': false,
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [servicesProvider.overrideWithValue(services)],
        child: const ProductApp(),
      ),
    );
    final shell = find.byType(AppShell);
    await nativeWidgetUntil(tester, () => shell.evaluate().isNotEmpty);
    final router = GoRouter.of(tester.element(shell));
    final request = PlaybackRequest(
      CatalogItem(
        sourceId: 'fixture',
        id: 'native-video',
        title: '本机视频模块测试',
        lines: [
          PlayLine('main', [Episode('1', server.baseUri.resolve('long.mp4'))]),
        ],
      ),
      live: live,
    );
    unawaited(router.push<void>('/player', extra: request));
    final surface = find.byType(PlaybackSurface);
    await nativeWidgetUntil(tester, () => surface.evaluate().isNotEmpty);
    final controller = tester.widget<PlaybackSurface>(surface).controller;
    final engine = controller.engine as MediaKitEngine;
    final disposed = engine.states.drain<void>();
    await nativeWidgetUntil(
      tester,
      () =>
          engine.snapshot.playing &&
          engine.snapshot.position >= const Duration(seconds: 1),
    );
    expect(engine.player.state.width, greaterThan(0));
    expect(server.calls['/long.mp4'], greaterThan(0));
    await services.settings.update({'publicationsEnabled': false});
    await tester.pump(const Duration(milliseconds: 250));
    expect(
      tester.widget<PlaybackSurface>(surface).controller.engine,
      same(engine),
    );
    expect(engine.snapshot.playing, isTrue);
    final before = Map.of(server.calls);
    await _disable(services, novels);
    await nativeWidgetUntil(
      tester,
      () => router.state.uri.path == '/discover' && surface.evaluate().isEmpty,
    );
    await disposed.timeout(const Duration(seconds: 6));
    expect(router.state.uri.path, '/discover');
    unawaited(router.push<void>('/player', extra: request));
    await tester.pump(const Duration(milliseconds: 400));
    expect(router.state.uri.path, '/discover');
    expect(surface, findsNothing);
    expect(server.calls, before);
    expect(tester.takeException(), isNull);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    await server.close();
    await root.delete(recursive: true);
  }
}

Future<void> _disable(AppServices services, bool novels) =>
    services.settings.update({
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
