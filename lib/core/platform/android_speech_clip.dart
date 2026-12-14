import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import '../network/cancellation_token.dart';

/// Plays an already validated, fixed-header PCM wave through Android AudioTrack.
final class AndroidSpeechClip {
  const AndroidSpeechClip([
    this._channel = const MethodChannel(
      'zero_player/android_speech_background',
    ),
  ]);

  final MethodChannel _channel;
  static int _serial = 0;
  static const _timeout = Duration(seconds: 3);

  Future<void> playWave(
    Uint8List wave,
    Duration duration,
    CancellationToken token,
    void Function() check,
    void Function() started,
  ) async {
    token.check();
    check();
    final header = ByteData.sublistView(wave);
    final channels = header.getUint16(22, Endian.little);
    final samples = Uint8List.sublistView(wave, 44);
    final frames = samples.length ~/ (2 * channels);
    final id = 'clip-${DateTime.now().microsecondsSinceEpoch}-${_serial++}';
    Future<void>? stopping;
    Future<void> stop() => stopping ??= _channel
        .invokeMethod<void>('stopClip', id)
        .timeout(_timeout);
    final unlink = token.listen(() => stop().ignore());
    try {
      final ready = await _channel
          .invokeMethod<bool>('startClip', {
            'id': id,
            'rate': header.getUint32(24, Endian.little),
            'channels': channels,
            'samples': samples,
          })
          .timeout(_timeout);
      token.check();
      check();
      if (ready != true) throw const FormatException('合成音频无法播放');
      started();
      final timer = Stopwatch()..start();
      while (timer.elapsed < duration + _timeout) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
        token.check();
        check();
        final position = await _channel
            .invokeMethod<int>('clipPosition', id)
            .timeout(_timeout);
        token.check();
        check();
        if (position == null || position < 0) {
          throw const FormatException('合成朗读已中断');
        }
        if (position >= frames) return;
      }
      throw const FormatException('合成音频未能播放完毕');
    } finally {
      unlink();
      await stop();
    }
  }
}
