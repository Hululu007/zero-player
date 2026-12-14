import 'dart:async';

import 'package:flutter/services.dart';

import '../network/cancellation_token.dart';

enum AndroidSpeechEnd { user, deviceLock, audioFocus, output, service }

AndroidSpeechEnd? androidSpeechEnd(Object? value) => switch (value) {
  'user' => AndroidSpeechEnd.user,
  'deviceLock' => AndroidSpeechEnd.deviceLock,
  'audioFocus' => AndroidSpeechEnd.audioFocus,
  'output' => AndroidSpeechEnd.output,
  'service' => AndroidSpeechEnd.service,
  _ => null,
};

/// Holds the Android playback service only for an explicitly detached session.
final class AndroidSpeechBackground {
  AndroidSpeechBackground([
    this._channel = const MethodChannel(
      'zero_player/android_speech_background',
    ),
  ]);

  static const _timeout = Duration(seconds: 5);
  static int _serial = 0;
  final MethodChannel _channel;
  AndroidSpeechHold? _current;

  Future<AndroidSpeechHold?> acquire(
    CancellationToken token, {
    String? utterance,
    bool cachedAudio = false,
  }) async {
    token.check();
    if (_current != null) return null;
    final id = 'android-${DateTime.now().microsecondsSinceEpoch}-${_serial++}';
    final hold = _current = AndroidSpeechHold._(this, id);
    _channel.setMethodCallHandler((call) async {
      final data = call.arguments;
      if (!identical(_current, hold) ||
          call.method != 'ended' ||
          data is! Map ||
          data['id'] != id) {
        return;
      }
      hold._finish(
        androidSpeechEnd(data['reason']) ?? AndroidSpeechEnd.service,
      );
    });
    final unlink = token.listen(() => unawaited(hold.release()));
    var retained = false;
    try {
      final ready = await _channel
          .invokeMethod<bool>('start', {
            'id': id,
            'utterance': utterance,
            if (cachedAudio) 'cachedAudio': true,
          })
          .timeout(_timeout);
      token.check();
      retained = ready == true && hold.allowed;
      return retained ? hold : null;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    } on TimeoutException {
      return null;
    } finally {
      unlink();
      if (!retained) await hold.release();
    }
  }

  Future<void> _release(AndroidSpeechHold hold) async {
    if (!identical(_current, hold)) return;
    _current = null;
    _channel.setMethodCallHandler(null);
    try {
      await _channel.invokeMethod<void>('release', hold.id).timeout(_timeout);
    } on Exception {
      // The Activity can already have shut down this playback service.
    }
  }
}

final class AndroidSpeechHold {
  AndroidSpeechHold._(this._background, this.id);

  final AndroidSpeechBackground _background;
  final String id;
  final _ended = Completer<AndroidSpeechEnd?>();

  bool get allowed => !_ended.isCompleted;
  Future<AndroidSpeechEnd?> get ended => _ended.future;

  void _finish(AndroidSpeechEnd? reason) {
    if (!_ended.isCompleted) _ended.complete(reason);
  }

  Future<void> release() {
    _finish(null);
    return _background._release(this);
  }
}
