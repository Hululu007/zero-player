import 'dart:async';

import '../../../core/network/cancellation_token.dart';
import '../../../core/platform/android_speech_clip.dart';
import '../../../media/gateway/offline_server.dart';
import '../../playback/domain/player_engine.dart';
import 'reader_local_speech.dart';

/// Serializes speech clips. Android plays bounded PCM directly. The desktop
/// player gets a separate capability URL revoked when its reader stops.
final class ReaderSpeechClipOutput {
  ReaderSpeechClipOutput(this.offline, this.createPlayer, {this.android});

  final OfflineServer offline;
  final PlayerEngine Function() createPlayer;
  final AndroidSpeechClip? android;
  PlayerEngine? _player;
  bool _closed = false;
  Future<void> _queue = Future.value();

  Future<void> get idle => _queue;

  Future<void> play(
    ReaderSpeechClip clip,
    CancellationToken token,
    void Function() check,
    void Function() started,
  ) {
    if (_closed) return Future.error(const RequestCancelled());
    return _enqueue(() => _play(clip, token, check, started));
  }

  Future<void> _enqueue(Future<void> Function() action) {
    final pending = _queue.then((_) => action());
    _queue = pending.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return pending;
  }

  Future<void> _play(
    ReaderSpeechClip clip,
    CancellationToken token,
    void Function() check,
    void Function() started,
  ) async {
    check();
    if (android case final output?) {
      return output.playWave(clip.bytes, clip.duration, token, check, started);
    }
    final session = await offline.openAudioBytes(clip.bytes);
    StreamSubscription<PlaybackSnapshot>? states;
    StreamSubscription<String>? errors;
    final done = Completer<Object?>();
    void finish(Object? result) {
      if (!done.isCompleted) done.complete(result);
    }

    final unlink = token.listen(() {
      session.close();
      finish(const RequestCancelled());
    });
    PlayerEngine? player;
    try {
      check();
      final engine = player = _player ??= createPlayer();
      var playing = false;
      states = engine.states.listen((state) {
        if (token.isCancelled || done.isCompleted) return;
        try {
          check();
          if (state.completed) {
            // A short clip can reach EOF before its playing snapshot is delivered.
            if (playing || state.position > Duration.zero) finish(null);
            return;
          }
          if (!playing &&
              state.playing &&
              !state.buffering &&
              state.duration > Duration.zero) {
            playing = true;
            started();
          }
        } on Exception catch (error) {
          finish(error);
        }
      });
      errors = engine.errors.listen((_) {
        finish(const FormatException('合成音频无法播放'));
      });
      final open = engine.open(session.uri).timeout(const Duration(seconds: 8));
      await Future.any<void>([open, done.future.then<void>((_) {})]);
      check();
      final result = await done.future.timeout(
        clip.duration + const Duration(seconds: 10),
        onTimeout: () => const FormatException('合成音频未报告有效的播放状态'),
      );
      check();
      if (result != null) throw result;
    } finally {
      unlink();
      session.close();
      await states?.cancel();
      await errors?.cancel();
      await player?.stop();
    }
  }

  Future<void> releasePlayer() => _enqueue(() async {
    final player = _player;
    _player = null;
    await player?.dispose();
  });

  Future<void> close() {
    if (_closed) return _queue;
    _closed = true;
    return releasePlayer();
  }
}
