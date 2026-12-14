import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/music/presentation/music_page.dart';
import 'package:zero_player/features/publications/domain/publication.dart';
import 'package:zero_player/features/publications/presentation/publication_catalog_view.dart';

import '../test_support/fake_player_engine.dart';
import '../test_support/publication_catalogue_fixture.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'music resumes a slow channel without losing the first hit',
    _music,
  );
  testWidgets(
    'books retry the interrupted source without repeating the fast one',
    _books,
  );
}

Future<void> _music(WidgetTester tester) async {
  final release = Completer<void>();
  await withPublicationCatalogue(
    (fixture) => _withServices(tester, (services) async {
      final browser = services.musicBrowser;
      browser.query = 'Song';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: MusicPage(services: services)),
        ),
      );
      await _tap(tester, find.byTooltip('搜索音乐'));
      await _until(tester, () => browser.result.tracks.isNotEmpty);
      await _tap(tester, find.text('停止搜索'));
      expect(browser.stopped, isTrue);
      expect(browser.result.tracks.single.title, 'Song');
      release.complete();
      await _tap(tester, find.text('继续搜索'));
      await _until(tester, () => !browser.loading);
      expect(browser.result.tracks.map((track) => track.title), [
        'Song',
        'Other',
      ]);
      expect(
        fixture.requests.where((u) => u.path == '/api/search/get'),
        hasLength(1),
      );
      await _tap(tester, find.text('歌名'));
      expect(find.textContaining('第 1 页 · 1 首'), findsOneWidget);
      await _tap(tester, find.text('综合'));
      expect(find.textContaining('第 1 页 · 2 首'), findsOneWidget);
    }),
    extraHosts: {'music.163.com', 'api.audius.co'},
    respond: (request) async {
      if (request.uri.path == '/api/search/get') {
        request.response.write('{"result":{"songs":[{"id":1,"name":"Song"}]}}');
      } else if (request.uri.path == '/v1/tracks/search') {
        await release.future;
        request.response.write('{"data":[{"id":"abc","title":"Other"}]}');
      } else {
        request.response.statusCode = 404;
      }
      await request.response.close();
    },
  ).whenComplete(() {
    if (!release.isCompleted) release.complete();
  });
}

Future<void> _books(WidgetTester tester) async {
  final release = Completer<void>();
  var recovered = false;
  await withPublicationCatalogue(
    (fixture) => _withServices(tester, (services) async {
      final module = services.publications;
      final discovery = module.discovery;
      for (final path in ['/fast', '/slow']) {
        await discovery.saveConfig(
          PublicationCatalogueFixture.configuration(path),
        );
      }
      final sources = (await discovery.sources()).where(
        (s) => s.source.configurable,
      );
      await discovery.setEnabledBatch(sources.map((s) => s.source), true);
      final enabled = (await discovery.sources())
          .where((s) => s.source.configurable)
          .toList();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PublicationCatalogView(
              module: module,
              sources: enabled,
              visible: true,
              policyRevision: 0,
              searchRequest: (
                const PublicationEdition(id: 'seed', title: 'Reference'),
                1,
              ),
              onManage: () {},
              onBuy: (_, _, _) {},
              onResource: (_, _, _) {},
              onShare: () {},
              onLocal: () {},
              onPage: (_) {},
              onLists: () {},
              onAddToList: (_) {},
              isLocal: (_, _) => false,
            ),
          ),
        ),
      );
      await _until(
        tester,
        () =>
            fixture.pages('/slow').contains(2) &&
            find.textContaining('已完成 1 / 2 个渠道 · 2 部作品').evaluate().isNotEmpty,
      );
      await _tap(tester, find.text('停止搜索'));
      expect(find.text('继续搜索（1 个渠道）'), findsOneWidget);
      release.complete();
      await _tap(tester, find.text('继续搜索（1 个渠道）'));
      final retry = find.text('重试失败渠道（1）');
      await _until(tester, () => retry.evaluate().isNotEmpty);
      expect(find.textContaining('2 部作品'), findsOneWidget);
      recovered = true;
      await _tap(tester, retry);
      await _until(
        tester,
        () =>
            find.textContaining('已完成 2 / 2 个渠道 · 3 部作品').evaluate().isNotEmpty,
      );
      expect(retry, findsNothing);
      expect(fixture.pages('/fast'), [1, 2]);
      expect(fixture.pages('/slow'), [1, 2, 1, 2, 1, 2, 3]);
    }),
    respond: (request) async {
      final uri = request.uri;
      final page = uri.queryParameters['page'];
      if (page == '2' && uri.path == '/slow' && !recovered) {
        await release.future;
        request.response.statusCode = 502;
      } else {
        request.response.write(
          jsonEncode([
            if (page == '1' || (page == '2' && uri.path == '/slow'))
              {'title': 'Reference ${uri.path} $page', 'link': '/book.pdf'},
          ]),
        );
      }
      await request.response.close();
    },
  ).whenComplete(() {
    if (!release.isCompleted) release.complete();
  });
}

Future<void> _withServices(
  WidgetTester tester,
  Future<void> Function(AppServices) run,
) async {
  final root = await Directory.systemTemp.createTemp('search-recovery-');
  final services = AppServices.scoped(
    root,
    AppDatabase.memory(),
    musicEngine: FakePlayerEngine.new,
  );
  try {
    await services.settings.load();
    await services.supervision.load();
    await run(services);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _until(WidgetTester tester, bool Function() done) async {
  final watch = Stopwatch()..start();
  while (!done() && watch.elapsed < const Duration(seconds: 12)) {
    await tester.pump(const Duration(milliseconds: 60));
  }
  expect(
    done(),
    isTrue,
    reason: tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data)
        .join(' / '),
  );
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 100));
  await tester.tap(finder);
  await tester.pump(const Duration(milliseconds: 100));
}
