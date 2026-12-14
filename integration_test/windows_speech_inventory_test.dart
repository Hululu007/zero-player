import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zero_player/core/platform/offline_speech_inventory.dart';
import 'package:zero_player/features/settings/presentation/offline_speech_setting.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Windows settings reads local SAPI voice metadata', (
    tester,
  ) async {
    final inventory = await OfflineSpeechInventory.query();
    if (const bool.fromEnvironment('EXPECT_WINDOWS_SAPI')) {
      expect(inventory.status, OfflineSpeechStatus.available);
    }
    expect(
      inventory.status,
      anyOf(
        OfflineSpeechStatus.available,
        OfflineSpeechStatus.noEngine,
        OfflineSpeechStatus.noOfflineVoices,
      ),
    );

    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: OfflineSpeechSetting())),
    );
    await tester.tap(find.text('本机朗读音色'));
    await tester.pumpAndSettle();
    if (inventory.status == OfflineSpeechStatus.available) {
      expect(inventory.voices, isNotEmpty);
      final voice = inventory.voices.first;
      expect(voice.id, isNotEmpty);
      expect(find.text('${voice.language} · ${voice.name}'), findsOneWidget);
    } else {
      expect(
        find.text(switch (inventory.status) {
          OfflineSpeechStatus.noEngine => '系统朗读引擎不可用。',
          _ => '当前引擎没有报告已安装的离线音色。',
        }),
        findsOneWidget,
      );
    }
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });
}
