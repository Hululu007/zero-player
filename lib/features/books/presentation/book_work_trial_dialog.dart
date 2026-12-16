import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/network/cancellation_token.dart';
import '../application/book_reading_assistant.dart';
import '../application/book_work_trial_context.dart';

enum BookWorkTrialChannel { local, configured }

typedef BookWorkTrialChoice = ({
  BookWorkTrialChannel channel,
  int start,
  String direction,
  bool suggestDirections,
  BookWorkTrialContext material,
});

Future<BookWorkTrialChoice?> showBookWorkTrial(
  BuildContext context, {
  required int currentChapter,
  required bool local,
  required bool localDirections,
  required bool configured,
  bool allowEarlier = true,
  required CancellationToken lifetime,
  required Widget Function(Widget) guard,
  required Future<BookWorkTrialContext> Function(int, CancellationToken) load,
}) => showDialog<BookWorkTrialChoice>(
  context: context,
  builder: (_) => guard(
    _BookWorkTrialDialog(
      currentChapter,
      local,
      localDirections,
      configured,
      allowEarlier,
      lifetime,
      load,
    ),
  ),
);

final class _BookWorkTrialDialog extends StatefulWidget {
  const _BookWorkTrialDialog(
    this.currentChapter,
    this.local,
    this.localDirections,
    this.configured,
    this.allowEarlier,
    this.lifetime,
    this.load,
  );

  final int currentChapter;
  final bool local, localDirections, configured, allowEarlier;
  final CancellationToken lifetime;
  final Future<BookWorkTrialContext> Function(int, CancellationToken) load;

  @override
  State<_BookWorkTrialDialog> createState() => _BookWorkTrialState();
}

final class _BookWorkTrialState extends State<_BookWorkTrialDialog> {
  late final _start = TextEditingController(text: '${widget.currentChapter}');
  final _direction = TextEditingController();
  late final void Function() _detach;
  CancellationToken? _loading;
  BookWorkTrialContext? _material;
  String? _message;

