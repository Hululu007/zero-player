import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../application/book_work_reading.dart';
import '../domain/book_story_entry.dart';
import '../domain/book_work_stage_checkpoint.dart';

typedef _StageChoice = ({String? revision, String? repair});

final class BookWorkStageHistoryEntry extends StatelessWidget {
  const BookWorkStageHistoryEntry({
    super.key,
    required this.reading,
    required this.before,
    required this.allowed,
    required this.changes,
    this.selected,
    this.onChanged,
    this.onRepair,
    this.needsRepair = false,
  });

  final BookWorkReading reading;
  final int before;
  final bool Function() allowed;
  final Listenable changes;
  final String? selected;
  final ValueChanged<String?>? onChanged;
  final ValueChanged<String>? onRepair;
  final bool needsRepair;

  bool get _choosing => onChanged != null;

  Iterable<BookWorkStageView> get _stages =>
      reading.stageCheckpointsBefore(before, needsRepair: needsRepair);

  Future<void> _open(BuildContext context) async {
    if (!allowed()) return;
    final result = await showDialog<_StageChoice>(
      context: context,
      builder: (_) => _StageHistoryDialog(this),
    );
    if (context.mounted && allowed() && result != null) {
      if (result.repair case final revision?) {
        onRepair?.call(revision);
      } else {
        onChanged?.call(result.revision);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!allowed() || selected == null && _stages.isEmpty) {
      return const SizedBox.shrink();
    }
    final stage = selected == null
        ? null
        : reading.stageCheckpoint(selected!, before);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.inventory_2_outlined),
      title: Text(_title),
      subtitle: stage == null
          ? null
          : Text('${stage.title} · 版本 ${stage.version}'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => _open(context),
    );
  }

  String get _title => _choosing ? '选择阶段汇总' : (needsRepair ? '待重审阶段' : '已采用阶段');
}

final class _StageHistoryDialog extends StatefulWidget {
  const _StageHistoryDialog(this.entry);
  final BookWorkStageHistoryEntry entry;

  @override
  State<_StageHistoryDialog> createState() => _StageHistoryDialogState();
}

final class _StageHistoryDialogState extends State<_StageHistoryDialog> {
  static const _pageSize = 12;
  BookWorkStageHistoryEntry get _entry => widget.entry;
  BookWorkStageView? _opened;
  BookWorkStageMaterial? _material;
  CancellationToken? _request;
  String? _error;
  String? _factError;
  int _limit = _pageSize;
  int _factLimit = _pageSize;

  @override
  void initState() {
    super.initState();
    _entry.changes.addListener(_accessChanged);
  }

  void _accessChanged() {
    if (mounted) setState(_clearDetails);
  }

  void _clearDetails() {
    _request?.cancel();
    _request = null;
    _material = null;
    _opened = null;
    _error = null;
    _factError = null;
    _factLimit = _pageSize;
  }

  @override
  void dispose() {
    _entry.changes.removeListener(_accessChanged);
    _request?.cancel();
    super.dispose();
  }

  Future<void> _inspect(BookWorkStageView stage) async {
    if (!_entry.allowed()) return;
    final request = CancellationToken();
    setState(() {
      _clearDetails();
      _opened = stage;
      _request = request;
    });
    bool active() => mounted && !request.isCancelled && _entry.allowed();
    try {
      final material = await _entry.reading.readStageCheckpoint(
        stage.revision,
        _entry.before,
        request,
        reviewOriginal: true,
      );
      if (active()) setState(() => _material = material);
    } on Exception {
      if (active()) setState(() => _error = '暂时无法核对该阶段的采用版本');
    } finally {
      if (mounted && identical(_request, request)) {
        setState(() => _request = null);
      }
    }
  }

  Future<void> _compareFact(
    BookWorkStageView stage,
    BookWorkStageFactIssue issue,
  ) async {
    if (!_entry.allowed() || _request != null) return;
    final request = CancellationToken();
    setState(() {
      _request = request;
      _factError = null;
    });
    try {
      final match = await _entry.reading.compareStageFact(
        stage.revision,
        _entry.before,
        issue.use,
        request,
      );
      if (!mounted || request.isCancelled || !_entry.allowed()) return;
      await showDialog<void>(
        context: context,
        builder: (_) => _StageFactDialog(_entry, issue, match),
      );
    } on Exception {
      if (mounted && !request.isCancelled && _entry.allowed()) {
        setState(() => _factError = '暂时无法对照此设定');
      }
    } finally {
      if (mounted && identical(_request, request)) {
        setState(() => _request = null);
      }
    }
  }

  String _chapters(List<int> numbers) => '第 ${numbers.join('、')} 章';

