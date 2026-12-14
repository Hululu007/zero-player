import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../../core/network/cancellation_token.dart';
import '../../../core/persistence/metadata_domain.dart';
import '../../settings/data/model_scene_bindings.dart';
import '../../settings/data/model_service_store.dart';
import '../../supervision/application/external_sharing_policy.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../data/book_assistant_usage_store.dart';
import '../domain/book_assistant.dart';
import '../domain/book_text_version.dart';
import 'book_model_authorization.dart';
import 'book_model_transport.dart';
import 'book_speech_request.dart';
import 'reader_local_speech.dart';
import 'reader_offline_speech.dart';

/// An injected, in-process speech service. The app supplies no credential.
typedef LocalSpeechSynthesis =
    Stream<Uint8List> Function(
      OpenAiSpeechRequest request,
      String requestId,
      CancellationToken token,
    );

final class BookConfiguredSpeech {
  BookConfiguredSpeech(
    this.cache, {
    this.synthesize,
    this.transport,
    this.budget = const BookAssistantBudget(),
  });

  final ReaderSpeechCache cache;
  final LocalSpeechSynthesis? synthesize;
  final BookModelTransport? transport;
  final BookAssistantBudget budget;
  final _playbacks = <ConfiguredSpeechPlayback>{};
  bool _closed = false;

  Future<void> stop() async {
    await Future.wait(_playbacks.toList().map((playback) => playback.close()));
  }

  Future<void> close() {
    _closed = true;
    return stop();
  }

  bool supports(BookModelPreflight plan) =>
      !_closed &&
      plan.scene == ModelScene.speech &&
      plan.permission == ExternalSharingDecision.allowed &&
      BookSpeechRequest.versionFor(plan.binding?.service?.protocol) != null;

  ConfiguredSpeechSelection open(
    BookModelAuthorization authorization,
    BookModelPreflight plan,
    void Function(String) checkText, {
    Future<bool> Function()? canDispatch,
    bool Function(String)? cachedTextAllowed,
  }) {
    if (!supports(plan) || !identical(cache.store, authorization.store)) {
      throw const FormatException('所选配置暂不支持此书的 AI 朗读');
    }
    authorization.checkAllowed(plan);
    return ConfiguredSpeechSelection._(
      this,
      authorization,
      plan,
      checkText,
      canDispatch,
      cachedTextAllowed,
    );
  }
}

typedef _SpeechPart = ({String identity, BookSpeechRequest request});

typedef ConfiguredSpeechOptions = ({
  String binding,
  ModelSpeechVoice voice,
  double speed,
  String instructions,
});

final class ConfiguredSpeechPreview {
  ConfiguredSpeechPreview._(
    this._selection,
    this._parts,
    this._missing,
    this.options,
    this.usage,
    this.partCount,
    this.cachedParts,
  );

  final ConfiguredSpeechSelection _selection;
  final Map<String, _SpeechPart> _parts;
  final Set<String> _missing;
  final ConfiguredSpeechOptions options;
  String get variation => options.instructions;
  final BookAssistantUsage usage;
  final int partCount;
  final int cachedParts;
  bool _started = false;

  int get newRequests => _missing.length;
  int get characters =>
      requests.fold(0, (sum, request) => sum + request.characters);
  int get bytes => requests.fold(0, (sum, request) => sum + request.byteLength);
  Uri get endpoint => _parts.values.first.request.endpoint;
  Iterable<BookSpeechRequest> get requests =>
      _missing.map((text) => _parts[text]!.request);
  bool get withinBudget =>
      newRequests == 0 ||
      usage.requests + newRequests <= usage.budget.requests &&
          usage.characters + characters <= usage.budget.characters;
}

final class ConfiguredSpeechSelection {
  ConfiguredSpeechSelection._(
    this._assistant,
    this.authorization,
    this.plan,
    this._checkText,
    this._canDispatch,
    this._cachedTextAllowed,
  );

  final BookConfiguredSpeech _assistant;
  final BookModelAuthorization authorization;
  final BookModelPreflight plan;
  final void Function(String) _checkText;
  final Future<bool> Function()? _canDispatch;
  final bool Function(String)? _cachedTextAllowed;
  // Long sentences are split to fit the bounded playback clip.
  static const maxChunkLength = 80;
  static const maxSelectionLength = 4096;
  static int chunkLengthFor(ModelServiceProtocol protocol) =>
      protocol == ModelServiceProtocol.azureSpeech ? 24 : maxChunkLength;

