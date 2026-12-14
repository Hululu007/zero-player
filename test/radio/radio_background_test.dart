import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/features/live/data/live_audit_defaults.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/radio/data/radio_repository.dart';
import 'package:zero_player/features/radio/presentation/radio_page.dart';
import 'package:zero_player/features/radio/presentation/radio_mini_player.dart';
import '../../test_support/fake_player_engine.dart';
import '../../test_support/http_test_server.dart';

late Directory root;
late FakePlayerEngine engine;
late AppServices services;

void main() {
  setUp(_initialize);
  tearDown(() async {
    await root.delete(recursive: true);
  });
  testWidgets(
    'expired radio list stays local until opt-in or manual refresh',
    (tester) async {
      try {
        await _exerciseRefresh(tester);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await _drain(tester);
      }
    },
    timeout: const Timeout(Duration(seconds: 20)),
  );

  for (final width in [390.0, 1280.0]) {
    testWidgets(
      'radio persists after page disposal and mini controls work at $width',
      (tester) => _exercise(tester, width),
      timeout: const Timeout(Duration(seconds: 15)),
    );
  }
}

Future<void> _exerciseRefresh(WidgetTester tester) async {
  engine = FakePlayerEngine();
  final server = (await tester.runAsync(
    () => HttpTestServer.start((request) {
      if (request.uri.path == '/list') {
        request.response.write('#EXTM3U\n#EXTINF:-1,刷新电台\n/audio\n');
      } else {
        request.response.headers.contentType = ContentType('audio', 'mpeg');
        request.response.add([73, 68, 51, 4, 0, 0, 0, 0, 0, 0]);
      }
    }),
  ))!;
  addTearDown(server.close);
  final url = server.baseUri.resolve('list');
  Future<void> expire() async {
    await services.db.write('INSERT OR REPLACE INTO app_meta VALUES(?,?)', [
      'radio_subscriptions',
      jsonEncode([RadioSubscription(name: '测试', url: url).toJson()]),
    ]);
    await services.db.write('INSERT OR REPLACE INTO app_meta VALUES(?,?)', [
      'radio_snapshot:$url',
      jsonEncode({
        'text': '#EXTM3U\n#EXTINF:-1,缓存电台\n/audio\n',
        'base': '$url',
        'updatedAt': 1000,
      }),
    ]);
  }

  Future<void> show() => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(body: RadioPage(services: services)),
    ),
  );
  Future<void> loaded(String text) async {
    for (var i = 0; i < 150; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      if (find.text(text).evaluate().isNotEmpty &&
          find.byType(LinearProgressIndicator).evaluate().isEmpty) {
        return;
      }
    }
    fail('Missing station $text, requests ${server.calls}');
  }

  await tester.runAsync(expire);
  await show();
  await loaded('缓存电台');
  expect(server.calls, isEmpty);
  await tester.tap(find.byTooltip('刷新广播列表'));
  await loaded('刷新电台');
  expect(server.calls['/list'], 1);
  await tester.pumpWidget(const SizedBox());
  await tester.runAsync(() async {
    await expire();
    await services.settings.update({'radioAutoRefresh': true});
  });
  await show();
  await loaded('刷新电台');
  expect(server.calls['/list'], 2);
}

Future<void> _drain(WidgetTester tester) async {
  // Snapshot writes originate in the widget zone, while database teardown
  // needs real I/O. Drain both queues before leaving this test.
  var closed = false;
  final closing = services.close().whenComplete(() => closed = true);
  for (var i = 0; i < 100 && !closed; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  expect(closed, isTrue);
  await closing;
}

class _RealHttpOverrides extends HttpOverrides {}

Future<void> _initialize() async {
  root = await Directory.systemTemp.createTemp('radio-background-');
  final db = AppDatabase.memory();
  services = AppServices.scoped(
    root,
    db,
    allowPrivateNetworks: true,
    radioEngine: () => engine,
    channelAuditOverride: LiveAuditDefaults(() async => '{"results":[]}'),
  );
  HttpOverrides.runWithHttpOverrides(() => services.http, _RealHttpOverrides());
  await services.supervision.load();
  await services.settings.load();
  await db.write('INSERT INTO app_meta VALUES(?,?)', [
    'radio_snapshot:$builtinRadioUrl',
    jsonEncode({
      'text':
          '#EXTM3U\n#EXTINF:-1 group-title="音乐",测试广播\nhttps://media.test/radio.mp3\n',
      'base': builtinRadioUrl,
      'updatedAt': DateTime.now().millisecondsSinceEpoch,
    }),
  ]);
  await services.radio.load();
}

Future<void> _exercise(WidgetTester tester, double width) async {
  engine = FakePlayerEngine();
  tester.view.physicalSize = Size(width, 850);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  try {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: RadioPage(services: services)),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.widgetWithText(ListTile, '测试广播'));
    await tester.pumpAndSettle();
    expect(engine.snapshot.playing, isTrue);
    await tester.tap(find.byTooltip('收藏电台'));
    for (
      var i = 0;
      i < 100 && find.byTooltip('取消收藏电台').evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(find.byTooltip('取消收藏电台'), findsOneWidget);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: RadioMiniPlayer(controller: services.radioPlayer)),
      ),
    );
    await tester.pumpAndSettle();
    expect(engine.snapshot.playing, isTrue);
    await tester.tap(find.byTooltip('暂停广播'));
    await tester.pumpAndSettle();
    expect(engine.snapshot.playing, isFalse);
    await tester.tap(find.byTooltip('播放广播'));
    await tester.pumpAndSettle();
    expect(engine.snapshot.playing, isTrue);
    await services.pauseAudioForVideo();
    await tester.pumpAndSettle();
    expect(engine.snapshot.playing, isFalse);
    await tester.tap(find.byTooltip('停止广播'));
    await tester.pumpAndSettle();
    expect(services.radioPlayer.active, isFalse);
    expect(tester.takeException(), isNull);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(services.radioPlayer.close);
    await tester.runAsync(services.close);
  }
}
