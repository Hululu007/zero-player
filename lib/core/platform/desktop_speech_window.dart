import 'dart:async';

import 'package:flutter/services.dart';

import '../network/cancellation_token.dart';

/// A Windows session watch held only during explicitly detached speech.
final class DesktopSpeechWindow {
  DesktopSpeechWindow([
    this._channel = const MethodChannel('zero_player/desktop_speech_window'),
  ]);

  final MethodChannel _channel;
  static int _nextId = 0;
  static const _timeout = Duration(seconds: 2);
  DesktopSpeechHold? _current;

  Future<DesktopSpeechHold?> acquire(CancellationToken token) async {
    token.check();
    if (_current != null) return null;
    final hold = _current = DesktopSpeechHold._(this, ++_nextId);
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'blocked' &&
          call.arguments == hold._id &&
          identical(_current, hold)) {
        hold._invalidate();
      }
    });
    final unlink = token.listen(() => unawaited(hold.release()));
    var retained = false;
    try {
      final status = await _channel
          .invokeMethod<String>('watch', hold._id)
          .timeout(_timeout);
      token.check();
      if (status == 'blocked') hold._invalidate();
      retained = status == 'ready' || status == 'blocked';
      return retained ? hold : null;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    } on TimeoutException {
      return null;
    } finally {
      unlink();
      if (!retained) unawaited(hold.release());
    }
  }

  Future<void> _release(DesktopSpeechHold hold) async {
    if (!identical(_current, hold)) return;
    _current = null;
    _channel.setMethodCallHandler(null);
    try {
      await _channel.invokeMethod<void>('release', hold._id).timeout(_timeout);
    } on Exception {
      // A closing window can already have released its native watch.
    }
  }
}

final class DesktopSpeechHold {
  DesktopSpeechHold._(this._window, this._id);

  final DesktopSpeechWindow _window;
  final int _id;
  final _ended = Completer<void>();

  bool get allowed => !_ended.isCompleted;
  Future<void> get ended => _ended.future;

  void _invalidate() {
    if (!_ended.isCompleted) _ended.complete();
  }

  Future<void> release() {
    _invalidate();
    return _window._release(this);
  }
}