  static int windowEnd(
    String body,
    int start, {
    required int maxParts,
    required int chunkLength,
  }) {
    if (maxParts < 1) throw const FormatException('语音请求次数上限无效');
    var limit = (start + maxSelectionLength).clamp(start, body.length);
    if (!versionTextBoundary(body, limit)) limit--;
    final ranges = readerSpeechRanges(
      body,
      start,
      limit,
      maxChunkLength: chunkLength,
    );
    return ranges.length <= maxParts ? limit : ranges[maxParts - 1].end;
  }

  ModelService get service => plan.binding!.service!;
  bool get usesAzureVoice =>
      service.protocol == ModelServiceProtocol.azureSpeech;
  String get defaultVoiceId => usesAzureVoice ? service.model : 'alloy';
  bool get _usesFixture => !usesAzureVoice && _assistant.synthesize != null;
  bool get canSynthesize => _usesFixture || _assistant.transport != null;
  bool get sendsToService => !_usesFixture && _assistant.transport != null;
  BookAssistantBudget get budget => _assistant.budget;
  late final _usage = BookAssistantUsageStore(
    authorization.store,
    'model-${service.id}',
    budget,
  );

  void check([ConfiguredSpeechPreview? preview]) {
    if (_assistant._closed) throw const RequestCancelled();
    if (preview != null && !identical(this, preview._selection)) {
      throw const FormatException('请重新预览当前选区的朗读请求');
    }
    authorization.checkAllowed(plan);
    _checkText(authorization.speechText.text);
    if (preview case final draft? when draft.variation.isNotEmpty) {
      _checkText(draft.variation);
    }
  }

  Future<void> validate([ConfiguredSpeechPreview? preview]) async {
    check(preview);
    await authorization.validateAllowed(plan);
    check(preview);
  }

  Future<ConfiguredSpeechPreview> preview({
    required ModelSpeechVoice voice,
    required double speed,
    required String instructions,
    required CancellationToken token,
  }) => authorization.store.db.transaction(() async {
    final variation = instructions.trim();
    final binding = plan.binding?.choice.signature;
    if (binding == null) throw const FormatException('语音模型配置需要重新检查');
    final options = (
      binding: binding,
      voice: voice,
      speed: speed,
      instructions: variation,
    );
    final scope = authorization.speechText;
    final quote = scope.text;
    if (quote.length > maxSelectionLength) {
      throw const FormatException('选区过长，请分段确认 AI 朗读');
    }
    void require() {
      token.check();
      check();
      if (variation.isNotEmpty) _checkText(variation);
    }

    require();
    await validate();
    final chunkLength = chunkLengthFor(service.protocol);
    final texts = readerSpeechRanges(
      quote,
      0,
      quote.length,
      maxChunkLength: chunkLength,
    ).map((range) => quote.substring(range.start, range.end)).toList();
    if (texts.isEmpty) throw const FormatException('该选区没有可朗读正文');
    final parts = <String, _SpeechPart>{};
    final missing = <String>{};
    for (final text in texts.toSet()) {
      require();
      final request = BookSpeechRequest.forService(
        service,
        text: text,
        voice: voice,
        speed: speed,
        instructions: variation,
      );
      final identity = versionTextDigest(
        jsonEncode([
          BookSpeechRequest.versionFor(request.protocol)!,
          chunkLength,
          options.binding,
          scope.displayVersion,
          request.endpoint.toString(),
          request.body,
        ]),
      );
      parts[text] = (identity: identity, request: request);
      final known = await _assistant.cache.readClip(
        authorization.book,
        identity,
        require,
      );
      if (known == null) missing.add(text);
    }
    final usage = await _usage.usage();
    require();
    return ConfiguredSpeechPreview._(
      this,
      Map.unmodifiable(parts),
      Set.unmodifiable(missing),
      options,
      usage,
      texts.length,
      texts.where((text) => !missing.contains(text)).length,
    );
  });

