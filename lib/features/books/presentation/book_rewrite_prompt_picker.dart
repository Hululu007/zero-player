import 'package:flutter/material.dart';

import '../domain/book_prompt_template.dart';

final class BookRewritePromptPicker extends StatefulWidget {
  const BookRewritePromptPicker({
    super.key,
    required this.load,
    required this.onChanged,
    this.selection,
  });

  final Future<List<BookPromptTemplate>> Function() load;
  final ValueChanged<BookPromptOverride?> onChanged;
  final BookPromptOverride? selection;

  @override
  State<BookRewritePromptPicker> createState() =>
      _BookRewritePromptPickerState();
}

final class _BookRewritePromptPickerState
    extends State<BookRewritePromptPicker> {
  static const _inherit = 'inherit';
  static const _builtIn = 'built-in';
  late final _versions = widget.load();

  BookPromptOverride? _selected(String? value) => switch (value) {
    null || _inherit => null,
    _builtIn => (revision: null),
    final revision => (revision: revision),
  };

  @override
  Widget build(BuildContext context) => ExpansionTile(
    title: const Text('进阶提示词'),
    maintainState: true,
    childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
    children: [
      FutureBuilder(
        future: _versions,
        builder: (context, snapshot) {
          final versions = snapshot.data ?? const <BookPromptTemplate>[];
          final selection = widget.selection;
          final value = selection == null
              ? _inherit
              : selection.revision ?? _builtIn;
          return DropdownButtonFormField<String>(
            initialValue: value,
            isExpanded: true,
            decoration: InputDecoration(
              labelText: '本次改写模板',
              errorText: snapshot.hasError ? '暂时无法读取历史模板' : null,
            ),
            items: [
              const DropdownMenuItem(value: _inherit, child: Text('沿用本书的生效模板')),
              const DropdownMenuItem(value: _builtIn, child: Text('使用内置提示词')),
              for (final version in versions)
                DropdownMenuItem(
                  value: version.id,
                  child: Text(
                    '${version.name} · ${version.id.substring(0, 8)}',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              if (selection?.revision != null &&
                  !versions.any((version) => version.id == selection!.revision))
                DropdownMenuItem(value: value, child: const Text('已选历史版本')),
            ],
            onChanged: snapshot.connectionState == ConnectionState.done
                ? (value) => widget.onChanged(_selected(value))
                : null,
          );
        },
      ),
    ],
  );
}
