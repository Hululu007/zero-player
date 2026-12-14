part of 'book_configured_request_dialog.dart';

/// The open reader conversation can be returned to after inspecting a citation.
final class BookQuestionThread {
  static const _maxVisibleTurns = 12;
  final _turns = <BookQuestionExchange>[];

  List<BookQuestionExchange> get _recent => _turns
      .skip(
        (_turns.length - BookQuestionHistory.maxExchanges).clamp(
          0,
          _turns.length,
        ),
      )
      .toList(growable: false);

  void _record(BookQuestionExchange turn) {
    _turns.add(turn);
    if (_turns.length > _maxVisibleTurns) _turns.removeAt(0);
  }
}

extension _ConfiguredQuestionPage on _ConfiguredRequestState {
  Widget _buildQuestionPage(BuildContext context) {
    final thread = _thread!;
    final scope = _selection.questionScope;
    final draft = _preview;
    final busy = _token != null;
    final recent = thread._recent.length;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          scope == null
              ? '章节问答'
              : scope.retrieval == null
              ? '跨章问答'
              : '检索问答',
        ),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: ListView(
                    controller: _questionScroll,
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
                    children: [
                      Text(
                        widget.questionChapter!,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      Text(
                        '${_selection.service.label} · ${_selection.service.model}',
                      ),
                      _questionSources(scope),
                      for (final (index, turn) in thread._turns.indexed)
                        _questionTurn(
                          turn,
                          busy: busy,
                          last: index == thread._turns.length - 1,
                        ),
                      if (_message case final message?) Text(message),
                      if (draft != null) ..._requestDetails(draft, busy),
                    ],
                  ),
                ),
                if (busy) const LinearProgressIndicator(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: _input,
                        focusNode: _questionFocus,
                        enabled: !busy,
                        minLines: 1,
                        maxLines: 3,
                        maxLength: BookReadingAssistant.maxInputLength,
                        decoration: InputDecoration(
                          labelText: scope == null
                              ? '关于当前正文的问题'
                              : '关于所选${scope.unit.label}的问题',
                          counterText: '',
                        ),
                        onChanged: _inputChanged,
                      ),
                      _questionActions(draft, recent, busy),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _questionSources(BookQuestionScope? scope) => ExpansionTile(
    title: const Text('原文范围'),
    subtitle: Text(
      scope == null
          ? '显示版本 ${_selection.selection.displayVersion.substring(0, 8)}'
          : [
              ?scope.retrievalLabel,
              '已选 ${scope.sources.length} ${scope.unit.measure} · '
                  '${scope.unit.numberLabel} ${scope.sources.map((source) => source.number).join('、')}',
            ].join(' · '),
    ),
    tilePadding: EdgeInsets.zero,
    children: [
      if (scope == null)
        SelectableText(_selection.selection.quote)
      else
        for (final source in scope.sources)
          ExpansionTile(
            title: Text(
              scope.unit == BookQuestionUnit.page
                  ? '第 ${source.number} 页'
                  : '章号 ${source.number} · ${source.title}',
            ),
            subtitle: Text(
              '${source.excerpt ? (scope.retrieval == null ? '章首节选' : '命中片段') : '完整正文'} · '
              '显示版本 ${source.anchor.displayVersion.substring(0, 8)}',
            ),
            children: [SelectableText(source.anchor.quote)],
          ),
    ],
  );

  Widget _questionActions(
    BookConfiguredRequestPreview? draft,
    int recent,
    bool busy,
  ) => ValueListenableBuilder<TextEditingValue>(
    valueListenable: _input,
    builder: (context, value, _) {
      final question = value.text.trim();
      return Wrap(
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        children: [
          if (recent > 0)
            FilterChip(
              selected: _includeHistory,
              label: Text('带入前 $recent 轮问答'),
              onSelected: busy ? null : _useQuestionHistory,
            ),
          TextButton(
            onPressed: busy ? _token!.cancel : () => Navigator.pop(context),
            child: Text(busy ? '暂停' : '关闭'),
          ),
          _primaryAction(
            draft?.input == question ? draft : null,
            enabled: !busy && _foreground && question.isNotEmpty,
          ),
        ],
      );
    },
  );

  Widget _questionTurn(
    BookQuestionExchange turn, {
    required bool busy,
    required bool last,
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(turn.question, style: Theme.of(context).textTheme.titleMedium),
        for (final claim in turn.answer.claims) _questionClaim(claim, busy),
        if (last)
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              OutlinedButton(
                onPressed: busy ? null : _continueQuestion,
                child: const Text('继续追问'),
              ),
              for (final suggestion in turn.answer.followUps)
                ActionChip(
                  label: Text(suggestion),
                  onPressed: busy ? null : () => _continueQuestion(suggestion),
                ),
            ],
          ),
      ],
    ),
  );

  Widget _questionClaim(BookQuestionClaim claim, bool busy) => Padding(
    padding: const EdgeInsets.only(top: 10, bottom: 6),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(switch (claim.kind) {
          BookQuestionClaimKind.source => '原文依据',
          BookQuestionClaimKind.inference => '模型推断',
          BookQuestionClaimKind.insufficient => '证据不足',
        }, style: Theme.of(context).textTheme.labelLarge),
        SelectableText(claim.text),
        if (claim.citation case final citation?) ...[
          if (_selection.questionScope?.sourceForCitation(citation)
              case final source?)
            Text('章号 ${source.number} · ${source.title}'),
          Text(
            citation.quote,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          TextButton.icon(
            onPressed: busy ? null : () => _locateQuestionCitation(citation),
            label: const Text('查看原文出处'),
            icon: const Icon(Icons.arrow_outward, size: 18),
          ),
        ],
      ],
    ),
  );
}