  Future<void> setLimits(
    ConfiguredSpeechPreview preview,
    BookAssistantBudget limits,
    CancellationToken token,
  ) => authorization.store.db.atomic(() async {
    token.check();
    await validate(preview);
    await _usage.setLimits(limits, () {
      token.check();
      authorization.policy.supervision.require(SensitiveOperation.settings);
      check(preview);
    });
  });

  Future<ConfiguredSpeechPlayback> start(
    ConfiguredSpeechPreview preview,
    CancellationToken lifetime, {
    Listenable? changes,
  }) async {
    lifetime.check();
    await validate(preview);
    lifetime.check();
    if (preview._started || !preview.withinBudget) {
      throw const FormatException('请重新预览朗读请求和本次用量');
    }
    if (preview.newRequests > 0 && !canSynthesize) {
      throw const FormatException('合成服务尚未接通');
    }
    preview._started = true;
    final playback = ConfiguredSpeechPlayback._(
      this,
      preview,
      lifetime,
      changes,
    );
    _assistant._playbacks.add(playback);
    return playback;
  }
}

final class ConfiguredSpeechPlayback {
  ConfiguredSpeechPlayback._(
    this._selection,
    this._preview,
    this.lifetime,
    Listenable? changes,
  ) : _remaining = {..._preview._missing} {
    final authorization = _selection.authorization;
    final listeners = Listenable.merge([
      authorization.policy,
      authorization.store.vault,
      changes,
    ]);
    void checkAccess() {
      if (!allowed()) lifetime.cancel();
    }

    listeners.addListener(checkAccess);
    final metadata = authorization.store.db
        .changesFor(const {'app_meta'})
        .listen((_) {
          if (lifetime.isCancelled) return;
          _track(
            authorization
                .validateSpeechChange(_selection.plan)
                .then<void>((_) {}, onError: (Object _) => lifetime.cancel()),
          );
        });
    lifetime.listen(() {
      listeners.removeListener(checkAccess);
      _generated.clear();
      _closing = Future.wait([metadata.cancel(), ..._work]).then((_) {
        _selection._assistant._playbacks.remove(this);
      });
    });
  }

  final ConfiguredSpeechSelection _selection;
  final ConfiguredSpeechPreview _preview;
  final CancellationToken lifetime;
  ConfiguredSpeechOptions get options => _preview.options;
  int get maxChunkLength =>
      ConfiguredSpeechSelection.chunkLengthFor(_selection.service.protocol);
  final Set<String> _remaining;
  final _generated = <String, ReaderSpeechClip>{};
  final _work = <Future<void>>{};
  Future<void>? _closing;

  void _track<T>(Future<T> task) {
    final drained = task.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _work.add(drained);
    unawaited(
      drained.then<void>((_) {
        _work.remove(drained);
      }),
    );
  }

  Future<void> close() {
    lifetime.cancel();
    return _closing!;
  }

  bool allowed() {
    try {
      lifetime.check();
      _selection.check(_preview);
      return true;
    } catch (_) {
      return false;
    }
  }

  PrepareReaderSpeechCache? get cachedPlayback =>
      _selection._cachedTextAllowed == null ? null : _cachedPlayback;

  ReaderSpeechCachePlayback _cachedPlayback(
    ReaderSpeechBackgroundAccess source,
    CancellationToken lifetime,
  ) {
    final assistant = _selection._assistant;
    final textAllowed = _selection._cachedTextAllowed!;
    final plan = _selection.plan;
    final original = _selection.authorization;
    final book = original.book;
    final cache = assistant.cache;
    final revision = cache.clearRevision(book);
    final identities = {
      for (final part in _preview._parts.entries) part.key: part.value.identity,
    };
    final text = original.speechText.text;
    final variation = _preview.variation;
    final authorization = original.forCachedSpeech(
      checkScope: () {
        lifetime.check();
        if (assistant._closed ||
            source.isPrivate ||
            !source.allowed() ||
            cache.clearRevision(book) != revision ||
            !textAllowed(text) ||
            (variation.isNotEmpty && !textAllowed(variation))) {
          throw const ContentBlocked();
        }
      },
      validateSource: () => source.verify(lifetime),
    );

    bool allowed() {
      try {
        authorization.checkAllowed(plan);
        return true;
      } on Exception {
        return false;
      }
    }

    Future<void> verify(CancellationToken active) async {
      active.check();
      authorization.checkAllowed(plan);
      await source.verify(active);
      await authorization.validateBinding(plan);
      active.check();
    }

    return (
      access: (
        title: source.title,
        isPrivate: source.isPrivate,
        location: source.location,
        allowed: allowed,
        rules: Listenable.merge([source.rules, authorization.policy]),
        revisions: authorization.store.db.changesFor(const {'app_meta'}),
        verify: verify,
      ),
      readClip: (sentence, active) async {
        final identity = identities[sentence];
        if (identity == null) throw const FormatException('实际朗读范围与已确认的选区不同');
        await verify(active);
        return await cache.readClip(book, identity, () {
              active.check();
              authorization.checkAllowed(plan);
            }) ??
            (throw const ReaderSpeechCacheMiss());
      },
    );
  }