  @override
  void initState() {
    super.initState();
    _detach = widget.lifetime.listen(() {
      _loading?.cancel();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final route = ModalRoute.of(context);
        if (route != null && route.isActive) {
          route.navigator?.removeRoute(route);
        }
      });
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !widget.lifetime.isCancelled) _prepare();
    });
  }

  @override
  void dispose() {
    _detach();
    _loading?.cancel();
    _start.dispose();
    _direction.dispose();
    super.dispose();
  }

  int? get _first {
    final first = int.tryParse(_start.text);
    return first == null || first < 1 || first > widget.currentChapter
        ? null
        : first;
  }

  Future<void> _prepare() async {
    final first = _first;
    if (first == null || _loading != null || widget.lifetime.isCancelled) {
      return;
    }
    final token = CancellationToken();
    setState(() {
      _loading = token;
      _material = null;
      _message = null;
    });
    try {
      final material = await widget.load(first, token);
      token.check();
      if (mounted) setState(() => _material = material);
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (mounted) setState(() => _message = error.message);
    } on Exception {
      if (mounted) setState(() => _message = '无法读取当前版本的设定');
    } finally {
      if (mounted) setState(() => _loading = null);
    }
  }

  void _choose(BookWorkTrialChannel channel, {bool suggestDirections = false}) {
    final material = _material;
    final first = _first;
    final direction = _direction.text.trim();
    if (material == null ||
        material.uncheckedLocked != 0 ||
        first == null ||
        (!suggestDirections && direction.isEmpty) ||
        widget.lifetime.isCancelled) {
      return;
    }
    Navigator.pop(context, (
      channel: channel,
      start: first,
      direction: direction.isNotEmpty ? direction : '请为当前选区提出不同的故事走向。',
      suggestDirections: suggestDirections,
      material: material,
    ));
  }

  @override
  Widget build(BuildContext context) {
    if (widget.lifetime.isCancelled) return const SizedBox.shrink();
    final busy = _loading != null;
    final material = _material;
    final ready = !busy && material != null && material.uncheckedLocked == 0;
    final custom = ready && _direction.text.trim().isNotEmpty;
    return AlertDialog(
      constraints: const BoxConstraints(maxWidth: 880),
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      title: const Text('核对试写材料'),
      scrollable: true,
      content: SizedBox(
        width: 820,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('设定范围截至当前第 ${widget.currentChapter} 章'),
            if (widget.allowEarlier && widget.currentChapter > 1)
              TextField(
                controller: _start,
                enabled: !busy,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: InputDecoration(
                  labelText: '设定起始章',
                  errorText: _first == null ? '请输入当前章或更早的章节号' : null,
                ),
                onChanged: (_) => setState(() {
                  _material = null;
                  _message = null;
                }),
              ),
            if (widget.local || widget.configured)
              TextField(
                controller: _direction,
                enabled: !busy,
                maxLength: BookReadingAssistant.maxInputLength,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: '试写方向',
                  hintText: '可指定情节、视角或风格',
                ),
                onChanged: (_) => setState(() {}),
              ),
            if (busy) const LinearProgressIndicator(),
            if (_message case final message?) Text(message),
            if (material != null) ..._facts(material),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
        if (material == null)
          FilledButton.tonal(
            onPressed: busy || _first == null ? null : _prepare,
            child: const Text('预览此范围'),
          ),
        if (widget.localDirections || widget.configured)
          _directionsButton(ready),
        if (widget.local)
          FilledButton(
            onPressed: custom
                ? () => _choose(BookWorkTrialChannel.local)
                : null,
            child: const Text('开始本机试写'),
          ),
        if (widget.configured)
          FilledButton.tonal(
            onPressed: custom
                ? () => _choose(BookWorkTrialChannel.configured)
                : null,
            child: const Text('检查试写服务'),
          ),
      ],
    );
  }

  Widget _directionsButton(bool enabled) {
    const label = '给我一些选择';
    if (widget.localDirections && widget.configured) {
      return PopupMenuButton<BookWorkTrialChannel>(
        enabled: enabled,
        tooltip: label,
        onSelected: (channel) => _choose(channel, suggestDirections: true),
        itemBuilder: (_) => const [
          PopupMenuItem(value: BookWorkTrialChannel.local, child: Text('本机助手')),
          PopupMenuItem(
            value: BookWorkTrialChannel.configured,
            child: Text('模型服务'),
          ),
        ],
        child: const Padding(
          padding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Text(label),
        ),
      );
    }
    final channel = widget.localDirections
        ? BookWorkTrialChannel.local
        : BookWorkTrialChannel.configured;
    return TextButton(
      onPressed: enabled
          ? () => _choose(channel, suggestDirections: true)
          : null,
      child: const Text(label),
    );
  }

  List<Widget> _facts(BookWorkTrialContext material) => [
    Text('本次使用 ${material.facts.length} 条设定'),
    if (material.withoutNotes > 0)
      Text('${material.withoutNotes} 章没有已记录的设定或提纲'),
    if (material.unchecked > 0) Text('${material.unchecked} 条待核对设定未使用'),
    if (material.uncheckedLocked > 0) const Text('请在设定页核对锁定项后再试写'),
    if (material.overBudget > 0) Text('${material.overBudget} 条设定超出本次用量'),
    for (final (:note, :historical) in material.facts)
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(note.entry.displayTitle),
        subtitle: Text(
          [
            note.chapter.title,
            if (note.entry.perspective.isNotEmpty) note.entry.perspective,
            if (historical) '过往依据',
            if (note.entry.locked) '已锁定',
            note.entry.content,
          ].join(' · '),
        ),
      ),
    ExpansionTile(
      title: const Text('查看实际设定材料'),
      tilePadding: EdgeInsets.zero,
      children: [SelectableText(material.json)],
    ),
  ];
}
