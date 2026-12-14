import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zero_player/app/local_open_startup.dart';
import 'package:zero_player/app/shell.dart';

import '../../test_support/mobile_app_fixture.dart';

GoRouter _routerOf(WidgetTester tester) =>
    GoRouter.of(tester.element(find.byType(AppShell)));

void main() {
  late MobileAppFixture fixture;
  setUp(() async {
    fixture = MobileAppFixture();
    await fixture.initialize(appHome: '/discover');
  });
  tearDown(() async {
    LocalOpenStartup.path = null;
    await fixture.dispose();
  });

  testWidgets('discovery keeps audio services lazy until a module uses them', (
    tester,
  ) async {
    await fixture.pump(tester);
    final services = fixture.services;
    expect(services.radioPlayerIfCreated, isNull);
    expect(services.musicPlayerIfCreated, isNull);
    expect(services.audiobookPlayerIfCreated, isNull);
    expect(services.bookDownloadsIfCreated, isNull);
    _routerOf(tester).go('/radio');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(services.radioPlayerIfCreated, isNotNull);
    expect(services.musicPlayerIfCreated, isNull);
    expect(services.audiobookPlayerIfCreated, isNull);
    await fixture.finish(tester);
  });

  testWidgets('disabled local video blocks file activation and direct routes', (
    tester,
  ) async {
    await tester.runAsync(
      () => fixture.services.settings.update({'localVideoEnabled': false}),
    );
    LocalOpenStartup.path = '${fixture.directory.path}/blocked.mp4';
    await fixture.pump(tester, size: const Size(390, 1120));
    final router = _routerOf(tester);
    expect(router.state.uri.path, '/discover');
    expect(find.text('本地视频已停用'), findsOneWidget);
    expect(find.widgetWithText(ListTile, '本地视频'), findsNothing);

    await tester.runAsync(
      () => fixture.services.settings.update({'localVideoEnabled': true}),
    );
    await fixture.settle(tester);
    expect(fixture.services.availableDestination('/local'), isTrue);
    expect(find.text('本地视频已停用'), findsNothing);
    router.go('/local');
    await fixture.settle(tester);
    expect(find.text('播放本地视频'), findsOneWidget);

    await tester.runAsync(
      () => fixture.services.settings.update({'localVideoEnabled': false}),
    );
    await fixture.settle(tester);
    expect(router.state.uri.path, '/discover');
    expect(find.text('本地视频已停用'), findsOneWidget);
    expect(find.text('播放本地视频'), findsNothing);
    await fixture.finish(tester);
  });

  testWidgets(
    'one reader can stay enabled while other book routes close',
    (tester) => _onlyNovels(tester, fixture),
  );

  testWidgets(
    'only novels and then no business modules have no media entries',
    (tester) => _noBusinessEntries(tester, fixture),
  );
}

Future<void> _noBusinessEntries(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  await tester.runAsync(
    () => fixture.services.settings.update({
      'appHome': '/',
      'cinemaEnabled': false,
      'liveEnabled': false,
      'radioEnabled': false,
      'musicEnabled': false,
      'publicationsEnabled': false,
      'cloudResourcesEnabled': false,
      'networkComicsEnabled': false,
      'networkAudiobooksEnabled': false,
      'localVideoEnabled': false,
    }),
  );
  await fixture.pump(tester, size: const Size(390, 1120));
  final router = _routerOf(tester);
  expect(router.state.uri.path, '/discover');
  expect(find.widgetWithText(ListTile, '网络小说'), findsOneWidget);
  expect(_bottomLabels(tester), ['发现', '阅读', '更多']);
  for (final entry in [
    ('/', '影院'),
    ('/live', '直播'),
    ('/radio', '广播'),
    ('/music', '音乐'),
    ('/cloud-resources', '网盘资源'),
  ]) {
    expect(find.widgetWithText(ListTile, entry.$2), findsNothing);
    router.go(entry.$1);
    await fixture.settle(tester);
    expect(router.state.uri.path, '/discover');
  }
  router.go('/downloads');
  await fixture.waitFor(
    tester,
    () => find.widgetWithText(Tab, '网络小说').evaluate().isNotEmpty,
  );
  expect(find.widgetWithText(Tab, '网络小说'), findsOneWidget);
  expect(find.widgetWithText(Tab, '影音'), findsNothing);
  expect(find.widgetWithText(Tab, '音乐'), findsNothing);
  router.go('/reading');
  await fixture.waitFor(tester, () => find.text('书架').evaluate().isNotEmpty);
  expect(find.text('书架'), findsOneWidget);
  await tester.runAsync(
    () => fixture.services.settings.update({'networkNovelsEnabled': false}),
  );
  await fixture.settle(tester);
  expect(router.state.uri.path, '/discover');
  expect(find.text('管理模块'), findsOneWidget);
  expect(_bottomLabels(tester), ['发现', '更多']);
  expect(find.widgetWithText(ListTile, '网络小说'), findsNothing);
  expect(fixture.services.radioPlayerIfCreated, isNull);
  expect(fixture.services.musicPlayerIfCreated, isNull);
  await fixture.finish(tester);
}

List<String> _bottomLabels(WidgetTester tester) => tester
    .widget<NavigationBar>(find.byType(NavigationBar))
    .destinations
    .cast<NavigationDestination>()
    .map((destination) => destination.label)
    .toList();

Future<void> _onlyNovels(WidgetTester tester, MobileAppFixture fixture) async {
  fixture.services.platform.television = true;
  await tester.runAsync(
    () => fixture.services.settings.update({
      'appHome': '/comics',
      'networkComicsEnabled': false,
      'networkAudiobooksEnabled': false,
    }),
  );
  await fixture.pump(tester);
  final router = _routerOf(tester);
  expect(router.state.uri.path, '/discover');
  expect(find.widgetWithText(ListTile, '网络小说'), findsOneWidget);
  expect(find.widgetWithText(ListTile, '网络漫画'), findsNothing);
  expect(find.widgetWithText(ListTile, '网络听书'), findsNothing);

  router.go('/audiobooks');
  await fixture.settle(tester);
  expect(router.state.uri.path, '/discover');
  expect(find.text('网络听书已停用'), findsOneWidget);
  expect(fixture.services.audiobookPlayerIfCreated, isNull);

  router.go('/reading');
  await fixture.settle(tester);
  expect(router.state.uri.path, '/reading');
  await tester.runAsync(
    () => fixture.services.settings.update({'networkNovelsEnabled': false}),
  );
  await fixture.settle(tester);
  expect(router.state.uri.path, '/discover');
  expect(find.text('网络小说已停用'), findsOneWidget);
  await fixture.finish(tester);
}
