import 'dart:async';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../features/playback/domain/player_engine.dart';
import '../../features/playback/domain/video_recovery_engine.dart';
import '../../core/network/header_policy.dart';
import '../../core/network/network_target_policy.dart';
import '../../core/platform/close_resources.dart';
import '../gateway/media_gateway.dart';
import 'native_input_policy.dart';
import 'player_security.dart';

final class MediaKitEngine implements PlayerEngine, VideoRecoveryEngine {
  MediaKitEngine({
    bool videoOutput = true,
    this.gateway,
    this.isTrustedPlaylist,
    this.isTrustedResource,
    this.isFilteredPlaylist,
    this.networkTimeout = const Duration(seconds: 30),
    this.audioReadAhead,
    this.drainAudioOnEnd = false,
    this.stateInterval = const Duration(milliseconds: 50),
  }) {
    if (videoOutput) video = VideoController(player);
    if (videoOutput) {
      _subscriptions.add(
        player.stream.log.listen((log) {
          if ((log.prefix.startsWith('vo') || log.prefix == 'cplayer') &&
              (log.level == 'error' || log.level == 'fatal')) {
            _videoOutputFailed = true;
          }
        }),
      );
    }
    for (final stream in <Stream<dynamic>>[
      player.stream.position,
      player.stream.duration,
      player.stream.buffer,
      player.stream.playing,
      player.stream.buffering,
      player.stream.completed,
      player.stream.rate,
      player.stream.volume,
    ]) {
      _subscriptions.add(
        stream.listen((_) {
          _scheduleState();
        }),
      );
    }
  }
  final Player player = Player(
    configuration: const PlayerConfiguration(
      title: 'Zero Player',
      bufferSize: 8 * 1024 * 1024,
      protocolWhitelist: ['http', 'https', 'tcp', 'tls', 'crypto'],
    ),
  );
  late final VideoController video;
  final _states = StreamController<PlaybackSnapshot>.broadcast();
  final _subscriptions = <StreamSubscription<dynamic>>[];
  final MediaGateway? gateway;
  final bool Function(Uri)? isTrustedPlaylist;
  final bool Function(Uri)? isTrustedResource;
  final bool Function(Uri)? isFilteredPlaylist;

  /// A gateway may need more than mpv's five-second default to contact upstream.
  final Duration? networkTimeout;
  final Duration? audioReadAhead;
  final bool drainAudioOnEnd;
  final Duration stateInterval;
  GatewaySession? _session;
  late final _security = PlayerSecurity(
    setProperty: (key, value) =>
        (player.platform as NativePlayer).setProperty(key, value),
    getProperty: (key) => (player.platform as NativePlayer).getProperty(key),
    audioReadAhead: audioReadAhead,
    networkTimeout: networkTimeout,
  );
  Future<void>? _disposing;
  int _openRevision = 0;
  Timer? _stateTimer;
  bool _softwareDecoder = false;
  bool _videoOutputFailed = false;
  final _unavailableDiagnostics = <String>{};

  @override
  Future<void> useSoftwareDecoder() async {
    if (_disposing != null) return;
    await _setVerified('hwdec', 'no').timeout(const Duration(seconds: 3));
    _softwareDecoder = true;
  }

  @override
  Future<Map<String, Object?>> readVideoDiagnostics() async {
    if (_disposing != null) return const {};
    final native = player.platform as NativePlayer;
    final result = <String, Object?>{
      'softwareDecoder': _softwareDecoder,
      'videoOutputFailed': _videoOutputFailed,
    };
    for (final property in const [
      'vo-configured',
      'width',
      'height',
      'hwdec-current',
      'decoder-frame-drop-count',
      'frame-drop-count',
      'demuxer-cache-duration',
    ]) {
      if (_unavailableDiagnostics.contains(property)) continue;
      try {
        final value = await native
            .getProperty(property)
            .timeout(const Duration(milliseconds: 300));
        if (value.isEmpty && player.state.duration > Duration.zero) {
          _unavailableDiagnostics.add(property);
        }
        if (property == 'vo-configured') {
          if (value == 'yes' || value == 'no') {
            result[property] = value == 'yes';
          }
        } else if (property == 'hwdec-current') {
          if (RegExp(r'^[a-zA-Z0-9_-]{1,48}$').hasMatch(value)) {
            result[property] = value;
          }
        } else {
          final numeric = num.tryParse(value);
          if (numeric != null && numeric.isFinite) result[property] = numeric;
        }
      } catch (_) {
        /* Unavailable while loading, or unsupported by this mpv. */
      }
    }
    return result;
  }

  void _scheduleState() {
    if (_disposing != null || _states.isClosed) return;
    if (stateInterval == Duration.zero) {
      _states.add(snapshot);
      return;
    }
    _stateTimer ??= Timer(stateInterval, () {
      _stateTimer = null;
      if (!_states.isClosed) _states.add(snapshot);
    });
  }

