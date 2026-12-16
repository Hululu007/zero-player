import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/application/legado_online_speech.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_worker.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/presentation/book_sources_page.dart';

import '../test_support/verified_temp_directory.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Legado row bindings and list-based next links run in QuickJS', (
    tester,
  ) async {
    final source = parseBookSourceRecord({
      'bookSourceName': '测试书源',
      'bookSourceUrl': 'https://novels.example',
      'searchUrl': '/search',
      'ruleSearch': {
        'bookList': 'li',
        'name': 'a@text@js:java.put("title",result); result',
        'bookUrl': '@js:"/read/"+java.get("title")',
      },
      'ruleContent': {
        'content': 'p@text',
        'nextContentUrl': 'a@href@js:result.filter(s=>s.endsWith("2"))',
      },
    });
    final result = await runLegadoJob(
      LegadoJob(
        source,
        source.endpoint,
        LegadoOperation.books,
        input: '<ul><li><a>one</a></li><li><a>two</a></li></ul>',
      ),
      CancellationToken(),
    );
    expect(result.books.map((b) => b.uri.path), ['/read/one', '/read/two']);
    final chapter = await runLegadoJob(
      LegadoJob(
        source,
        source.endpoint,
        LegadoOperation.content,
        input: '<p>正文</p><a href="/1">1</a><a href="/2">2</a>',
      ),
      CancellationToken(),
    );
    expect(chapter.links, ['/2']);
  });
  testWidgets(
    'online voice converts a non-PCM16 WAV through the bundled audio decoder',
    (tester) async {
      final bytes = Uint8List(8044);
      ByteData.sublistView(bytes)
        ..setUint32(0, 0x52494646)
        ..setUint32(4, 8036, Endian.little)
        ..setUint32(8, 0x57415645)
        ..setUint32(12, 0x666d7420)
        ..setUint32(16, 16, Endian.little)
        ..setUint16(20, 1, Endian.little)
        ..setUint16(22, 1, Endian.little)
        ..setUint32(24, 8000, Endian.little)
        ..setUint32(28, 8000, Endian.little)
        ..setUint16(32, 1, Endian.little)
        ..setUint16(34, 8, Endian.little)
        ..setUint32(36, 0x64617461)
        ..setUint32(40, 8000, Endian.little);
      bytes.fillRange(44, bytes.length, 128);
      final clip = await decodeOnlineSpeech(bytes, CancellationToken());
      expect(clip.duration.inMilliseconds, closeTo(1000, 3));
    },
  );
  testWidgets('network novel sources expose three GitHub sections', (
    tester,
  ) async {
    final root = await VerifiedTempDirectory.create('novel-sources-');
    final services = AppServices.scoped(root.directory, AppDatabase.memory());
    try {
      await services.settings.load();
      await services.supervision.load();
      await tester.pumpWidget(
        MaterialApp(
          home: BookSourcesPage(services: services, kind: BookKind.text),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('导入书源'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('从 GitHub 加载书源、订阅和朗读'));
      await tester.pumpAndSettle();
      expect(find.text('XIU2 精品书源'), findsOneWidget);
      for (final (tab, label) in [('订阅源', '阅读 APP 源目录'), ('在线朗读', '三舞313')]) {
        await tester.ensureVisible(find.text(tab).last);
        await tester.tap(find.text(tab).last);
        await tester.pumpAndSettle();
        expect(find.text(label), findsOneWidget);
      }
      await tester.tap(find.text('关闭').last);
      await tester.pumpAndSettle();
    } finally {
      await tester.pumpWidget(const SizedBox());
      await services.close();
      await root.delete();
    }
  });
}
