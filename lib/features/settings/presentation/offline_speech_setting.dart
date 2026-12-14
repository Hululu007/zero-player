import 'package:flutter/material.dart';

import '../../../core/platform/offline_speech_inventory.dart';

final class OfflineSpeechSetting extends StatelessWidget {
  const OfflineSpeechSetting({super.key});

  @override
  Widget build(BuildContext context) => ListTile(
    leading: const Icon(Icons.record_voice_over_outlined),
    title: const Text('本机朗读音色'),
    subtitle: const Text('查询系统报告的本机音色'),
    trailing: const Icon(Icons.chevron_right),
    onTap: () {
      final inventory = OfflineSpeechInventory.query();
      showDialog<void>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('本机朗读音色'),
          scrollable: true,
          content: FutureBuilder(
            future: inventory,
            builder: (context, snapshot) => switch (snapshot.data) {
              null when snapshot.hasError => const Text('暂时无法读取本机音色，请重试。'),
              null => const Center(child: CircularProgressIndicator()),
              final OfflineSpeechInventory data
                  when data.status == OfflineSpeechStatus.available =>
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final voice in data.voices)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Text('${voice.language} · ${voice.name}'),
                      ),
                  ],
                ),
              final OfflineSpeechInventory data => Text(switch (data.status) {
                OfflineSpeechStatus.noEngine => '系统朗读引擎不可用。',
                OfflineSpeechStatus.noOfflineVoices => '当前引擎没有报告已安装的离线音色。',
                OfflineSpeechStatus.unsupported => '当前平台无法查询本机音色。',
                _ => '暂时无法读取本机音色，请重试。',
              }),
            },
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialog).pop(),
              child: const Text('关闭'),
            ),
          ],
        ),
      );
    },
  );
}