  Future<void> _setVerified(String key, String value) async {
    final native = player.platform as NativePlayer;
    await native.setProperty(key, value);
    if (await native.getProperty('options/$key') != value) {
      throw StateError('播放器安全选项未生效：$key');
    }
  }

  @override
  Stream<PlaybackSnapshot> get states => _states.stream;
  @override
  PlaybackSnapshot get snapshot => PlaybackSnapshot(
    position: player.state.position,
    duration: player.state.duration,
    buffer: player.state.buffer,
    playing: player.state.playing,
    buffering: player.state.buffering,
    completed: player.state.completed,
    rate: player.state.rate,
    volume: player.state.volume,
  );

  @override
  Stream<Duration> get position => player.stream.position;
  @override
  Stream<Duration> get duration => player.stream.duration;
  @override
  Stream<bool> get playing => player.stream.playing;
  @override
  Stream<String> get errors => player.stream.error;
  @override
  Future<void> open(Uri uri, {Map<String, String> headers = const {}}) async {
    _videoOutputFailed = false;
    _unavailableDiagnostics.clear();
    NetworkTargetPolicy.validateUri(uri);
    if (_disposing != null) throw StateError('Player is closing');
    final revision = ++_openRevision;
    await _security.ensureReady();
    if (!_current(revision)) return;
    if (drainAudioOnEnd) {
      // Speech releases each sentence at EOF. With gapless output mpv can
      // signal completion while audio is still queued for the next item.
      await _setVerified('gapless-audio', 'no');
      if (!_current(revision)) return;
    }
    _releaseSession();
    try {
      await _openMedia(uri, headers, revision);
    } catch (_) {
      if (_current(revision)) _releaseSession();
      rethrow;
    }
  }

  bool _current(int revision) =>
      _disposing == null && revision == _openRevision;

  Future<void> _openMedia(
    Uri uri,
    Map<String, String> headers,
    int revision,
  ) async {
    final transport = gateway;
    if (transport != null &&
        !transport.isRegisteredResource(uri) &&
        isTrustedResource?.call(uri) != true &&
        isTrustedPlaylist?.call(uri) != true) {
      await transport.start();
      if (!_current(revision)) return;
      final session = _session = transport.createSession(
        HeaderPolicy({uri: headers}),
      )..cacheEnabled = false;
      uri = await session.openMedia(uri);
      headers = const {};
    }
    if (!_current(revision)) return;
    validateNativeInput(
      uri,
      registered:
          gateway?.isRegisteredResource(uri) == true ||
          isTrustedResource?.call(uri) == true ||
          isTrustedPlaylist?.call(uri) == true,
    );
    // media_kit.open writes a temporary playlist. A single trusted media item
    // can use add/loadfile directly, keeping external playlist access disabled.
    await _clearPlaylist();
    if (!_current(revision)) return;
    final trustedHls =
        gateway?.isRegisteredPlaylist(uri) == true ||
        isTrustedPlaylist?.call(uri) == true;
    // HLS needs nested reads. Only registered, rewritten manifests may use
    // them; force the HLS demuxer so a generic playlist cannot become loadfile.
    await _setVerified('access-references', trustedHls ? 'yes' : 'no');
    await _setVerified('demuxer', trustedHls ? 'lavf' : '');
    await _setVerified('demuxer-lavf-format', trustedHls ? 'hls' : '');
    await (player.platform as NativePlayer).setProperty(
      'demuxer-lavf-o',
      isFilteredPlaylist?.call(uri) == true ? 'live_start_index=0' : '',
    );
    if (!_current(revision)) return;
    await player.add(
      Media(uri.toString(), httpHeaders: HeaderPolicy.sanitize(headers)),
    );
    if (!_current(revision)) return;
    await player.jump(0);
    if (_current(revision)) await player.play();
  }

  @override
  Future<void> playOrPause() => player.playOrPause();
  @override
  Future<void> seek(Duration position) => player.seek(position);
  @override
  Future<void> setRate(double rate) => player.setRate(rate);
  @override
  Future<void> dispose() => _disposing ??= _dispose();

  Future<void> _dispose() async {
    _openRevision++;
    _stateTimer?.cancel();
    _releaseSession();
    await closeResources([
      for (final subscription in _subscriptions) subscription.cancel,
      player.dispose,
      _states.close,
    ]);
  }

  @override
  Future<void> play() => player.play();
  @override
  Future<void> pause() => player.pause();
  @override
  Future<void> stop() {
    _openRevision++;
    _releaseSession();
    return _clearPlaylist();
  }

  void _releaseSession() {
    final session = _session;
    _session = null;
    session?.close();
  }

  Future<void> _clearPlaylist() async {
    await player.stop();
    // media_kit 1.2.6 stop() clears libmpv's playlist but retains `current`.
    // add() appends to it: release old Media objects and start/header metadata.
    (player.platform as NativePlayer).current = <Media>[];
  }

  @override
  Future<void> setVolume(double volume) => player.setVolume(volume);
  @override
  Future<List<int>?> screenshot() => player.screenshot();
}
