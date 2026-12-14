import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../../settings/data/model_scene_bindings.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../../supervision/presentation/sensitive_action.dart';
import '../application/book_configured_speech.dart';
import '../application/book_model_authorization.dart';
import 'book_chapter_translation_dialog.dart';
import 'book_model_preflight_dialog.dart';

Future<ConfiguredSpeechPreview?> showBookConfiguredSpeech(
  BuildContext context,
  ConfiguredSpeechSelection selection,
  Listenable changes, {
  ConfiguredSpeechOptions? initialOptions,
}) => showDialog<ConfiguredSpeechPreview>(
  context: context,
  builder: (_) => _ConfiguredSpeechDialog(selection, changes, initialOptions),
);

Future<ConfiguredSpeechPlayback?> prepareBookConfiguredSpeech(
  BuildContext context, {
  required BookConfiguredSpeech speech,
  required BookModelAuthorization authorization,
  required String chapter,
  required String selectionLabel,
  required Listenable changes,
  required bool Function() allowed,
  required bool Function(String) textAllowed,
  required Future<bool> Function() canDispatch,
  required CancellationToken owner,
  ConfiguredSpeechOptions? initialOptions,
}) async {
  final plan = await showBookModelPreflight(
    context,
    authorization: authorization,
    chapter: chapter,
    selectionLength: authorization.speechText.text.length,
    selectionLabel: selectionLabel,
    changes: changes,
    allowed: allowed,
    canPrepare: speech.supports,
    initialScene: ModelScene.speech,
    fixedScene: true,
  );
  if (plan == null || !context.mounted || !allowed()) return null;
  final selection = speech.open(
    authorization,
    plan,
    (text) {
      authorization.checkScope();
      if (!textAllowed(text)) throw const ContentBlocked();
    },
    canDispatch: canDispatch,
    cachedTextAllowed: textAllowed,
  );
  final preview = await showBookConfiguredSpeech(
    context,
    selection,
    changes,
    initialOptions: initialOptions,
  );
  if (preview == null || !allowed()) return null;
  return selection.start(preview, owner, changes: changes);
}

final class _ConfiguredSpeechDialog extends StatefulWidget {
  const _ConfiguredSpeechDialog(
    this.selection,
    this.changes,
    this.initialOptions,
  );
  final ConfiguredSpeechSelection selection;
  final Listenable changes;
  final ConfiguredSpeechOptions? initialOptions;

  @override
  State<_ConfiguredSpeechDialog> createState() => _ConfiguredSpeechState();
}

