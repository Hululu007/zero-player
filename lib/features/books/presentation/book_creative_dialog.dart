import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../../../core/platform/protected_book_export.dart';
import '../application/book_reading_assistant.dart';
import '../data/book_creative_drafts.dart';
import 'book_creative_revision_dialog.dart';

typedef GenerateBookCreativeDraft =
    Future<String> Function(String direction, CancellationToken token);
typedef RunScopedBookTrial =
    Future<String?> Function(
      BuildContext,
      CancellationToken,
      Widget Function(Widget),
      String?,
    );

Future<void> showBookCreativeDraft(
  BuildContext context,
  BookCreativeDrafts drafts, {
  required String location,
  required Listenable accessChanges,
  required bool confirmCopy,
  Future<bool> Function(BuildContext context, String draft)? adopt,
  Future<void> Function(BuildContext context, String draft)? exportDraft,
  GenerateBookCreativeDraft? generate,
  RunScopedBookTrial? scopedTrial,
  String? initialInstruction,
  bool closeOnAdoption = false,
  String exportLabel = '另存修改版 TXT',
  String adoptionMessage = '已采用到本章分支',
}) async {
  final quote = drafts.selection.quote;
  drafts.check(quote);
  Widget guard(Widget content) => ListenableBuilder(
    listenable: accessChanges,
    child: content,
    builder: (context, child) {
      try {
        drafts.check(quote);
        return child!;
      } on Exception {
        final route = ModalRoute.of(context);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (route != null && route.isActive) {
            route.navigator?.removeRoute(route);
          }
        });
        return const SizedBox.shrink();
      }
    },
  );

  if (confirmCopy) {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => guard(
        AlertDialog(
          title: const Text('创建创意副本？'),
          scrollable: true,
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('《${drafts.book.title}》 · $location'),
              const SizedBox(height: 8),
              Text(quote, maxLines: 4, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 12),
              const Text('改写会保存在这个选区的独立副本中，原书可随时对照。'),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('创建创意副本'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !context.mounted) return;
  }
  final existing = await drafts.open(createCopy: confirmCopy);
  if (!context.mounted) return;
  drafts.check(quote);
  await showDialog<void>(
    context: context,
    builder: (_) => guard(
      _BookCreativeDialog(
        drafts,
        existing,
        adopt,
        exportDraft,
        generate,
        scopedTrial,
        initialInstruction,
        closeOnAdoption,
        exportLabel,
        adoptionMessage,
        guard,
      ),
    ),
  );
}

final class _BookCreativeDialog extends StatefulWidget {
  const _BookCreativeDialog(
    this.drafts,
    this.existing,
    this.adopt,
    this.exportDraft,
    this.generate,
    this.scopedTrial,
    this.initialInstruction,
    this.closeOnAdoption,
    this.exportLabel,
    this.adoptionMessage,
    this.guard,
  );
  final BookCreativeDrafts drafts;
  final String? existing;
  final Future<bool> Function(BuildContext, String)? adopt;
  final Future<void> Function(BuildContext, String)? exportDraft;
  final GenerateBookCreativeDraft? generate;
  final RunScopedBookTrial? scopedTrial;
  final String? initialInstruction;
  final bool closeOnAdoption;
  final String exportLabel;
  final String adoptionMessage;
  final Widget Function(Widget) guard;

  @override
  State<_BookCreativeDialog> createState() => _BookCreativeDialogState();
}

final class _BookCreativeDialogState extends State<_BookCreativeDialog>
    with WidgetsBindingObserver {
  late String? _saved = widget.existing;
  late final _text = TextEditingController(
    text: _saved ?? widget.drafts.selection.quote,
  );
  late final _instruction = TextEditingController(
    text: widget.initialInstruction,
  );
  String? _previous;
  String? _message;
  bool _saving = false;
  CancellationToken? _generation;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.initialInstruction != null && widget.scopedTrial != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_scopedTrial());
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _generation?.cancel();
  }

  Future<void> _adopt() async {
    final draft = _text.text;
    setState(() {
      _saving = true;
      _message = null;
    });
    try {
      widget.drafts.check(draft);
      final adopted = await widget.adopt!(context, draft);
      if (!mounted || !adopted) return;
      if (widget.closeOnAdoption) {
        if (ModalRoute.isCurrentOf(context) == true) Navigator.pop(context);
      } else {
        setState(() => _message = widget.adoptionMessage);
      }
    } on FormatException catch (error) {
      if (mounted) setState(() => _message = error.message);
    } on Exception {
      if (mounted) setState(() => _message = '无法采用当前试写');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _save() async {
    final draft = _text.text;
    setState(() {
      _saving = true;
      _message = null;
    });
    try {
      await widget.drafts.save(draft, expected: _saved);
      if (!mounted) return;
      setState(() {
        _saved = draft;
        _message = '草稿已保存';
      });
    } on FormatException catch (error) {
      if (mounted) setState(() => _message = error.message);
    } on Exception {
      if (mounted) setState(() => _message = '无法保存草稿');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _showHistory() async {
    setState(() {
      _saving = true;
      _message = null;
    });
    try {
      final versions = await widget.drafts.revisionHistory();
      if (!mounted) return;
      final choice = await showDialog<BookCreativeRevisionChoice>(
        context: context,
        builder: (_) => widget.guard(
          BookCreativeRevisionDialog(
            original: widget.drafts.selection.quote,
            revisions: versions,
            canExport: widget.exportDraft != null,
          ),
        ),
      );
      if (!mounted || choice == null) return;
      widget.drafts.check(choice.text);
      if (choice.export) {
        await _export(historical: choice.text);
      } else {
        setState(() {
          _text.text = choice.text;
          _previous = null;
          _message = '已载入历史草稿，保存后成为当前版本';
        });
      }
    } on FormatException catch (error) {
      if (mounted) setState(() => _message = error.message);
    } on Exception {
      if (mounted) setState(() => _message = '无法打开草稿历史');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _generate() async {
    final direction = await showDialog<String>(
      context: context,
      builder: (_) => widget.guard(const _CreativeDirectionDialog()),
    );
    if (!mounted || direction == null) return;
    await _applyTrial((token) {
      widget.drafts.check(direction);
      return widget.generate!(direction, token);
    });
  }

  Future<void> _scopedTrial() async {
    FocusScope.of(context).unfocus();
    final input = widget.initialInstruction == null
        ? null
        : _instruction.text.trim();
    if (input != null &&
        (input.isEmpty || input.length > BookReadingAssistant.maxInputLength)) {
      setState(() => _message = '请在「调整改写要求」里填写有效的改写要求');
      return;
    }
    await _applyTrial(
      (token) => widget.scopedTrial!(context, token, widget.guard, input),
    );
  }

  Future<void> _applyTrial(
    Future<String?> Function(CancellationToken) generate,
  ) async {
    final token = CancellationToken();
    setState(() {
      _saving = true;
      _message = null;
      _generation = token;
    });
    try {
      final draft = await generate(token);
      token.check();
      if (!mounted || draft == null) return;
      widget.drafts.check(draft);
      if (draft.trim().isEmpty ||
          draft.length > BookCreativeDrafts.maxTextLength) {
        throw const FormatException('试写字数超出当前选区的编辑范围');
      }
      setState(() {
        _previous = _text.text != draft ? _text.text : null;
        _text.text = draft;
        _message = widget.adopt == null ? '试写已生成，可编辑后保存' : '试写已生成，可编辑后保存或采用';
      });
    } on RequestCancelled {
      if (mounted) setState(() => _message = '试写已停止');
    } on FormatException catch (error) {
      if (mounted) setState(() => _message = error.message);
    } on Exception {
      if (mounted) setState(() => _message = '暂时无法生成试写');
    } finally {
      if (mounted) {
        setState(() {
          _generation = null;
          _saving = false;
        });
      }
    }
  }

  Future<void> _export({String? historical}) async {
    final text = historical ?? _saved;
    if (text == null || historical == null && text != _text.text) return;
    setState(() {
      _saving = true;
      _message = null;
    });
    try {
      await widget.exportDraft!(context, text);
      if (mounted) setState(() => _message = '已另存修改版');
    } on BookExportCancelled {
      return;
    } on RequestCancelled {
      return;
    } on BookExportCleanupFailure catch (error) {
      if (mounted) setState(() => _message = error.message);
    } on BookExportInterrupted catch (error) {
      if (mounted) setState(() => _message = error.message);
    } on FormatException catch (error) {
      if (mounted) setState(() => _message = error.message);
    } on Exception {
      if (mounted) setState(() => _message = '暂时无法另存修改版');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _generation?.cancel();
    _instruction.dispose();
    _text.dispose();
    super.dispose();
  }

  Widget _compare(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= 880;
    final theme = Theme.of(context);
    final original = Material(
      borderRadius: BorderRadius.circular(14),
      color: theme.colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.scopedTrial == null ? '原作选区' : '当前版本选区',
              style: theme.textTheme.labelLarge,
            ),
            const SizedBox(height: 6),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: size.height * (wide ? .50 : .16),
              ),
              child: SingleChildScrollView(
                primary: false,
                child: SelectableText(
                  widget.drafts.selection.quote,
                  style: theme.textTheme.bodyLarge?.copyWith(height: 1.6),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    final editor = TextField(
      controller: _text,
      enabled: !_saving,
      minLines: wide ? 7 : 4,
      maxLines: wide ? 16 : 9,
      maxLength: BookCreativeDrafts.maxTextLength,
      style: theme.textTheme.bodyLarge?.copyWith(height: 1.6),
      onChanged: widget.exportDraft == null ? null : (_) => setState(() {}),
      decoration: const InputDecoration(
        labelText: '本机试写',
        alignLabelWithHint: true,
        border: OutlineInputBorder(),
      ),
    );
    if (!wide) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [original, const SizedBox(height: 18), editor],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: original),
        const SizedBox(width: 18),
        Expanded(child: editor),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('扇动蝴蝶的翅膀'),
    constraints: const BoxConstraints(maxWidth: 1180),
    insetPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
    scrollable: true,
    content: SizedBox(
      width: 1120,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.initialInstruction != null)
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('调整改写要求'),
              children: [
                TextField(
                  controller: _instruction,
                  enabled: !_saving,
                  minLines: 2,
                  maxLines: 6,
                  maxLength: BookReadingAssistant.maxInputLength,
                  decoration: const InputDecoration(
                    labelText: '改写要求',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          const SizedBox(height: 12),
          _compare(context),
          if (_generation != null) const LinearProgressIndicator(),
          if (_message case final message?) Text(message),
          if (_previous case final previous?)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                icon: const Icon(Icons.swap_horiz),
                onPressed: _saving
                    ? null
                    : () => setState(() {
                        _previous = _text.text;
                        _text.text = previous;
                        _message = '已切换试写，当前内容可编辑后保存';
                      }),
                label: const Text('切换到上一次试写'),
              ),
            ),
        ],
      ),
    ),
    actionsPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
    actions: [
      Wrap(alignment: WrapAlignment.end, spacing: 6, children: _actions()),
    ],
  );

  List<Widget> _actions() => [
    TextButton(
      onPressed: () => Navigator.pop(context),
      child: const Text('关闭'),
    ),
    if (_saved != null)
      TextButton(
        onPressed: _saving ? null : _showHistory,
        child: const Text('查看草稿历史'),
      ),
    if (_generation != null)
      TextButton(onPressed: _generation!.cancel, child: const Text('停止试写'))
    else ...[
      if (widget.generate != null && widget.initialInstruction == null)
        TextButton(
          onPressed: _saving ? null : _generate,
          child: const Text('按方向试写'),
        ),
      if (widget.scopedTrial != null)
        TextButton(
          onPressed: _saving ? null : _scopedTrial,
          child: Text(widget.initialInstruction == null ? '核对试写材料' : '重新生成'),
        ),
    ],
    FilledButton(onPressed: _saving ? null : _save, child: const Text('保存草稿')),
    if (widget.adopt != null)
      FilledButton.tonal(
        onPressed: _saving ? null : _adopt,
        child: const Text('采用到分支'),
      ),
    if (widget.exportDraft != null)
      FilledButton.tonal(
        onPressed: _saving || _saved == null || _text.text != _saved
            ? null
            : _export,
        child: Text(widget.exportLabel),
      ),
  ];
}

final class _CreativeDirectionDialog extends StatefulWidget {
  const _CreativeDirectionDialog();

  @override
  State<_CreativeDirectionDialog> createState() => _CreativeDirectionState();
}

final class _CreativeDirectionState extends State<_CreativeDirectionDialog> {
  final _direction = TextEditingController();

  @override
  void dispose() {
    _direction.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    constraints: const BoxConstraints(maxWidth: 800),
    insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
    title: const Text('试写方向'),
    scrollable: true,
    content: SizedBox(
      width: 740,
      child: TextField(
        controller: _direction,
        autofocus: true,
        maxLength: BookReadingAssistant.maxInputLength,
        maxLines: 4,
        decoration: const InputDecoration(labelText: '希望在选区里改写什么'),
        onChanged: (_) => setState(() {}),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: _direction.text.trim().isEmpty
            ? null
            : () => Navigator.pop(context, _direction.text.trim()),
        child: const Text('开始试写'),
      ),
    ],
  );
}
