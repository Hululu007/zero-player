import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../../supervision/presentation/sensitive_action.dart';
import '../application/book_reading_assistant.dart';
import '../application/book_summary_overview_plan.dart';
import '../application/book_summary_synthesis.dart';
import '../application/book_text_model_request.dart';
import '../domain/book_assistant.dart';
import '../domain/book_question_answer.dart';
import '../domain/book_text_version.dart';
import '../domain/book_work_trial_direction.dart';
import 'book_chapter_translation_dialog.dart';
import 'book_online_translation_fields.dart';
import 'book_work_trial_directions.dart';

part 'book_configured_question_page.dart';
part 'book_configured_summary_page.dart';

Future<bool?> showBookConfiguredRequest(
  BuildContext context,
  BookConfiguredSelection selection,
  Listenable changes, {
  Future<bool> Function()? canDispatch,
}) => showDialog<bool>(
  context: context,
  builder: (_) => _ConfiguredRequestDialog(selection, changes, canDispatch),
);

Future<VersionAnchor?> showBookConfiguredQuestion(
  BuildContext context,
  BookConfiguredSelection selection,
  Listenable changes, {
  required String chapter,
  required BookQuestionThread thread,
  required Future<bool> Function() canDispatch,
}) async {
  final route = MaterialPageRoute<VersionAnchor>(
    builder: (_) => _ConfiguredRequestDialog(
      selection,
      changes,
      canDispatch,
      questionChapter: chapter,
      questionThread: thread,
    ),
  );
  final citation = await Navigator.of(context, rootNavigator: true).push(route);
  // Changing chapters cancels the old reader scope. Keep it alive through the
  // route exit so a normal handoff does not invalidate the conversation.
  await route.completed;
  return citation;
}

Future<String?> showBookConfiguredFixedRequest(
  BuildContext context,
  BookConfiguredSelection selection,
  Listenable changes, {
  required String input,
  required Future<bool> Function() canDispatch,
  bool returnDirections = false,
}) => showDialog<String>(
  context: context,
  builder: (_) => _ConfiguredRequestDialog(
    selection,
    changes,
    canDispatch,
    fixedInput: input,
    returnDirections: returnDirections,
  ),
);

final class _ConfiguredRequestDialog extends StatefulWidget {
  const _ConfiguredRequestDialog(
    this.selection,
    this.changes,
    this.canDispatch, {
    this.fixedInput,
    this.returnDirections = false,
    this.questionChapter,
    this.questionThread,
  });
  final BookConfiguredSelection selection;
  final Listenable changes;
  final Future<bool> Function()? canDispatch;
  final String? fixedInput;
  final bool returnDirections;
  final String? questionChapter;
  final BookQuestionThread? questionThread;

  @override
  State<_ConfiguredRequestDialog> createState() => _ConfiguredRequestState();
}