  Future<ReaderSpeechClip> prepare(String sentence, CancellationToken job) {
    if (lifetime.isCancelled || job.isCancelled) {
      return Future.error(const RequestCancelled());
    }
    final pending = withLinkedCancellation(lifetime, job, (token) async {
      final part = _preview._parts[sentence];
      if (part == null) throw const FormatException('实际朗读范围与已确认的选区不同');
      void check() {
        token.check();
        _selection.check(_preview);
      }

      Future<void> validate() async {
        await _selection.validate(_preview);
        check();
      }

      if (_generated[sentence] case final generated?) {
        await validate();
        return generated;
      }
      return _selection._assistant.cache.obtain(
        book: _selection.authorization.book,
        identity: part.identity,
        token: token,
        check: check,
        validate: validate,
        synthesize: () async {
          if (_generated[sentence] case final generated?) {
            await validate();
            return generated;
          }
          return _synthesize(sentence, part, token, check, validate);
        },
        onGenerated: (clip) {
          if (_preview._missing.contains(sentence) &&
              !_remaining.contains(sentence)) {
            _generated[sentence] = clip;
          }
        },
      );
    });
    _track(pending);
    return pending;
  }

  Future<ReaderSpeechClip> _synthesize(
    String sentence,
    _SpeechPart part,
    CancellationToken token,
    void Function() check,
    Future<void> Function() validate,
  ) async {
    final db = _selection.authorization.store.db;
    final synthesize = _selection._assistant.synthesize;
    if (!_selection.canSynthesize || !_remaining.contains(sentence)) {
      throw const FormatException('本句需要新的合成请求，请重新预览并确认用量');
    }
    Future<void> requireNetwork() async {
      if (await _selection._canDispatch?.call() == false) {
        throw const FormatException('当前为计费网络，AI 朗读的新合成已暂停');
      }
      check();
    }

    await requireNetwork();
    await db.atomic(
      () async {
        await validate();
        if (!_remaining.contains(sentence)) {
          throw const FormatException('本句已使用本次请求额度，请重新预览后重试');
        }
        db.beforeCommit(check);
        await _selection._usage.reserve(
          part.request.characters,
          limitMessage: '模型的今日用量已达到上限',
        );
        db.afterCommit(() => _remaining.remove(sentence));
      },
      tables: {'app_meta'},
      metadataDomains: {MetadataDomain.books},
    );
    await validate();
    Future<void> checkBudgetAndNetwork() async {
      check();
      final usage = await _selection._usage.usage();
      if (usage.requests > usage.budget.requests ||
          usage.characters > usage.budget.characters) {
        throw const FormatException('模型的今日用量已达到上限');
      }
      await requireNetwork();
    }

    final request = part.request;
    final Stream<Uint8List> audio;
    if (synthesize != null && request is OpenAiSpeechRequest) {
      await checkBudgetAndNetwork();
      final id = versionTextDigest(
        '${_selection.authorization.book.id}:${part.identity}',
      );
      audio = synthesize(request, id, token);
    } else {
      audio = _selection._assistant.transport!.synthesize(request, (
        authorization: _selection.authorization,
        plan: _selection.plan,
        check: check,
        checkBudgetAndNetwork: checkBudgetAndNetwork,
      ), token);
    }
    return request.readClip(audio, token, check);
  }
}
