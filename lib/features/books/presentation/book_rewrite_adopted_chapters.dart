import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../application/book_work_reading.dart';
import '../application/book_work_trial_context.dart';

final class BookRewriteAdoptedChapters extends StatelessWidget {
  const BookRewriteAdoptedChapters({
    super.key,
    required this.reading,
    required this.through,
    required this.selected,
    required this.onChanged,
    required this.allowed,
    required this.changes,
  });

  final BookWorkReading reading;
  final int through;
  final List<int> selected;
  final ValueChanged<List<int>> onChanged;
  final bool Function() allowed;
  final Listenable changes;

  Future<void> _open(BuildContext context) async {
    if (!allowed()) return;
    final result = await showDialog<List<int>>(
      context: context,
      builder: (_) => _AdoptedChaptersDialog(this),
    );
    if (context.mounted && allowed() && result != null) onChanged(result);
  }

  @override
  Widget build(BuildContext context) {
    final available = reading.adoptedChaptersBefore(through).isNotEmpty;
    if (!available && selected.isEmpty) return const SizedBox.shrink();
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.history_edu_outlined),
      title: const Text('选择已采用的前文改写'),
      subtitle: Text(
        selected.isEmpty ? '本次不带入改写片段' : '第 ${selected.join('、')} 章',
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => _open(context),
    );
  }
}

final class _AdoptedChaptersDialog extends StatefulWidget {
  const _AdoptedChaptersDialog(this.field);

  final BookRewriteAdoptedChapters field;

  @override
  State<_AdoptedChaptersDialog> createState() => _AdoptedChaptersDialogState();
}

final class _AdoptedChaptersDialogState extends State<_AdoptedChaptersDialog> {
  BookRewriteAdoptedChapters get _field => widget.field;
  late final _selected = _field.selected.toSet();
  final _number = TextEditingController();
  CancellationToken? _loading;
  AsyncSnapshot<BookWorkAdoptedChange>? _preview;
  int? _located;
  String? _error;

  @override
  void initState() {
    super.initState();
    _field.changes.addListener(_accessChanged);
  }

  void _accessChanged() {
    if (!_field.allowed()) {
      _loading?.cancel();
      _preview = null;
    }
  }

  @override
  void dispose() {
    _field.changes.removeListener(_accessChanged);
    _loading?.cancel();
    _number.dispose();
    super.dispose();
  }

  void _locate() {
    final number = int.tryParse(_number.text.trim());
    setState(() {
      if (number != null &&
          _field.reading.canUseAdoptedChapter(number, _field.through)) {
        _located = number;
        _error = null;
      } else {
        _located = null;
        _error = '请输入本次起始章之前、有采用稿的章号';
      }
    });
  }

  void _select(int number, bool enabled) => setState(() {
    _error = null;
    if (!enabled) {
      _selected.remove(number);
    } else if (_selected.length < BookWorkTrialContext.maxAdoptedChapters) {
      _selected.add(number);
    } else {
      _error = '最多选择 ${BookWorkTrialContext.maxAdoptedChapters} 章';
    }
  });

  Future<void> _showChange(int number) async {
    if (!_field.allowed()) return;
    _loading?.cancel();
    final token = _loading = CancellationToken();
    setState(() => _preview = const AsyncSnapshot.waiting());
    bool active() => mounted && !token.isCancelled && _field.allowed();
    try {
      final changes = await _field.reading.adoptedChanges(
        [number],
        _field.through,
        token,
      );
      if (active()) {
        setState(() {
          _preview = AsyncSnapshot.withData(
            ConnectionState.done,
            changes.single,
          );
        });
      }
    } on Exception catch (error) {
      if (active()) {
        setState(() {
          _preview = AsyncSnapshot.withError(ConnectionState.done, error);
        });
      }
    } finally {
      if (identical(_loading, token)) _loading = null;
    }
  }

  Widget _row(int number) {
    final canUse = _field.reading.canUseAdoptedChapter(number, _field.through);
    return CheckboxListTile(
      title: Text('带入第 $number 章的改写'),
      subtitle: canUse ? Text(_field.reading.chapters[number - 1].title) : null,
      value: _selected.contains(number),
      onChanged: canUse || _selected.contains(number)
          ? (value) => _select(number, value == true)
          : null,
      secondary: IconButton(
        tooltip: '查看第 $number 章的变更',
        icon: const Icon(Icons.compare_arrows),
        onPressed: canUse ? () => _showChange(number) : null,
      ),
      contentPadding: EdgeInsets.zero,
    );
  }

  Widget _previewPane(AsyncSnapshot<BookWorkAdoptedChange> preview) {
    if (preview.connectionState != ConnectionState.done) {
      return const LinearProgressIndicator();
    }
    final change = preview.data;
    if (change == null) return const Text('当前无法读取所选变更');
    final summary = _field.reading.visibleStageSummary(
      _field.reading.chapters[change.number - 1],
      change.stageSummary,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('第 ${change.number} 章 · 原作片段'),
        SelectableText(change.before),
        const SizedBox(height: 8),
        Text('第 ${change.number} 章 · 采用后片段'),
        SelectableText(change.after),
        if (summary != null) ...[
          const SizedBox(height: 8),
          const Text('采用稿摘要'),
          SelectableText(summary),
        ],
      ],
    );
  }

  List<Widget> _contents() => [
    const Text('所选章节的改动片段和可用摘要可带入本次改写。发送前可核对实际请求。'),
    TextField(
      controller: _number,
      keyboardType: TextInputType.number,
      onSubmitted: (_) => _locate(),
      decoration: InputDecoration(
        labelText: '按章号查找已采用的改写',
        suffixIcon: IconButton(
          tooltip: '查找章节',
          icon: const Icon(Icons.search),
          onPressed: _locate,
        ),
      ),
    ),
    if (_error case final message?) Text(message),
    for (final number in {
      ?_located,
      ..._selected,
      ..._field.reading.adoptedChaptersBefore(_field.through).take(5),
    })
      _row(number),
    if (_preview case final preview?) _previewPane(preview),
  ];

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _field.changes,
    builder: (context, _) => AlertDialog(
      constraints: const BoxConstraints(maxWidth: 880),
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      title: const Text('选择已采用的前文改写'),
      scrollable: true,
      content: SizedBox(
        width: 820,
        child: _field.allowed()
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: _contents(),
              )
            : const Text('此版本的阅读权限已变化'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed:
              _field.allowed() &&
                  _selected.every(
                    (number) => _field.reading.canUseAdoptedChapter(
                      number,
                      _field.through,
                    ),
                  )
              ? () => Navigator.pop(context, _selected.toList()..sort())
              : null,
          child: const Text('确认前文变更'),
        ),
      ],
    ),
  );
}