  List<Widget> _rows() {
    final stages = _entry._stages.take(_limit + 1).toList();
    return [
      if (stages.isEmpty) const Text('当前范围内没有可查阅的阶段汇总'),
      for (final stage in stages.take(_limit))
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(stage.title),
          subtitle: Text(
            '${_chapters(stage.chapters)} · 版本 ${stage.version}'
            '${stage.current ? '' : ' · 待重审'}',
          ),
          trailing: Icon(
            stage.revision == _entry.selected
                ? Icons.check_circle_outline
                : Icons.chevron_right,
          ),
          onTap: () => _inspect(stage),
        ),
      if (stages.length > _limit)
        TextButton(
          onPressed: () => setState(() => _limit += _pageSize),
          child: const Text('显示更早阶段'),
        ),
    ];
  }

  List<Widget> _details(BookWorkStageView stage) => [
    Text(stage.title, style: Theme.of(context).textTheme.titleMedium),
    Text('${_chapters(stage.chapters)} · 版本 ${stage.version}'),
    if (!stage.current) const Text('阶段待重审'),
    if (stage.changedMembers) const Text('本阶段采用的正文已更新'),
    if (stage.changedEarlierChapters)
      Text(
        stage.changedEarlierNumbers.isEmpty
            ? '所用前文改写已变化'
            : '所用前文${_chapters(stage.changedEarlierNumbers)}的改写已变化',
      ),
    if (stage.changedEarlierStage) const Text('所用阶段汇总需要重审'),
    if (stage.changedFacts) ..._factRows(stage),
    if (stage.repairChapters.isNotEmpty)
      Text('待重写${_chapters(stage.repairChapters)}'),
    if (stage.repairs case final revision?)
      if (_entry.reading.stageCheckpoint(revision, _entry.before)
          case final origin?)
        Text('重写自「${origin.title}」版本 ${origin.version}'),
    if (_material case final material?) ...[
      const SizedBox(height: 12),
      if (!stage.current) const Text('采用时的汇总'),
      SelectableText(material.summary),
      const SizedBox(height: 8),
      Text('采用时 ${material.pending} 项待核对'),
    ] else if (_error case final error?)
      Text(error)
    else
      const LinearProgressIndicator(),
  ];

  List<Widget> _factRows(BookWorkStageView stage) => [
    const Text('所用设定已变化'),
    for (final issue in stage.factChanges.take(_factLimit))
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text('${_chapters([issue.chapter])} · ${issue.title ?? '设定'}'),
        subtitle: Text('用于${_chapters(issue.targets)}'),
        trailing: const Icon(Icons.compare_arrows),
        onTap: _request == null ? () => _compareFact(stage, issue) : null,
      ),
    if (stage.factChanges.length > _factLimit)
      TextButton(
        onPressed: () => setState(() => _factLimit += _pageSize),
        child: const Text('显示更多设定'),
      ),
    if (_factError case final error?) Text(error),
  ];

  @override
  Widget build(BuildContext context) {
    final allowed = _entry.allowed();
    final opened = _opened;
    final stage = opened == null
        ? null
        : _entry.reading.stageCheckpoint(opened.revision, _entry.before);
    return AlertDialog(
      title: Text(_entry._title),
      scrollable: true,
      content: SizedBox(
        width: 520,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: allowed
              ? (stage == null ? _rows() : _details(stage))
              : const [Text('此版本的阅读权限已变化')],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
        if (allowed && opened != null)
          TextButton(
            onPressed: () => setState(_clearDetails),
            child: const Text('返回阶段列表'),
          ),
        if (allowed && opened == null && _entry.selected != null)
          TextButton(
            onPressed: () => Navigator.pop<_StageChoice>(context, (
              revision: null,
              repair: null,
            )),
            child: const Text('清除已选汇总'),
          ),
        if (allowed && _entry._choosing && stage?.current == true)
          FilledButton(
            onPressed: _material == null
                ? null
                : () => Navigator.pop<_StageChoice>(context, (
                    revision: stage!.revision,
                    repair: null,
                  )),
            child: const Text('带入此阶段汇总'),
          ),
        if (allowed &&
            _entry.onRepair != null &&
            stage?.repairChapters.isNotEmpty == true)
          FilledButton(
            onPressed: () => Navigator.pop<_StageChoice>(context, (
              revision: null,
              repair: stage!.revision,
            )),
            child: const Text('重写受影响章节'),
          ),
      ],
    );
  }
}

final class _StageFactDialog extends StatelessWidget {
  const _StageFactDialog(this.entry, this.issue, this.comparison);

  final BookWorkStageHistoryEntry entry;
  final BookWorkStageFactIssue issue;
  final BookWorkStageFactComparison comparison;

  List<Widget> _snapshot(String heading, BookStoryEntry? note) => [
    Text(heading),
    if (note == null)
      const Text('此设定暂不可查阅')
    else ...[
      Text(note.displayTitle),
      SelectableText(note.content),
      if (note.locked) const Text('已锁定'),
    ],
  ];

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: entry.changes,
    builder: (context, _) => AlertDialog(
      title: const Text('对照阶段所用设定'),
      scrollable: true,
      content: SizedBox(
        width: 520,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: entry.allowed()
              ? [
                  Text('设定所在章 第 ${comparison.chapter} 章'),
                  Text('用于第 ${issue.targets.join('、')} 章'),
                  const SizedBox(height: 12),
                  ..._snapshot('采用时', comparison.previous()),
                  const SizedBox(height: 12),
                  ..._snapshot('当前', comparison.current()),
                ]
              : const [Text('此版本的阅读权限已变化')],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭对照'),
        ),
      ],
    ),
  );
}
