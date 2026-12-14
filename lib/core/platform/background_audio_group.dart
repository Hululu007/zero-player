import 'package:flutter/foundation.dart';
import 'background_audio_session.dart';

/// The desktop tray controls whichever audio feature was most recently active.
final class BackgroundAudioGroup extends ChangeNotifier
    implements BackgroundAudioSession {
  BackgroundAudioGroup(Iterable<BackgroundAudioSession> sessions) {
    for (final session in sessions) {
      add(session);
    }
  }

  final _listeners = <BackgroundAudioSession, VoidCallback>{};
  BackgroundAudioSession? _current;
  BackgroundAudioSession? get current => _current?.active == true
      ? _current
      : _listeners.keys.where((session) => session.active).firstOrNull;

  void add(BackgroundAudioSession session) {
    if (_listeners.containsKey(session)) return;
    void changed() {
      if (session.active && (session.playing || session.loading)) {
        _current = session;
      }
      notifyListeners();
    }

    _listeners[session] = changed;
    session.addListener(changed);
    if (session.active) changed();
  }

  @override
  bool get active => current?.active ?? false;
  @override
  bool get loading => current?.loading ?? false;
  @override
  bool get playing => current?.playing ?? false;
  @override
  String get title => current?.title ?? '';
  @override
  Future<void> toggle() async => current?.toggle();
  @override
  Future<void> stop() async => current?.stop();
  @override
  void dispose() {
    for (final entry in _listeners.entries) {
      entry.key.removeListener(entry.value);
    }
    super.dispose();
  }
}
