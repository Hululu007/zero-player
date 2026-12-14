import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/live/data/live_audit_defaults.dart';
import 'package:zero_player/features/live/domain/live_channel.dart';
import 'package:zero_player/features/live/presentation/live_probe_dialog.dart';
import 'package:zero_player/features/radio/data/radio_repository.dart';
import 'package:zero_player/features/radio/presentation/radio_page.dart';
import '../test_support/http_test_server.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('live resumes and retries only the affected sources', (
    tester,
  ) async {
    final release = Completer<void>();
    var busy = true;
    await _fixture(
      tester,
      (request) async {
        if (request.uri.path == '/slow') await release.future;
        if (request.uri.path == '/busy' && busy) {
          request.response.statusCode = 503;
          return;
        }
        _respond(request);
      },
      (services, server) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: LiveProbeDialog(
                services: services,
                channels: [
                  for (final path in ['fast', 'slow', 'busy'])
                    LiveChannel(
                      id: path,
                      listId: 'live',
                      name: path,
                      urls: [server.baseUri.resolve(path)],
                    ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await _tap(tester, '8 路并发');
        await tester.pumpAndSettle();
        await _tap(tester, '1 路并发');
        await tester.pumpAndSettle();
        await _tap(tester, '开始检测');
        await _until(tester, () => server.calls['/slow'] == 1);
        await _tap(tester, '停止检测');
        await _tap(tester, '继续检测 (2)');
        release.complete();
        await _until(tester, () => find.text('重试异常 (1)').evaluate().isNotEmpty);
        expect(find.textContaining('已完成 3/3 · 响应 2'), findsOneWidget);
        busy = false;
        await _tap(tester, '重试异常 (1)');
        await _until(
          tester,
          () => find.textContaining('已完成 3/3 · 响应 3').evaluate().isNotEmpty,
        );
        expect(server.calls, {'/fast': 1, '/slow': 2, '/busy': 2});
      },
    ).whenComplete(() {
      if (!release.isCompleted) release.complete();
    });
  });

  _radioTest();
}

void _radioTest() {
  testWidgets('radio searches across groups and restores one removed station', (
    tester,
  ) async {
    await _fixture(tester, _respond, (services, server) async {
      await services.db.write('INSERT OR REPLACE INTO app_meta VALUES(?,?)', [
        'radio_snapshot:$builtinRadioUrl',
        jsonEncode({
          'text':
              '#EXTM3U\n#EXTINF:-1 group-title="华东",FM 101.7 音乐台\na\n'
              '#EXTINF:-1 group-title="华北",新闻电台\nb\n',
          'base': server.baseUri.toString(),
          'updatedAt': DateTime.now().millisecondsSinceEpoch,
        }),
      ]);
      final removed = (await services.radio.load()).stations.firstWhere(
        (c) => c.name == '新闻电台',
      );
      await services.liveHealth.setRemoved([removed.id], true);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: RadioPage(services: services)),
        ),
      );
      await _until(tester, () => find.text('共 1 个电台').evaluate().isNotEmpty);
      expect(find.text('新闻电台'), findsNothing);
      await _tap(tester, '电视伴听');
      await tester.enterText(find.byType(TextField), 'fm101.7 华东');
      await _tap(tester, '在全部电台中搜索');
      await _until(
        tester,
        () => find.text('FM 101.7 音乐台').evaluate().isNotEmpty,
      );
      await _tap(tester, '重置筛选');
      await _tap(tester, '全部状态');
      await tester.pumpAndSettle();
      await _tap(tester, '已移除');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('恢复并检测电台'));
      await _tap(tester, '开始检测');
      await _until(
        tester,
        () => find.textContaining('已完成 1/1 · 响应 1').evaluate().isNotEmpty,
      );
      await _tap(tester, '关闭');
      await tester.pumpAndSettle();
      final restored = (await services.radio.load()).stations.firstWhere(
        (c) => c.id == removed.id,
      );
      expect(restored.health.enabled, isTrue);
      expect(restored.health.removed, isFalse);
      expect(server.calls, {'/b': 1});
    });
  });
}

void _respond(HttpRequest request) {
  request.response.headers.contentType = ContentType('audio', 'mpeg');
  request.response.add([0xff, 0xfb, ...List.filled(200, 0)]);
}

Future<void> _fixture(
  WidgetTester tester,
  FutureOr<void> Function(HttpRequest) handler,
  Future<void> Function(AppServices, HttpTestServer) body,
) async {
  final root = await Directory.systemTemp.createTemp('channel-probe-');
  final services = AppServices.scoped(
    root,
    AppDatabase.memory(),
    allowPrivateNetworks: true,
    channelAuditOverride: LiveAuditDefaults(() async => '{"results":[]}'),
  );
  final server = await HttpTestServer.start(handler);
  try {
    await services.settings.load();
    await services.supervision.load();
    await body(services, server);
    expect(tester.takeException(), isNull);
  } finally {
    await tester.pumpWidget(const SizedBox());
    await services.close();
    await server.close();
    await root.delete(recursive: true);
  }
}

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label);
  await _until(tester, () => target.evaluate().isNotEmpty);
  await tester.ensureVisible(target.last);
  await tester.pumpAndSettle();
  await tester.tap(target.last);
  await tester.pump();
}

Future<void> _until(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 120 && !ready(); i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(ready(), isTrue);
}
