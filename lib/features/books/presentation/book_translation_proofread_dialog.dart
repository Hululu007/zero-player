import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../domain/book_adopted_translation.dart';
import '../domain/book_adopted_translation_history.dart';

Future<AdoptedTranslationRevision?> showBookTranslationProofread(
  BuildContext context, {
  required AdoptedTranslationRevision revision,
  required String body,
  required Listenable accessChanges,
  required bool Function() allowed,
  required Future<AdoptedTranslationRevision> Function(
    Map<int, String>,
    CancellationToken,
  )
  save,
}) => showDialog<AdoptedTranslationRevision>(
  context: context,
  barrierDismissible: false,
  builder: (_) => _ProofreadDialog(
    revision: revision,
    body: body,
    accessChanges: accessChanges,
    allowed: allowed,
    save: save,
  ),
);

final class _ProofreadDialog extends StatefulWidget {
  const _ProofreadDialog({
    required this.revision,
    required this.body,
    required this.accessChanges,
    required this.allowed,
    required this.save,
  });

  final AdoptedTranslationRevision revision;
  final String body;
  final Listenable accessChanges;
  final bool Function() allowed;
  final Future<AdoptedTranslationRevision> Function(
    Map<int, String>,
    CancellationToken,
  )
  save;

  @override
  State<_ProofreadDialog> createState() => _ProofreadState();
}

final class _ProofreadState extends State<_ProofreadDialog> {
  late final _blocks = widget.revision.value.blocks;
  late final _input = TextEditingController(text: _blocks.first.text);
  final _edits = <int, String>{};
  CancellationToken? _saving;
  String? _message;
  var _index = 0;

  void _select(int index) {
    final text = _edits[index] ?? _blocks[index].text;
    _input.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    setState(() => _index = index);
  }

  void _change(String text) {
    setState(() {
      if (text == _blocks[_index].text) {
        _edits.remove(_index);
      } else {
        _edits[_index] = text;
      }
      _message = null;
    });
  }

  Future<void> _save() async {
    if (_saving != null || _edits.isEmpty || !widget.allowed()) return;
    for (final entry in _edits.entries) {
      if (!AdoptedChapterTranslation.validBlockText(entry.value)) {
        _select(entry.key);
        setState(() => _message = '请输入译文，每段最多 24,000 字符');
        return;
      }
    }
    final token = CancellationToken();
    setState(() {
      _saving = token;
      _message = null;
    });
    try {
      final revised = await widget.save(Map.unmodifiable(_edits), token);
      if (mounted && widget.allowed() && !token.isCancelled) {
        Navigator.pop(context, revised);
      }
    } on RequestCancelled {
      return;
    } on ContentBlocked {
      if (mounted) setState(() => _message = '当前规则限制保存此译文');
    } on FormatException catch (error) {
      if (mounted) setState(() => _message = error.message);
    } on Exception {
      if (mounted) setState(() => _message = '修订未保存，请重试');
    } finally {
      if (mounted) setState(() => _saving = null);
    }
  }

  @override
  void dispose() {
    _saving?.cancel();
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.accessChanges,
    builder: (context, _) {
      final allowed = widget.allowed();
      final busy = _saving != null;
      return PopScope(
        canPop: !busy,
        child: AlertDialog(
          title: const Text('校对译文'),
          scrollable: true,
          content: allowed ? _editor(busy) : const Text('当前规则限制访问'),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.pop(context),
              child: Text(allowed ? '取消' : '关闭'),
            ),
            if (allowed)
              FilledButton(
                onPressed: busy || _edits.isEmpty ? null : _save,
                child: const Text('保存修订'),
              ),
          ],
        ),
      );
    },
  );

  Widget _editor(bool busy) {
    final section = _blocks[_index];
    return SizedBox(
      width: 560,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('第 ${_index + 1} / ${_blocks.length} 段'),
              Wrap(
                children: [
                  TextButton(
                    onPressed: busy || _index == 0
                        ? null
                        : () => _select(_index - 1),
                    child: const Text('上一段'),
                  ),
                  TextButton(
                    onPressed: busy || _index + 1 == _blocks.length
                        ? null
                        : () => _select(_index + 1),
                    child: const Text('下一段'),
                  ),
                ],
              ),
            ],
          ),
          const Text('原文'),
          SelectableText(widget.body.substring(section.start, section.end)),
          const SizedBox(height: 12),
          TextField(
            controller: _input,
            enabled: !busy,
            minLines: 3,
            maxLines: 6,
            onChanged: _change,
            decoration: const InputDecoration(
              labelText: '本段译文',
              alignLabelWithHint: true,
              border: OutlineInputBorder(),
            ),
          ),
          if (busy) const LinearProgressIndicator(),
          if (_message case final message?) Text(message),
        ],
      ),
    );
  }
}
