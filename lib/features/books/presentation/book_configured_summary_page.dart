part of 'book_configured_request_dialog.dart';

Future<BookSummarySectionPoint?> showBookConfiguredSummary(
  BuildContext context,
  BookConfiguredSelection selection,
  Listenable changes, {
  required Future<bool> Function() canDispatch,
}) async {
  final route = MaterialPageRoute<BookSummarySectionPoint>(
    builder: (_) => _ConfiguredRequestDialog(
      selection,
      changes,
      canDispatch,
      fixedInput: selection.summaryScope!.input,
    ),
  );
  final point = await Navigator.of(context, rootNavigator: true).push(route);
  await route.completed;
  return point;
}

extension _ConfiguredSummaryPage on _ConfiguredRequestState {
  Widget _buildSummaryPage(BuildContext context, BookSummarySynthesis scope) {
    final busy = _token != null;
    final draft = _preview;
    final part = scope.section;
    final reply = _reply;
    final answer = reply == null
        ? null
        : BookSummarySynthesisAnswer.decode(reply.result.text, scope);
    return Scaffold(
      appBar: AppBar(title: Text(scope.title)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                    children: [
                      Text(
                        [
                          if (part.volume.isNotEmpty) part.volume,
                          part.range,
                        ].join(' · '),
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      Text(
                        '${_selection.service.label} · ${_selection.service.model}',
                      ),
                      Text(scope.coverage),
                      _summaryMaterials(scope),
                      if (_message case final message?) Text(message),
                      if (draft != null) ..._requestDetails(draft, busy),
                      if (answer != null)
                        ..._summaryFindings(scope, answer, busy),
                    ],
                  ),
                ),
                if (busy) const LinearProgressIndicator(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 8,
                    children: [
                      TextButton(
                        onPressed: busy
                            ? _token!.cancel
                            : () => Navigator.pop(context),
                        child: Text(busy ? '暂停' : '关闭'),
                      ),
                      if (answer == null)
                        _primaryAction(draft, enabled: !busy && _foreground),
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

  Widget _summaryMaterials(BookSummarySynthesis scope) => ExpansionTile(
    title: const Text('本次综合材料'),
    tilePadding: EdgeInsets.zero,
    children: [
      if (scope.isRollup)
        for (final segment in scope.segments)
          ..._summarySegmentMaterials(segment)
      else ...[
        if (scope.unavailable.isNotEmpty)
          Text('缺章 ${scope.unavailable.join('、')}'),
        if (scope.pending.isNotEmpty) Text('待总结章 ${scope.pending.join('、')}'),
      ],
      for (final entry in scope.sources.entries)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(
            '出处 ${entry.key} · 显示版本 ${entry.value.point.citation.displayVersion.substring(0, 8)}',
          ),
          subtitle: scope.isRollup
              ? null
              : SelectableText(entry.value.point.text),
        ),
    ],
  );

  List<Widget> _summarySegmentMaterials(BookSummarySegmentResult segment) => [
    Text(segment.scope.section.range),
    for (final finding in segment.answer.points)
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: SelectableText(finding.text),
        subtitle: Text('出处 ${finding.sources.join('、')}'),
      ),
    if (segment.answer.limitations case final text?) SelectableText(text),
  ];

  List<Widget> _summaryFindings(
    BookSummarySynthesis scope,
    BookSummarySynthesisAnswer answer,
    bool busy,
  ) => [
    for (final point in answer.points)
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: SelectableText(point.text),
        subtitle: Wrap(
          spacing: 6,
          children: [
            for (final id in point.sources)
              TextButton(
                onPressed: busy
                    ? null
                    : () => _locateSummarySource(scope.sources[id]!),
                child: Text(
                  '查看第 ${scope.sources[id]!.chapter.number} 章第 ${scope.sources[id]!.point.block + 1} 段原文',
                ),
              ),
          ],
        ),
      ),
    if (answer.limitations case final text?)
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('材料不足'),
        subtitle: SelectableText(text),
      ),
  ];

  Future<void> _locateSummarySource(BookSummarySectionPoint point) =>
      _perform((token) async {
        await _selection.revalidate();
        token.check();
        if (mounted && _current) Navigator.pop(context, point);
      });
}
