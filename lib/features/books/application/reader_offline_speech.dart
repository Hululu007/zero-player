import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart'
    show
        AppLifecycleState,
        StringCharacters,
        WidgetsBinding,
        WidgetsBindingObserver;

import '../../../core/network/cancellation_token.dart';
import '../../../core/platform/android_speech_background.dart';
import '../../../core/platform/background_audio_session.dart';
import '../../../core/platform/desktop_speech_window.dart';
import '../../../core/platform/offline_speech_inventory.dart';
import '../domain/book_text_version.dart';
import 'reader_local_speech.dart';
import 'reader_speech_clip_output.dart';

enum ReaderSpeechStatus { idle, preparing, playing, paused, failed }

enum ReaderSpeechInterruption {
  access,
  otherPlayback,
  appBackground,
  desktopSession,
  deviceLock,
  audioFocus,
  readerChanged,
  audioOutput,
  cachedClipMissing,
}

typedef PrepareReaderSpeechClip =
    Future<ReaderSpeechClip> Function(String, CancellationToken);

typedef PrepareReaderSpeechDeparture =
    Future<ReaderSpeechBackgroundAccess> Function(CancellationToken);

typedef ReaderSpeechCachePlayback = ({
  ReaderSpeechBackgroundAccess access,
  PrepareReaderSpeechClip readClip,
});

typedef PrepareReaderSpeechCache =
    ReaderSpeechCachePlayback Function(
      ReaderSpeechBackgroundAccess,
      CancellationToken,
    );

final class ReaderSpeechDeparture {
  ReaderSpeechDeparture(this._allowed, this._prepare, {this._cached});

  bool Function() _allowed;
  PrepareReaderSpeechDeparture? _prepare;
  PrepareReaderSpeechCache? _cached;

  bool allowed() => _allowed();
}

typedef ReaderSpeechBackgroundAccess = ({
  String title,
  bool isPrivate,
  ReaderSpeechLocation location,
  bool Function() allowed,
  Listenable rules,
  Stream<void> revisions,
  Future<void> Function(CancellationToken) verify,
});

typedef ReaderSpeechLocation = ({
  String bookId,
  String chapterId,
  String? edition,
});

const _systemChunkLength = 900;
const _systemStartLimit = Duration(seconds: 8);
final _speechSentenceEnd = RegExp(r'[。！？!?]+|\.(?=\s|$)|[\r\n]+');

