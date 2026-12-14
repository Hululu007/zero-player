import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../application/book_reading_assistant.dart';
import '../domain/book_assistant.dart';

typedef RunBookAssistant =
    Future<BookAssistantResult> Function(
      BookAssistantPurpose purpose,
      String input,
      CancellationToken token,
    );

Future<bool?> showBookAssistant(
  BuildContext context, {
  required BookReadingAssistant assistant,
  required String quote,
  required RunBookAssistant run,
  required bool Function() allowed,
  required Listenable accessChanges,
}) {
  if (assistant.excerptPurposes.isEmpty) return Future.value();
  return showDialog<bool>(
    context: context,
    builder: (_) =>
        _BookAssistantDialog(assistant, quote, run, allowed, accessChanges),
  );
}

final class _BookAssistantDialog extends StatefulWidget {
  const _BookAssistantDialog(
    this.assistant,
    this.quote,
    this.run,
    this.allowed,
    this.accessChanges,
  );
  final BookReadingAssistant assistant;
  final String quote;
  final RunBookAssistant run;
  final bool Function() allowed;
  final Listenable accessChanges;

  @override
  State<_BookAssistantDialog> createState() => _BookAssistantDialogState();
}

final class _BookAssistantDialogState extends State<_BookAssistantDialog>
    with WidgetsBindingObserver {
  late BookAssistantPurpose _purpose = widget.assistant.excerptPurposes.first;
  late final _input = TextEditingController(text: _labels(_purpose).initial);
  CancellationToken? _token;
  BookAssistantResult? _result;
  String? _message;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.accessChanges.addListener(_revalidate);
    _revalidate();
  }

  void _revalidate() {
    if (widget.allowed()) return;
    _token?.cancel();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route != null && route.isActive) route.navigator?.removeRoute(route);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _token?.cancel();
    }
  }

  Future<void> _run() async {
    if (_token != null || !widget.allowed()) return;
    final token = CancellationToken();
    final value = _input.text;
    setState(() {
      _token = token;
      _message = null;
      _result = null;
    });
    try {
      final result = await widget.run(_purpose, value, token);
      token.check();
      if (mounted && widget.allowed()) setState(() => _result = result);
    } on RequestCancelled {
      if (mounted && widget.allowed()) setState(() => _message = '任务已暂停，可重新发起');
    } on FormatException catch (error) {
      if (mounted && widget.allowed()) setState(() => _message = error.message);
    } catch (_) {
      if (mounted && widget.allowed()) setState(() => _message = '本机任务未完成，可重试');
    } finally {
      if (mounted) setState(() => _token = null);
    }
  }

  @override
  void dispose() {
    widget.accessChanges.removeListener(_revalidate);
    WidgetsBinding.instance.removeObserver(this);
    _token?.cancel();
    _input.dispose();
    super.dispose();
  }

  ({String name, String field, String action, String initial}) _labels(
    BookAssistantPurpose purpose,
  ) => switch (purpose) {
    BookAssistantPurpose.translation => (
      name: '翻译',
      field: '目标语言',
      action: '翻译选区',
      initial: '简体中文',
    ),
    BookAssistantPurpose.question => (
      name: '问答',
      field: '关于这个选区的问题',
      action: '提交问题',
      initial: '',
    ),
    BookAssistantPurpose.terminology => (
      name: '术语',
      field: '要找的术语',
      action: '提取术语',
      initial: '人物、地点和设定词',
    ),
    BookAssistantPurpose.summary => (
      name: '总结',
      field: '总结重点',
      action: '总结选区',
      initial: '概括这段发生的事情',
    ),
    BookAssistantPurpose.creative ||
    BookAssistantPurpose.creativeDirections ||
    BookAssistantPurpose.stageOutline ||
    BookAssistantPurpose.storyFacts => throw ArgumentError.value(purpose),
  };

  void _choose(BookAssistantPurpose purpose) {
    if (_purpose == purpose) return;
    setState(() {
      _purpose = purpose;
      _input.text = _labels(purpose).initial;
      _result = null;
      _message = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.allowed()) return const SizedBox.shrink();
    final labels = _labels(_purpose);
    final busy = _token != null;
    final budget = widget.assistant.budget;
    return AlertDialog(
      title: const Text('阅读助手'),
      scrollable: true,
      content: SizedBox(
        width: 500,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.assistant.provider.label),
            Text('每日上限 ${budget.requests} 次，${budget.characters} 字符'),
            const SizedBox(height: 10),
            Text(widget.quote, maxLines: 4, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final purpose in widget.assistant.excerptPurposes)
                  ChoiceChip(
                    label: Text(_labels(purpose).name),
                    selected: _purpose == purpose,
                    onSelected: busy ? null : (_) => _choose(purpose),
                  ),
              ],
            ),
            TextField(
              controller: _input,
              enabled: !busy,
              maxLength: BookReadingAssistant.maxInputLength,
              decoration: InputDecoration(labelText: labels.field),
            ),
            if (busy) const LinearProgressIndicator(),
            if (_message case final message?) Text(message),
            if (_result case final result?) ...[
              SelectableText(result.text),
              if (result.citation != null)
                TextButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('查看原文出处'),
                ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: busy ? _token!.cancel : () => Navigator.pop(context),
          child: Text(busy ? '暂停' : '关闭'),
        ),
        FilledButton(onPressed: busy ? null : _run, child: Text(labels.action)),
      ],
    );
  }
}
