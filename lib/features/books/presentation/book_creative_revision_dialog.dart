import 'package:flutter/material.dart';

typedef BookCreativeRevisionChoice = ({String text, bool export});

final class BookCreativeRevisionDialog extends StatefulWidget {
  const BookCreativeRevisionDialog({
    super.key,
    required this.original,
    required this.revisions,
    required this.canExport,
  });

  final String original;
  final List<String> revisions;
  final bool canExport;

  @override
  State<BookCreativeRevisionDialog> createState() =>
      _BookCreativeRevisionState();
}

final class _BookCreativeRevisionState
    extends State<BookCreativeRevisionDialog> {
  int? _selected;

  @override
  Widget build(BuildContext context) {
    final revisions = widget.revisions;
    final selected = _selected;
    return AlertDialog(
      constraints: const BoxConstraints(maxWidth: 920),
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      title: Text(selected == null ? '草稿历史' : '草稿版本 ${selected + 1}'),
      scrollable: selected != null,
      content: selected == null
          ? _list(revisions)
          : _compare(revisions[selected]),
      actions: [
        TextButton(
          onPressed: selected == null
              ? () => Navigator.pop(context)
              : () => setState(() => _selected = null),
          child: Text(selected == null ? '关闭' : '返回历史'),
        ),
        if (selected != null) ...[
          TextButton(
            onPressed: () => Navigator.pop<BookCreativeRevisionChoice>(
              context,
              (text: revisions[selected], export: false),
            ),
            child: const Text('载入编辑'),
          ),
          if (widget.canExport)
            FilledButton(
              onPressed: () => Navigator.pop<BookCreativeRevisionChoice>(
                context,
                (text: revisions[selected], export: true),
              ),
              child: const Text('另存此版本'),
            ),
        ],
      ],
    );
  }

  Widget _list(List<String> revisions) {
    if (revisions.isEmpty) return const Text('尚无此前保存的草稿');
    return SizedBox(
      width: 860,
      height: 240,
      child: ListView.builder(
        itemCount: revisions.length,
        itemBuilder: (context, position) {
          final index = revisions.length - position - 1;
          return ListTile(
            title: Text('草稿版本 ${index + 1}'),
            subtitle: Text(
              revisions[index],
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: () => setState(() => _selected = index),
          );
        },
      ),
    );
  }

  Widget _compare(String revision) => SizedBox(
    width: 860,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('原作选区'),
        SelectableText(widget.original),
        const SizedBox(height: 12),
        const Text('这一版草稿'),
        SelectableText(revision),
      ],
    ),
  );
}