/// The native engine handles a single sentence at a time. The written
/// sentence's UTF-16 range stays independent of highlight and scroll choices.
final class ReaderOfflineSpeech extends ChangeNotifier
    with WidgetsBindingObserver
    implements BackgroundAudioSession {
  ReaderOfflineSpeech({
    this.takeAudio,
    this.clipOutput,
    this.desktopWindow,
    this.androidBackground,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final Future<void> Function(bool Function() current)? takeAudio;
  final ReaderSpeechClipOutput? clipOutput;
  final DesktopSpeechWindow? desktopWindow;
  final AndroidSpeechBackground? androidBackground;
  final DateTime Function() _now;
  static const _channel = MethodChannel('zero_player/platform');
  static int _serial = 0;
  ReaderSpeechStatus status = ReaderSpeechStatus.idle;
  String? message;
  bool highlight = true, follow = true;
  String _body = '';
  List<TextRange> _sentences = const [];
  int _position = 0;
  int _entry = 0;
  bool _closed = false;
  CancellationToken? _job;
  CancellationToken? _access;
  CancellationToken? _preparingDeparture;
  ReaderSpeechDeparture? _departure;
  ReaderSpeechBackgroundAccess? _background;
  bool _cachedBackground = false;
  DesktopSpeechHold? _desktopHold;
  AndroidSpeechHold? _androidHold;
  StreamSubscription<void>? _backgroundRevisions;
  Future<void>? _backgroundVerification;
  ReaderSpeechInterruption? _interruption;
  Future<void>? _halting;
  Timer? _stopTimer;
  DateTime? _stopAt;
  String? _utterance;
  String? _voice;
  bool _matchEachSentence = false;
  Map<String, String>? _voicesByLanguage;
  bool Function()? _allowed;
  PrepareReaderSpeechClip? _prepareClip;
  void Function()? _detachAccess;
  void Function()? _onRelease;
  void Function()? _onComplete;

  bool get visible => status != ReaderSpeechStatus.idle;
  @override
  bool get active =>
      _background?.allowed() == true &&
      _desktopHold?.allowed != false &&
      _androidHold?.allowed != false &&
      visible;
  @override
  bool get playing => active && status == ReaderSpeechStatus.playing;
  @override
  bool get loading => active && status == ReaderSpeechStatus.preparing;
  @override
  String get title => active ? _background!.title : '';
  ReaderSpeechInterruption? get interruption => _interruption;
  TextRange? get range => _sentences.elementAtOrNull(_position);
  bool get hasPrevious => _position > 0;
  bool get hasNext => _position + 1 < _sentences.length;
  DateTime? get stopAt => _stopAt;
  bool owns(CancellationToken? access) =>
      access != null && identical(access, _access);

  Future<void> start({
    required String body,
    required int start,
    int? end,
    required bool Function() allowed,
    required CancellationToken access,
    OfflineSpeechVoice? voice,
    bool matchEachSentence = false,
    bool startPaused = false,
    DateTime? stopAt,
    PrepareReaderSpeechClip? prepareClip,
    ReaderSpeechDeparture? departure,
    int maxChunkLength = _systemChunkLength,
    void Function()? onRelease,
    void Function()? onComplete,
  }) async {
    final entry = ++_entry;
    _interruption = null;
    await _stop();
    if (_closed || entry != _entry || !allowed() || access.isCancelled) {
      onRelease?.call();
      return;
    }
    final limit = end ?? body.length;
    if (start < 0 ||
        start >= limit ||
        limit > body.length ||
        !versionTextBoundary(body, start) ||
        !versionTextBoundary(body, limit)) {
      onRelease?.call();
      return;
    }
    try {
      _sentences = readerSpeechRanges(
        body,
        start,
        limit,
        maxChunkLength: maxChunkLength,
      );
    } on FormatException {
      onRelease?.call();
      rethrow;
    }
    if (_sentences.isEmpty) {
      onRelease?.call();
      return;
    }
    if (stopAt != null && !stopAt.isAfter(_now())) {
      _sentences = const [];
      onRelease?.call();
      return;
    }
    _body = body;
    _access = access;
    _voice = voice?.id;
    _matchEachSentence = matchEachSentence;
    _prepareClip = prepareClip;
    _departure = departure;
    _allowed = departure?.allowed ?? allowed;
    _onRelease = onRelease;
    _onComplete = onComplete;
    _detachAccess = access.listen(() => unawaited(stop()));
    _setStopAt(stopAt);
    if (startPaused) {
      _setStatus(ReaderSpeechStatus.paused, '继续时从当前句开始');
    } else {
      await _play();
    }
  }

  bool canContinueAway(CancellationToken? owner) =>
      owns(owner) &&
      _preparingDeparture == null &&
      _departure?._prepare != null &&
      _allowed?.call() == true &&
      _readyToLeave &&
      status != ReaderSpeechStatus.failed;

  bool get _readyToLeave =>
      _departure?._cached == null ||
      status == ReaderSpeechStatus.playing ||
      status == ReaderSpeechStatus.paused;

  Future<bool> continueAway(CancellationToken? owner) async {
    if (!canContinueAway(owner)) return false;
    final departure = _departure!;
    final prepare = departure._prepare!;
    final request = _preparingDeparture = CancellationToken();
    final access = CancellationToken();
    final unlinkOwner = owner!.listen(access.cancel);
    final unlinkRequest = request.listen(access.cancel);
    StreamSubscription<void>? revisions;
    DesktopSpeechHold? pendingWindow;
    AndroidSpeechHold? pendingAndroid;
    var changedDuringPreparation = false;
    notifyListeners();
    try {
      final source = await prepare(access);
      access.check();
      final cached = departure._cached?.call(source, access);
      final background = cached?.access ?? source;
      revisions = _watchSpeechRevisions(
        background,
        access,
        () => changedDuringPreparation = true,
      );
      await background.verify(access);
      pendingWindow = await desktopWindow?.acquire(access);
      if (status != ReaderSpeechStatus.paused) {
        pendingAndroid = await _acquireAndroid(
          background,
          access,
          cachedAudio: cached != null,
        );
      }
      access.check();
      if (cached != null && changedDuringPreparation) {
        changedDuringPreparation = false;
        await background.verify(access);
        access.check();
      }
      if (changedDuringPreparation) {
        throw const FormatException('书库记录已更新，请重试离页朗读');
      }
      final window = pendingWindow;
      if (window?.allowed == false) {
        throw const FormatException('Windows 会话已锁定或挂起，暂不能离页朗读');
      }
      if (!owns(owner) ||
          _closed ||
          !departure.allowed() ||
          !background.allowed() ||
          !_readyToLeave ||
          !_appForeground) {
        return false;
      }
      unlinkOwner();
      unlinkRequest();
      _detachAccess?.call();
      _access = access;
      _detachAccess = access.listen(() => unawaited(stop()));
      departure._allowed = () =>
          background.allowed() && window?.allowed != false;
      departure._prepare = null;
      departure._cached = null;
      if (cached != null) {
        _prepareClip = cached.readClip;
        _cachedBackground = true;
      }
      _background = background;
      _attachDesktop(window);
      pendingWindow = null;
      if (pendingAndroid case final hold?
          when hold.allowed && status != ReaderSpeechStatus.paused) {
        _attachAndroid(hold);
        pendingAndroid = null;
      }
      _backgroundRevisions = revisions;
      revisions = null;
      background.rules.addListener(_backgroundAccessChanged);
      WidgetsBinding.instance.addObserver(this);
      _onComplete = null;
      _onRelease?.call();
      _onRelease = null;
      notifyListeners();
      return true;
    } finally {
      unlinkOwner();
      unlinkRequest();
      if (!owns(access)) access.cancel();
      unawaited(pendingWindow?.release());
      unawaited(pendingAndroid?.release());
      unawaited(revisions?.cancel());
      if (identical(_preparingDeparture, request)) {
        _preparingDeparture = null;
        if (!_closed) notifyListeners();
      }
    }
  }

  StreamSubscription<void> _watchSpeechRevisions(
    ReaderSpeechBackgroundAccess background,
    CancellationToken access,
    void Function() onPendingChange,
  ) => background.revisions
      .asyncMap((_) async {
        if (owns(access)) {
          await _verifyBackground(background, access);
        } else {
          onPendingChange();
        }
      })
      .listen(
        (_) {},
        onError: (Object _, StackTrace _) {
          if (owns(access)) {
            unawaited(interrupt(ReaderSpeechInterruption.access));
          } else {
            onPendingChange();
          }
        },
      );

  void _attachDesktop(DesktopSpeechHold? hold) {
    _desktopHold = hold;
    if (hold == null) return;
    unawaited(
      hold.ended.then((_) {
        if (identical(_desktopHold, hold)) {
          unawaited(interrupt(ReaderSpeechInterruption.desktopSession));
        }
      }),
    );
  }

  Future<AndroidSpeechHold?> _acquireAndroid(
    ReaderSpeechBackgroundAccess background,
    CancellationToken token, {
    required bool cachedAudio,
  }) async {
    if (background.isPrivate ||
        (_prepareClip != null && !cachedAudio) ||
        !_appForeground) {
      return null;
    }
    return androidBackground?.acquire(
      token,
      utterance: _utterance,
      cachedAudio: cachedAudio,
    );
  }

  void _attachAndroid(AndroidSpeechHold hold) {
    _androidHold = hold;
    unawaited(
      hold.ended.then((reason) async {
        if (!identical(_androidHold, hold) || reason == null) return;
        await _interruptAndroid(reason);
      }),
    );
  }

  Future<void> _interruptAndroid(AndroidSpeechEnd reason) =>
      interrupt(switch (reason) {
        AndroidSpeechEnd.user => null,
        AndroidSpeechEnd.deviceLock => ReaderSpeechInterruption.deviceLock,
        AndroidSpeechEnd.audioFocus => ReaderSpeechInterruption.audioFocus,
        AndroidSpeechEnd.output => ReaderSpeechInterruption.audioOutput,
        AndroidSpeechEnd.service => ReaderSpeechInterruption.appBackground,
      });

  Future<void> _resumeAndroid(
    CancellationToken token,
    bool Function() allowed,
  ) async {
    final background = _background;
    if (background == null ||
        _androidHold != null ||
        androidBackground == null) {
      return;
    }
    final hold = await _acquireAndroid(
      background,
      token,
      cachedAudio: _cachedBackground,
    );
    if (hold == null) return;
    if (identical(_background, background) && !token.isCancelled && allowed()) {
      _attachAndroid(hold);
    } else {
      await hold.release();
    }
  }

  Future<void>? _releaseAndroid() {
    final hold = _androidHold;
    _androidHold = null;
    return hold?.release();
  }

  bool get _appForeground =>
      (WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed) ==
      AppLifecycleState.resumed;

  void _backgroundAccessChanged() {
    final background = _background;
    final access = _access;
    if (background == null || access == null) return;
    if (!background.allowed()) {
      unawaited(interrupt(ReaderSpeechInterruption.access));
    } else {
      unawaited(_verifyBackground(background, access));
    }
  }

  void readerOpened(ReaderSpeechLocation? location) {
    if (_background case final background?
        when location == null || background.location != location) {
      unawaited(interrupt(ReaderSpeechInterruption.readerChanged));
    }
  }

  Future<void> _verifyBackground(
    ReaderSpeechBackgroundAccess background,
    CancellationToken access,
  ) async {
    if (!owns(access)) return;
    final previous = _backgroundVerification;
    Future<void> check() async {
      await previous;
      if (owns(access)) await background.verify(access);
    }

    final verification = check().catchError((Object _) {
      if (owns(access)) {
        unawaited(interrupt(ReaderSpeechInterruption.access));
      }
    });
    _backgroundVerification = verification;
    try {
      await verification;
    } finally {
      if (identical(_backgroundVerification, verification)) {
        _backgroundVerification = null;
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_background == null || state == AppLifecycleState.resumed) return;
    if (_androidHold != null && state != AppLifecycleState.detached) {
      return;
    }
    if (_desktopHold?.allowed == true &&
        (state == AppLifecycleState.inactive ||
            state == AppLifecycleState.hidden)) {
      return;
    }
    unawaited(interrupt(ReaderSpeechInterruption.appBackground));
  }

  @override
  Future<void> toggle() =>
      status == ReaderSpeechStatus.paused ? resume() : pause();

  Future<void> _play() async {
    final allowed = _allowed;
    if (_closed || allowed == null || !allowed()) return;
    final token = _job = CancellationToken();
    final system = _prepareClip == null;
    _setStatus(ReaderSpeechStatus.preparing);
    try {
      if (system && _voice == null && _voicesByLanguage == null) {
        final installed = await _installedVoices();
        token.check();
        _voicesByLanguage = installed;
        if (!_matchEachSentence) _voice = _voiceFor(range!);
      }
      await _requirePlayback(token, allowed);
      token.check();
      if (system) _voiceFor(range!);
      await takeAudio?.call(() => !token.isCancelled && allowed());
      if (_background != null) {
        await _resumeAndroid(token, allowed);
      }
      while (_position < _sentences.length) {
        await _requirePlayback(token, allowed);
        token.check();
        final sentence = _sentences[_position];
        final prepareClip = _prepareClip;
        if (prepareClip == null) {
          await _speak(sentence, _voiceFor(sentence), token, allowed);
        } else {
          await _playClip(sentence, prepareClip, token, allowed);
        }
        token.check();
        _position++;
      }
      if (identical(_job, token)) {
        if (allowed()) _onComplete?.call();
        await stop();
      }
    } on ReaderSpeechCacheMiss {
      if (identical(_job, token)) {
        await interrupt(ReaderSpeechInterruption.cachedClipMissing);
      }
    } on RequestCancelled {
      if (identical(_job, token)) await stop();
    } on FormatException catch (error) {
      if (identical(_job, token)) _fail(error.message);
    } catch (_) {
      if (identical(_job, token)) {
        _fail(system ? '系统朗读未能启动或继续' : '合成朗读未能启动或继续');
      }
    }
  }

  Future<void> _requirePlayback(
    CancellationToken token,
    bool Function() allowed,
  ) async {
    var pending = _backgroundVerification;
    while (pending != null) {
      await pending;
      token.check();
      pending = _backgroundVerification;
    }
    token.check();
    if (!allowed()) throw const RequestCancelled();
  }

  Future<void> _playClip(
    TextRange sentence,
    PrepareReaderSpeechClip prepareClip,
    CancellationToken token,
    bool Function() allowed,
  ) async {
    final output = clipOutput;
    if (output == null) throw const FormatException('合成音频播放器暂不可用');
    void check() {
      token.check();
      if (!allowed()) throw const RequestCancelled();
    }

    check();
    _setStatus(ReaderSpeechStatus.preparing);
    final clip = await prepareClip(
      _body.substring(sentence.start, sentence.end),
      token,
    );
    check();
    await output.play(
      clip,
      token,
      check,
      () => _setStatus(ReaderSpeechStatus.playing),
    );
  }

  Future<Map<String, String>> _installedVoices() async {
    final inventory = await OfflineSpeechInventory.query();
    if (inventory.status != OfflineSpeechStatus.available) {
      throw FormatException(switch (inventory.status) {
        OfflineSpeechStatus.noEngine => '设备没有可用的系统语音引擎',
        OfflineSpeechStatus.noOfflineVoices => '设备没有已安装的离线音色',
        _ => '系统离线语音暂不可用',
      });
    }
    final indexed = <String, String>{};
    for (final voice in inventory.voices) {
      indexed.putIfAbsent(
        voice.language.split('-').first.toLowerCase(),
        () => voice.id,
      );
    }
    return indexed;
  }

  String _voiceFor(TextRange sentence) {
    if (_voice case final voice?) return voice;
    final language = _language(_body.substring(sentence.start, sentence.end));
    final voice = _voicesByLanguage?[language];
    if (voice == null) throw FormatException('设备缺少 $language 离线音色');
    return voice;
  }

  Future<void> _speak(
    TextRange range,
    String voice,
    CancellationToken token,
    bool Function() allowed,
  ) async {
    if (status != ReaderSpeechStatus.preparing) {
      _setStatus(ReaderSpeechStatus.preparing);
    }
    final id = _utterance =
        '${DateTime.now().microsecondsSinceEpoch}-${_serial++}';
    final started = await _channel
        .invokeMethod<bool>('offlineSpeechSpeak', {
          'id': id,
          'voice': voice,
          'text': _body.substring(range.start, range.end),
          if (_androidHold case final hold?) 'background': hold.id,
        })
        .timeout(_systemStartLimit);
    token.check();
    if (!allowed()) throw const RequestCancelled();
    if (started != true) {
      if (androidBackground != null) await _speechStatus(id, token);
      throw const FormatException('无法使用当前系统音色');
    }
    final startDeadline = _now().add(_systemStartLimit);
    while (!token.isCancelled && allowed()) {
      switch (await _speechStatus(id, token)) {
        case 'complete':
          return;
        case 'speaking':
          if (status != ReaderSpeechStatus.playing && allowed()) {
            _setStatus(ReaderSpeechStatus.playing);
          }
        case 'preparing':
          if (!_now().isBefore(startDeadline)) {
            throw const FormatException('系统语音长时间未开始，已停止朗读');
          }
        default:
          throw const FormatException('系统朗读已中断');
      }
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
    throw const RequestCancelled();
  }

  Future<String?> _speechStatus(String id, CancellationToken token) async {
    final current = await _channel
        .invokeMethod<String>('offlineSpeechStatus', id)
        .timeout(const Duration(seconds: 3));
    token.check();
    if (androidSpeechEnd(current) case final reason?) {
      await _interruptAndroid(reason);
      throw const RequestCancelled();
    }
    return current;
  }

  Future<void> pause() async {
    if (status != ReaderSpeechStatus.playing &&
        status != ReaderSpeechStatus.preparing) {
      return;
    }
    final stopped = _halt();
    final released = _releaseAndroid();
    _setStatus(ReaderSpeechStatus.paused, '继续时从当前句开始');
    await Future.wait([stopped, ?released]);
  }

  Future<void> resume() async {
    if (status != ReaderSpeechStatus.paused) return;
    final entry = _entry;
    await _halting;
    if (entry == _entry && status == ReaderSpeechStatus.paused) await _play();
  }

  Future<void> step(int direction) async {
    final next = _position + direction;
    if (next < 0 ||
        next >= _sentences.length ||
        _job == null && status != ReaderSpeechStatus.paused) {
      return;
    }
    final running = status != ReaderSpeechStatus.paused;
    final entry = _entry;
    final stopped = _halt();
    _position = next;
    if (running) {
      await stopped;
      if (entry == _entry &&
          visible &&
          status != ReaderSpeechStatus.paused &&
          _job == null) {
        await _play();
      }
    } else if (!_closed) {
      notifyListeners();
    }
  }

  void setHighlight(bool value) {
    highlight = value;
    if (!_closed) notifyListeners();
  }

  void setFollow(bool value) {
    follow = value;
    if (!_closed) notifyListeners();
  }

  void setStopAfter(Duration? delay) {
    if (_closed || _access == null || status == ReaderSpeechStatus.failed) {
      return;
    }
    _setStopAt(delay == null ? null : _now().add(delay));
    notifyListeners();
  }

  void _setStopAt(DateTime? time) {
    _stopTimer?.cancel();
    _stopAt = time;
    _stopTimer = time == null
        ? null
        : Timer(time.difference(_now()), () => unawaited(stop()));
  }

  @override
  Future<void> stop() => interrupt(null);

  Future<void> interrupt(ReaderSpeechInterruption? reason) async {
    if (visible || _background != null || reason == null) {
      _interruption = reason;
    }
    _entry++;
    await _stop();
  }

  Future<void> _stop() async {
    final stopped = _halt();
    final released = _releaseAndroid();
    _resetText();
    _access = null;
    _setStatus(ReaderSpeechStatus.idle);
    await Future.wait([stopped, ?released]);
  }

  Future<void> stopOwned(CancellationToken? access) async {
    if (owns(access)) await stop();
  }

  Future<void> _halt() async {
    final job = _job;
    _job = null;
    job?.cancel();
    final id = _utterance;
    _utterance = null;
    final earlier = _halting;
    final release = id != null
        ? _stopNative(id)
        : _prepareClip == null
        ? null
        : clipOutput?.idle;
    if (release == null) {
      await earlier;
      return;
    }
    final pending = _halting = earlier == null
        ? release
        : earlier.then((_) => release);
    try {
      await pending;
    } finally {
      if (identical(_halting, pending)) _halting = null;
    }
  }

  Future<void> _stopNative(String id) async {
    try {
      await _channel
          .invokeMethod<void>('offlineSpeechStop', id)
          .timeout(const Duration(seconds: 3));
    } catch (_) {
      // The native engine can already have been released by the platform.
    }
  }

  void _resetText() {
    _preparingDeparture?.cancel();
    _preparingDeparture = null;
    _setStopAt(null);
    _detachAccess?.call();
    _detachAccess = null;
    if (_background case final background?) {
      _background = null;
      final window = _desktopHold;
      _desktopHold = null;
      unawaited(window?.release());
      background.rules.removeListener(_backgroundAccessChanged);
      unawaited(_backgroundRevisions?.cancel());
      _backgroundRevisions = null;
      _backgroundVerification = null;
      WidgetsBinding.instance.removeObserver(this);
      _access?.cancel();
    }
    _departure = null;
    final released = _onRelease;
    _onRelease = null;
    _onComplete = null;
    _allowed = null;
    _sentences = const [];
    _body = '';
    _position = 0;
    _voice = null;
    _voicesByLanguage = null;
    _matchEachSentence = false;
    _prepareClip = null;
    _cachedBackground = false;
    released?.call();
  }

  void _fail(String detail) {
    if (_background != null) {
      _interruption = ReaderSpeechInterruption.audioOutput;
    }
    unawaited(_halt());
    unawaited(_releaseAndroid());
    _resetText();
    _setStatus(ReaderSpeechStatus.failed, detail);
  }

  void _setStatus(ReaderSpeechStatus next, [String? detail]) {
    status = next;
    message = detail;
    if (!_closed) notifyListeners();
  }

  @override
  void dispose() {
    _closed = true;
    unawaited(stop());
    super.dispose();
  }

  static String _language(String text) {
    if (RegExp(r'[\u3040-\u30ff]').hasMatch(text)) return 'ja';
    if (RegExp(r'[\uac00-\ud7a3]').hasMatch(text)) return 'ko';
    if (RegExp(r'[\u3400-\u9fff]').hasMatch(text)) return 'zh';
    if (RegExp(r'[\u0400-\u04ff]').hasMatch(text)) return 'ru';
    return 'en';
  }
}

List<TextRange> readerSpeechRanges(
  String body,
  int start,
  int end, {
  int maxChunkLength = _systemChunkLength,
}) {
  if (maxChunkLength < 2) throw const FormatException('朗读片段长度无效');
  final sentences = <TextRange>[];
  var cursor = start;
  void append(int limit) {
    while (cursor < limit) {
      var cut = (cursor + maxChunkLength).clamp(cursor, limit);
      if (cut < limit && maxChunkLength != _systemChunkLength) {
        var boundary = cursor;
        for (final character in body.substring(cursor, limit).characters) {
          if (boundary + character.length > cut) break;
          boundary += character.length;
        }
        if (boundary == cursor) throw const FormatException('选区含有超过单段长度的组合文字');
        cut = boundary;
      } else if (!versionTextBoundary(body, cut)) {
        cut--;
      }
      final text = body.substring(cursor, cut);
      if (text.trim().isNotEmpty) {
        sentences.add(
          TextRange(
            start: cursor + text.length - text.trimLeft().length,
            end: cursor + text.trimRight().length,
          ),
        );
      }
      cursor = cut;
    }
  }

  for (final match in _speechSentenceEnd.allMatches(body, start)) {
    if (match.end > end) break;
    append(match.end);
  }
  append(end);
  return sentences;
}