final class _ConfiguredSpeechState extends State<_ConfiguredSpeechDialog>
    with WidgetsBindingObserver {
  ConfiguredSpeechSelection get _selection => widget.selection;
  late final _initial =
      widget.initialOptions?.binding ==
          _selection.plan.binding!.choice.signature
      ? widget.initialOptions
      : null;
  late final _voice = TextEditingController(
    text: _initial?.voice.id ?? _selection.defaultVoiceId,
  );
  late final _speed = TextEditingController(
    text: _initial?.speed.toString() ?? '1',
  );
  late final _instructions = TextEditingController(
    text: _initial?.instructions,
  );
  late final _changes = Listenable.merge([
    widget.changes,
    _selection.authorization.policy,
  ]);
  late final StreamSubscription<void> _metadata;
  ConfiguredSpeechPreview? _draft;
  CancellationToken? _token;
  late bool _custom = _initial?.voice.custom ?? false;
  bool _invalid = false;
  bool get _foreground =>
      WidgetsBinding.instance.lifecycleState == null ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  String? _message;

  bool get _allowed {
    if (_invalid) return false;
    try {
      _selection.check(_draft);
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _changes.addListener(_accessChanged);
    _metadata = _selection.authorization.store.db
        .changesFor(const {'app_meta'})
        .listen((_) {
          final draft = _draft;
          if (draft == null || _invalid) return;
          unawaited(
            _selection
                .validate(draft)
                .then<void>(
                  (_) {},
                  onError: (Object _) {
                    if (mounted && identical(draft, _draft)) _invalidate();
                  },
                ),
          );
        });
    _accessChanged();
  }

  void _accessChanged() {
    if (mounted && !_allowed) _invalidate();
  }

  void _invalidate() {
    if (_invalid) return;
    _token?.cancel();
    setState(() {
      _invalid = true;
      _draft = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route != null && route.isActive) route.navigator?.removeRoute(route);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _token?.cancel();
    if (mounted) setState(() {});
  }

  Future<void> _run(Future<void> Function(CancellationToken) action) async {
    if (_token != null || !_allowed || !_foreground) return;
    final token = CancellationToken();
    setState(() {
      _token = token;
      _message = null;
    });
    try {
      await action(token);
    } on RequestCancelled {
      if (mounted && _allowed) setState(() => _message = '操作已暂停，请重新预览');
    } on FormatException catch (error) {
      if (mounted && _allowed) setState(() => _message = error.message);
    } catch (_) {
      if (mounted && _allowed) setState(() => _message = '暂时无法准备语音请求');
    } finally {
      if (mounted) setState(() => _token = null);
    }
  }

  Future<void> _readPreview(CancellationToken token) async {
    final speed = double.tryParse(_speed.text.trim());
    if (speed == null) {
      throw FormatException(
        _selection.usesAzureVoice
            ? '请输入 0.5 到 2 之间的合成语速'
            : '请输入 0.25 到 4 之间的合成语速',
      );
    }
    final draft = await _selection.preview(
      voice: (id: _voice.text.trim(), custom: _custom),
      speed: speed,
      instructions: _instructions.text,
      token: token,
    );
    token.check();
    if (mounted && _allowed) setState(() => _draft = draft);
  }

  Future<void> _editLimits(ConfiguredSpeechPreview draft) async {
    final limits = await showBookAssistantUsageLimits(
      context,
      draft.usage.budget,
      _selection.budget,
    );
    if (limits == null || !mounted || !_allowed) return;
    await _run((token) async {
      final applied = await runSensitive(
        context,
        _selection.authorization.policy.supervision,
        SensitiveOperation.settings,
        () => _selection.setLimits(draft, limits, token),
      );
      if (applied) await _readPreview(token);
    });
  }

  void _changed([String? _]) => setState(() {
    _draft = null;
    _message = null;
  });

  Future<void> _confirm(ConfiguredSpeechPreview draft) => _run((token) async {
    await _selection.validate(draft);
    token.check();
    if (mounted && _allowed) Navigator.pop(context, draft);
  });

  @override
  void dispose() {
    _changes.removeListener(_accessChanged);
    unawaited(_metadata.cancel());
    WidgetsBinding.instance.removeObserver(this);
    _token?.cancel();
    _voice.dispose();
    _speed.dispose();
    _instructions.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_allowed) return const SizedBox.shrink();
    final draft = _draft;
    final enabled = _token == null && _foreground;
    final azure = _selection.usesAzureVoice;
    return AlertDialog(
      title: const Text('AI 朗读请求'),
      scrollable: true,
      content: SizedBox(
        width: 475,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('${_selection.service.label} · ${_selection.service.model}'),
            Text(
              azure
                  ? 'WAV 24 kHz 单声道 · 音频无句时标，按实际播放的句或短段高亮'
                  : 'AI 生成语音 · 音频无句时标，按实际播放的句或短段高亮',
            ),
            TextField(
              controller: _voice,
              enabled: enabled,
              maxLength: 128,
              decoration: InputDecoration(
                labelText: azure ? '标准音色 ID' : '音色 ID',
              ),
              onChanged: _changed,
            ),
            if (!azure)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('自定义音色 ID'),
                value: _custom,
                onChanged: !enabled
                    ? null
                    : (value) {
                        _custom = value;
                        _changed();
                      },
              ),
            TextField(
              controller: _speed,
              enabled: enabled,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: '合成语速',
                helperText: azure ? '0.5–2 倍' : null,
              ),
              onChanged: _changed,
            ),
            if (!azure)
              TextField(
                controller: _instructions,
                enabled: enabled,
                maxLength: 4096,
                maxLines: 3,
                decoration: const InputDecoration(labelText: '朗读指令（可选）'),
                onChanged: _changed,
              ),
            if (_token != null) const LinearProgressIndicator(),
            if (_message case final message?) Text(message),
            if (draft != null) ..._details(draft, enabled),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
        if (draft == null)
          FilledButton(
            onPressed: enabled ? () => _run(_readPreview) : null,
            child: const Text('预览语音请求'),
          )
        else
          FilledButton(
            onPressed:
                enabled &&
                    draft.withinBudget &&
                    (_selection.canSynthesize || draft.newRequests == 0)
                ? () => _confirm(draft)
                : null,
            child: Text(draft.newRequests == 0 ? '播放缓存' : '确认并朗读'),
          ),
      ],
    );
  }

  List<Widget> _details(ConfiguredSpeechPreview draft, bool enabled) {
    final usage = draft.usage;
    return [
      SelectableText(draft.endpoint.toString()),
      Text('${draft.partCount} 段 · 已缓存 ${draft.cachedParts} 段'),
      Text(
        '本次最多新增 ${draft.newRequests} 次 · ${draft.characters} 请求字符，${draft.bytes} 字节',
      ),
      Text(
        '今日用量 ${usage.requests}/${usage.budget.requests} 次 · '
        '${usage.characters}/${usage.budget.characters} 请求字符',
      ),
      if (draft.newRequests != 0) ...[
        if (_selection.sendsToService)
          const Text('确认后向上方 HTTPS 地址发送本轮核对的语音请求。'),
        const Text('服务费用未知'),
        if (!_selection.canSynthesize) const Text('合成服务尚未接通'),
        if (!draft.withinBudget) const Text('本次合成会超过今日上限'),
        ExpansionTile(
          title: const Text('查看完整语音请求'),
          tilePadding: EdgeInsets.zero,
          children: [
            for (final request in draft.requests) SelectableText(request.body),
          ],
        ),
      ],
      TextButton(
        onPressed: enabled ? () => _editLimits(draft) : null,
        child: const Text('调整每日用量上限'),
      ),
    ];
  }
}
