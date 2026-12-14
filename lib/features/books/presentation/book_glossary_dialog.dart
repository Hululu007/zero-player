import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../application/book_translation_glossary.dart';

Future<void> showBookGlossary(
  BuildContext context, {
  required BookGlossarySnapshot initial,
  required Future<BookGlossarySnapshot> Function(
    BookGlossarySnapshot previous,
    List<BookGlossaryTerm> terms,
  )
  save,
  required bool Function() allowed,
  required Listenable accessChanges,
}) => showDialog<void>(
  context: context,
  builder: (_) => ListenableBuilder(
    listenable: accessChanges,
    child: _BookGlossaryDialog(initial, save, allowed),
    builder: (context, child) {
      if (allowed()) return child!;
      final route = ModalRoute.of(context);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route != null && route.isActive) {
          route.navigator?.removeRoute(route);
        }
      });
      return const SizedBox.shrink();
    },
  ),
);

final class _BookGlossaryDialog extends StatefulWidget {
  const _BookGlossaryDialog(this.initial, this.save, this.allowed);

  final BookGlossarySnapshot initial;
  final Future<BookGlossarySnapshot> Function(
    BookGlossarySnapshot previous,
    List<BookGlossaryTerm> terms,
  )
  save;
  final bool Function() allowed;

  @override
  State<_BookGlossaryDialog> createState() => _BookGlossaryDialogState();
}

final class _BookGlossaryDialogState extends State<_BookGlossaryDialog> {
  late BookGlossarySnapshot _active = widget.initial;
  final _source = TextEditingController();
  final _language = TextEditingController();
  final _translation = TextEditingController();
  bool _editing = false, _busy = false;
  BookGlossaryTerm? _selected;
  String? _error;

  void _edit([BookGlossaryTerm? term]) => setState(() {
    _editing = true;
    _selected = term;
    _source.text = term?.source ?? '';
    _language.text = term?.language ?? '简体中文';
    _translation.text = term?.translation ?? '';
    _error = null;
  });

  Future<void> _replace(
    BookGlossaryTerm? before,
    BookGlossaryTerm? after,
  ) async {
    if (_busy || !widget.allowed()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final next = await widget.save(_active, [
        for (final term in _active.terms)
          if (term != before) term,
        ?after,
      ]);
      if (mounted && widget.allowed()) {
        setState(() {
          _active = next;
          _editing = false;
        });
      }
    } on RequestCancelled {
      return;
    } on ContentBlocked {
      if (mounted && widget.allowed()) setState(() => _error = '当前规则限制这条术语');
    } on FormatException catch (error) {
      if (mounted && widget.allowed()) setState(() => _error = error.message);
    } on Exception {
      if (mounted && widget.allowed()) setState(() => _error = '术语表暂时无法保存');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _source.dispose();
    _language.dispose();
    _translation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(_editing ? '编辑术语' : '本书术语表'),
    scrollable: true,
    content: SizedBox(
      width: 480,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_editing) ...[
            _field(_source, '原词'),
            _field(_language, '目标语言'),
            _field(_translation, '译名'),
          ] else if (_active.terms.isEmpty)
            const Text('尚无术语')
          else
            for (final term in _active.terms) _tile(term),
          if (_busy) const LinearProgressIndicator(),
          if (_error case final error?) Text(error),
        ],
      ),
    ),
    actions: _actions(context),
  );

  TextField _field(TextEditingController controller, String label) => TextField(
    controller: controller,
    enabled: !_busy,
    maxLength: 120,
    decoration: InputDecoration(labelText: label),
  );

  Widget _tile(BookGlossaryTerm term) => ListTile(
    title: Text(term.source),
    subtitle: Text('${term.language} · ${term.translation}'),
    onTap: _busy || term.locked ? null : () => _edit(term),
    trailing: IconButton(
      tooltip: term.locked ? '解除锁定' : '锁定术语',
      icon: Icon(term.locked ? Icons.lock : Icons.lock_open_outlined),
      onPressed: _busy
          ? null
          : () => _replace(
              term,
              BookGlossaryTerm(
                source: term.source,
                language: term.language,
                translation: term.translation,
                locked: !term.locked,
              ),
            ),
    ),
  );

  List<Widget> _actions(BuildContext context) => [
    TextButton(
      onPressed: _busy
          ? null
          : _editing
          ? () => setState(() {
              _editing = false;
              _error = null;
            })
          : () => Navigator.pop(context),
      child: Text(_editing ? '返回术语表' : '关闭'),
    ),
    if (_editing && _selected != null)
      TextButton(
        onPressed: _busy ? null : () => _replace(_selected, null),
        child: const Text('移除术语'),
      ),
    if (_editing)
      FilledButton(
        onPressed: _busy
            ? null
            : () => _replace(
                _selected,
                BookGlossaryTerm(
                  source: _source.text,
                  language: _language.text,
                  translation: _translation.text,
                ),
              ),
        child: const Text('保存术语'),
      )
    else
      FilledButton(
        onPressed:
            _busy || _active.terms.length >= BookTranslationGlossary.maxTerms
            ? null
            : _edit,
        child: const Text('添加术语'),
      ),
  ];
}
