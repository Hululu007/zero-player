import 'package:flutter/material.dart';

import '../data/book_offline_export.dart';
import '../domain/book.dart';

Future<BookTextExportFormat?> chooseOfflineBookExportFormat(
  BuildContext context,
  BookKind kind, {
  String title = '导出离线章节',
  String description = '按当前目录顺序组装已有离线章节。',
  Widget Function(Widget)? wrap,
}) async {
  if (kind != BookKind.text) return BookTextExportFormat.plainText;
  return showDialog<BookTextExportFormat>(
    context: context,
    builder: (context) {
      final dialog = SimpleDialog(
        title: Text(title),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(description),
          ),
          SimpleDialogOption(
            onPressed: () =>
                Navigator.pop(context, BookTextExportFormat.plainText),
            child: const Text('普通文本 (.txt)'),
          ),
          SimpleDialogOption(
            onPressed: () =>
                Navigator.pop(context, BookTextExportFormat.markdown),
            child: const Text('Markdown (.md)'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
        ],
      );
      return wrap?.call(dialog) ?? dialog;
    },
  );
}
