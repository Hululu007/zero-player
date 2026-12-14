import 'dart:async';

import 'package:flutter/services.dart';

enum OfflineSpeechStatus {
  available,
  noEngine,
  noOfflineVoices,
  unavailable,
  unsupported,
}

typedef OfflineSpeechVoice = ({String id, String name, String language});

/// Reports device-local voice availability. A probe never receives book text.
final class OfflineSpeechInventory {
  const OfflineSpeechInventory._(this.status, [this.voices = const []]);

  static const _channel = MethodChannel('zero_player/platform');
  static final _languageTag = RegExp(
    r'^[a-zA-Z]{2,8}(?:-[a-zA-Z0-9]{1,8}){0,7}$',
  );
  static const _unavailable = OfflineSpeechInventory._(
    OfflineSpeechStatus.unavailable,
  );

  final OfflineSpeechStatus status;
  final List<OfflineSpeechVoice> voices;

  static Future<OfflineSpeechInventory> query() async {
    try {
      final response = await _channel
          .invokeMethod<Object?>('offlineSpeechInventory')
          .timeout(const Duration(seconds: 5));
      return switch (response) {
        {'status': 'noEngine', 'voices': []} => const OfflineSpeechInventory._(
          OfflineSpeechStatus.noEngine,
        ),
        {'status': 'noOfflineVoices', 'voices': []} =>
          const OfflineSpeechInventory._(OfflineSpeechStatus.noOfflineVoices),
        {'status': 'available', 'voices': final List<Object?> values} =>
          _decodeAvailable(values),
        _ => _unavailable,
      };
    } on MissingPluginException {
      return const OfflineSpeechInventory._(OfflineSpeechStatus.unsupported);
    } on PlatformException {
      return _unavailable;
    } on TimeoutException {
      return _unavailable;
    }
  }

  static OfflineSpeechInventory _decodeAvailable(List<Object?> values) {
    if (values.isEmpty || values.length > 256) return _unavailable;
    final voices = <OfflineSpeechVoice>{};
    for (final value in values) {
      if (value
          case final Map<Object?, Object?> voice &&
              {'id': final String id, 'language': final String language}
          when id.trim().isNotEmpty &&
              id.length <= 256 &&
              _languageTag.hasMatch(language) &&
              language != 'und') {
        final label = voice['name'];
        final name =
            label is String && label.trim().isNotEmpty && label.length <= 256
            ? label
            : id;
        voices.add((id: id, name: name, language: language));
      } else {
        return _unavailable;
      }
    }
    return OfflineSpeechInventory._(
      OfflineSpeechStatus.available,
      List.unmodifiable(voices),
    );
  }
}