final class _ConfiguredRequestState extends State<_ConfiguredRequestDialog>
    with WidgetsBindingObserver {
  BookConfiguredSelection get _selection => widget.selection;
  bool get _translate => _selection.purpose == BookAssistantPurpose.translation;
  bool get _online => _selection.onlineTranslation;
  bool get _fixed => widget.fixedInput != null;
  bool get _facts => _selection.purpose == BookAssistantPurpose.storyFacts;
  bool get _outline => _selection.purpose == BookAssistantPurpose.stageOutline;
  bool get _directions =>
      _selection.purpose == BookAssistantPurpose.creativeDirections;
  BookQuestionThread? get _thread => widget.questionThread;
  final _questionScroll = ScrollController();
  final _questionFocus = FocusNode();
  bool _includeHistory = false;
  late final _input = TextEditingController(
    text: _online
        ? BookAzureTranslationRequest.defaultTarget
        : _translate
        ? '简体中文'
        : '',
  );
  final _source = TextEditingController();
  late final _scopeChanges = Listenable.merge([
    widget.changes,
    _selection.authorization.policy,
  ]);
  late final StreamSubscription<void> _metadataChanges;
  BookConfiguredRequestPreview? _preview;
  BookConfiguredReply? _reply;
  CancellationToken? _token;
  String? _message;
  bool _invalid = false;
  late bool _foreground = _isForeground(WidgetsBinding.instance.lifecycleState);

  bool get _current {
    if (_invalid) return false;
    try {
      _selection.check();
      if (_preview case final draft?) draft.selection.checkPreview(draft);
      if (_reply case final reply?) _selection.checkReply(reply);
      for (final exchange
          in _thread?._turns ?? const <BookQuestionExchange>[]) {
        _selection.checkQuestionExchange(exchange);
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scopeChanges.addListener(_checkAccess);
    _metadataChanges = _selection.authorization.store.db
        .changesFor(const {'app_meta'})
        .listen((_) => _checkSavedView());
    _checkAccess();
    if (_directions && widget.returnDirections) {
      // The workbench has already asked to prepare the request. Only preview
      // locally here, leaving dispatch behind the usual explicit confirmation.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _current) unawaited(_prepare());
      });
    }
  }

  void _checkAccess() {
    if (mounted && !_current) _invalidate();
  }

  void _checkSavedView() {
    if (!mounted ||
        _invalid ||
        !_selection.hasReviewedSources &&
            _preview == null &&
            _reply == null &&
            _thread?._turns.isNotEmpty != true) {
      return;
    }
    unawaited(
      _selection.revalidate().then<void>(
        (_) {},
        onError: (Object _) {
          if (mounted) _invalidate();
        },
      ),
    );
  }

  void _invalidate() {
    if (_invalid) return;
    _token?.cancel();
    setState(() {
      _invalid = true;
      _preview = null;
      _reply = null;
      _thread?._turns.clear();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route != null && route.isActive) route.navigator?.removeRoute(route);
    });
  }

  static bool _isForeground(AppLifecycleState? state) =>
      state == null || state == AppLifecycleState.resumed;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = _isForeground(state);
    if (active == _foreground) return;
    if (!active) _token?.cancel();
    setState(() => _foreground = active);
  }

  Future<void> _perform(Future<void> Function(CancellationToken) action) async {
    if (_token != null || !_foreground || !_current) return;
    final token = CancellationToken();
    setState(() {
      _token = token;
      _message = null;
    });
    try {
      await action(token);
    } on RequestCancelled {
      _error('任务已暂停，可重新预览');
    } on FormatException catch (error) {
      _error(error.message);
    } catch (_) {
      _error('模型任务未完成，可重新预览');
    } finally {
      if (mounted) setState(() => _token = null);
    }
  }

  void _error(String message) {
    if (mounted && _current) setState(() => _message = message);
  }

  Future<void> _prepare() => _perform((token) async {
    setState(() {
      _preview = null;
      _reply = null;
    });
    final draft = await _previewInput(token);
    token.check();
    if (mounted && _current) setState(() => _preview = draft);
    _scrollQuestion();
  });

  Future<void> _execute(BookConfiguredRequestPreview draft) =>
      _perform((token) async {
        try {
          if (_thread != null && draft.input != _input.text.trim()) {
            throw const FormatException('提问已变化，请重新预览');
          }
          final reply = await draft.selection.execute(
            draft,
            token,
            canDispatch: widget.canDispatch,
          );
          token.check();
          if (!mounted || !_current) return;
          if (_directions && widget.returnDirections) {
            await _selection.revalidate();
            token.check();
            _selection.checkReply(reply);
            if (mounted && _current) Navigator.pop(context, reply.result.text);
          } else if (_thread == null) {
            setState(() => _reply = reply);
          } else {
            _recordQuestion(
              draft.input,
              _selection.questionAnswer(reply.result.text),
            );
          }
        } finally {
          if (mounted) setState(() => _preview = null);
        }
      });

  Future<void> _setLimits(BookConfiguredRequestPreview draft) async {
    final next = await showBookAssistantUsageLimits(
      context,
      draft.usage.budget,
      _selection.budget,
    );
    if (next == null || !mounted || !_current) return;
    await _perform((token) async {
      final saved = await runSensitive(
        context,
        _selection.authorization.policy.supervision,
        SensitiveOperation.settings,
        () async {
          token.check();
          await _selection.setLimits(next, token);
        },
      );
      if (saved) {
        final updated = await _previewInput(token);
        token.check();
        if (mounted && _current) setState(() => _preview = updated);
      }
    });
  }

  Future<BookConfiguredRequestPreview> _previewInput(CancellationToken token) {
    final history = _includeHistory ? _thread?._recent : null;
    final request = history == null
        ? _selection
        : _selection.questionTurn(history);
    return request.preview(
      widget.fixedInput ?? _input.text,
      token,
      sourceLanguage: _online ? _source.text : null,
    );
  }

  void _inputChanged(String _) => setState(() {
    _preview = null;
    _reply = null;
    _message = null;
  });

  void _recordQuestion(String question, BookQuestionAnswer answer) {
    setState(() {
      _thread!._record((question: question, answer: answer));
      _input.clear();
      _includeHistory = false;
    });
    _scrollQuestion();
  }

  void _useQuestionHistory(bool enabled) {
    if (_token != null || !_current) return;
    setState(() {
      _includeHistory = enabled;
      _preview = null;
      _message = null;
    });
  }

  void _continueQuestion([String? suggestion]) {
    _useQuestionHistory(true);
    if (suggestion != null) _input.text = suggestion;
    _questionFocus.requestFocus();
  }

  void _scrollQuestion() {
    if (_thread == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_questionScroll.hasClients ||
          _questionScroll.position.maxScrollExtent <= _questionScroll.offset) {
        return;
      }
      unawaited(
        _questionScroll.animateTo(
          _questionScroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        ),
      );
    });
  }

  Future<void> _locateQuestionCitation(VersionAnchor citation) =>
      _perform((token) async {
        await _selection.revalidate();
        if (_selection.questionScope case final scope?) {
          scope.sourceForCitation(citation);
        } else {
          _selection.selection.rangeOf(citation);
        }
        token.check();
        if (mounted && _current) Navigator.pop(context, citation);
      });

  Future<void> _locateSource() => _perform((token) async {
    await _selection.revalidate();
    token.check();
    if (mounted && _current) Navigator.pop(context, true);
  });

  Future<void> _takeFixedResult(BookConfiguredReply reply, String text) =>
      _perform((token) async {
        await _selection.revalidate();
        token.check();
        _selection.checkReply(reply);
        if (mounted && _current) Navigator.pop(context, text);
      });

  @override
  void dispose() {
    _scopeChanges.removeListener(_checkAccess);
    unawaited(_metadataChanges.cancel());
    WidgetsBinding.instance.removeObserver(this);
    _token?.cancel();
    _input.dispose();
    _source.dispose();
    _questionScroll.dispose();
    _questionFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_current) return const SizedBox.shrink();
    if (_thread != null) return _buildQuestionPage(context);
    if (_selection.summaryScope case final scope?) {
      return _buildSummaryPage(context, scope);
    }
    final draft = _preview;
    final busy = _token != null;
    final content = [
      Text(
        [
          _selection.service.label,
          if (!_online) _selection.service.model,
        ].join(' · '),
      ),
      if (_selection.chapterWriting case final material?) ...[
        Text('章节 · ${material.target}'),
        if (material.before case final before?)
          Text(
            '前文结尾\n${before.quote}',
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
          ),
        if (material.after case final after?)
          Text(
            '后文开头\n${after.quote}',
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
          ),
      ] else
        Text(
          _selection.selection.quote,
          maxLines: 4,
          overflow: TextOverflow.ellipsis,
        ),
      if (_directions)
        Text(
          widget.returnDirections
              ? '这一步只提出改写建议。回到工作台选好方向后，再确认生成正文。'
              : '写作范围 · 本次选区',
        ),
      if (_online)
        BookOnlineTranslationFields(
          source: _source,
          target: _input,
          enabled: !busy,
          onChanged: _inputChanged,
        )
      else if (widget.fixedInput case final input?)
        Text(input)
      else
        TextField(
          controller: _input,
          enabled: !busy,
          maxLines: 1,
          maxLength: BookReadingAssistant.maxInputLength,
          decoration: InputDecoration(
            labelText: _translate ? '目标语言' : '关于这个选区的问题',
          ),
          onChanged: _inputChanged,
        ),
      if (busy) const LinearProgressIndicator(),
      if (_message case final message?) Text(message),
      if (draft != null) ..._requestDetails(draft, busy),
      if (_reply case final reply?) ..._replyDetails(reply, busy),
    ];
    final actions = [
      TextButton(
        onPressed: busy ? _token!.cancel : () => Navigator.pop(context),
        child: Text(busy ? '暂停' : '关闭'),
      ),
      _primaryAction(draft, enabled: !busy && _foreground),
    ];
    return AlertDialog(
      insetPadding: _selection.purpose.isCreative
          ? const EdgeInsets.symmetric(horizontal: 12, vertical: 16)
          : null,
      constraints: _selection.purpose.isCreative
          ? const BoxConstraints(maxWidth: 940)
          : null,
      title: Text(
        _online
            ? '在线翻译选区'
            : _translate
            ? '模型翻译选区'
            : _directions
            ? '模型试写方向'
            : _facts
            ? '模型提取候选设定'
            : _outline
            ? '模型生成阶段提纲'
            : _fixed
            ? _selection.chapterWriting?.mode.label ?? '模型试写选区'
            : '模型阅读问答',
      ),
      scrollable: true,
      content: SizedBox(
        width: _selection.purpose.isCreative ? 880 : 520,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: content,
        ),
      ),
      actions: actions,
    );
  }

  List<Widget> _replyDetails(BookConfiguredReply reply, bool busy) => [
    if (_directions)
      for (final option in BookWorkTrialDirection.decode(reply.result.text))
        BookWorkTrialDirectionTile(
          option: option,
          onTap: busy ? null : () => _takeFixedResult(reply, option.direction),
        )
    else if (_facts)
      const Text('候选已返回，可逐条核对证据。')
    else if (_outline)
      const Text('提纲已生成，可继续编辑各章安排和待核对项。')
    else
      SelectableText(reply.result.text),
    if (reply.tokens case final tokens?)
      Text('提供商返回的用量 · 输入 ${tokens.input} / 输出 ${tokens.output} token'),
    if (reply.result.citation != null)
      TextButton(
        onPressed: busy ? null : _locateSource,
        child: const Text('查看原文出处'),
      ),
    if (_fixed && !_directions)
      FilledButton.tonal(
        onPressed: busy
            ? null
            : () => _takeFixedResult(reply, reply.result.text),
        child: Text(
          _facts
              ? '核对候选设定'
              : _outline
              ? '编辑生成的提纲'
              : '带回草稿编辑',
        ),
      ),
  ];

  Widget _primaryAction(
    BookConfiguredRequestPreview? draft, {
    required bool enabled,
  }) {
    if (draft == null) {
      return FilledButton(
        onPressed: enabled ? _prepare : null,
        child: const Text('预览请求'),
      );
    }
    final action = switch (draft.state) {
      BookConfiguredRequestState.newRequest => '确认执行一次',
      BookConfiguredRequestState.pending => '确认重试一次',
      BookConfiguredRequestState.saved => '读取已保存结果',
    };
    return FilledButton(
      onPressed:
          enabled &&
              draft.withinBudget &&
              (draft.requests == 0 || _selection.canExecute)
          ? () => _execute(draft)
          : null,
      child: Text(action),
    );
  }

  List<Widget> _requestDetails(BookConfiguredRequestPreview draft, bool busy) {
    final usage = draft.usage;
    final request = draft.request;
    return [
      SelectableText(request.endpoint.toString()),
      if (draft.requests > 0 && draft.sendsToService)
        const Text('确认后向上方 HTTPS 地址发送本次核对的请求。'),
      Text(
        _online
            ? '本次 ${draft.requests} 次 · 原文 ${draft.requests * request.characters} 字符，JSON ${request.byteLength} 字节'
            : '本次 ${draft.requests} 次 · JSON ${request.characters} 单元，${request.byteLength} 字节',
      ),
      if (_online)
        const Text('实际额度及费用由 Azure 资源套餐决定')
      else
        Text('最大输出 ${request.completionTokens} token · 费用未知'),
      Text(
        '今日用量 ${usage.requests}/${usage.budget.requests} 次 · '
        '${usage.characters}/${usage.budget.characters} 请求字符',
      ),
      if (draft.state == BookConfiguredRequestState.pending)
        const Text('上次结果未知，重试可能再次计费'),
      if (!draft.withinBudget) const Text('本次请求会超过今日上限'),
      if (!_selection.canExecute && draft.requests > 0) const Text('模型服务尚未接通'),
      ExpansionTile(
        title: const Text('查看完整请求内容'),
        tilePadding: EdgeInsets.zero,
        children: [SelectableText(request.jsonBody)],
      ),
      TextButton(
        onPressed: busy ? null : () => _setLimits(draft),
        child: const Text('调整每日用量上限'),
      ),
    ];
  }
}
