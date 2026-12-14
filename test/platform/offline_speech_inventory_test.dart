import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/platform/offline_speech_inventory.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('zero_player/platform');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  void respond(Object? payload) {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'offlineSpeechInventory');
      expect(call.arguments, isNull);
      return payload;
    });
  }

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'local voice inventory returns immutable language and identity metadata',
    () async {
      respond({
        'status': 'available',
        'voices': [
          {'id': 'local-zh', 'language': 'zh-Hans-CN'},
          {'id': 'local-en', 'name': 'English Desktop', 'language': 'en-US'},
        ],
      });
      final inventory = await OfflineSpeechInventory.query();
      expect(inventory.status, OfflineSpeechStatus.available);
      expect(inventory.voices, [
        (id: 'local-zh', name: 'local-zh', language: 'zh-Hans-CN'),
        (id: 'local-en', name: 'English Desktop', language: 'en-US'),
      ]);
      expect(() => inventory.voices.clear(), throwsUnsupportedError);
    },
  );

  test('an absent engine, language pack and platform stay distinct', () async {
    expect(
      (await OfflineSpeechInventory.query()).status,
      OfflineSpeechStatus.unsupported,
    );
    respond({'status': 'noEngine', 'voices': []});
    expect(
      (await OfflineSpeechInventory.query()).status,
      OfflineSpeechStatus.noEngine,
    );
    respond({'status': 'noOfflineVoices', 'voices': []});
    expect(
      (await OfflineSpeechInventory.query()).status,
      OfflineSpeechStatus.noOfflineVoices,
    );
  });

  test('unsupported wire data cannot advertise offline synthesis', () async {
    respond({
      'status': 'available',
      'voices': [
        {'id': 'engine-result', 'language': 'und'},
      ],
    });
    final inventory = await OfflineSpeechInventory.query();
    expect(inventory.status, OfflineSpeechStatus.unavailable);
    expect(inventory.voices, isEmpty);
  });
}
