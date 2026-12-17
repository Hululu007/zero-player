import '../../domain/book.dart';
import '../book_chapter_pages.dart';
import 'legado_html.dart';
import 'legado_chapter_scripts.dart';

/// A short-lived return channel for contentBatch, never a general cache write.
/// The output is keyed by the original catalogue, even if JS mutates a row.
final class LegadoContentBatch {
  LegadoContentBatch(this.base, this.items) {
    if (items.isEmpty ||
        items.length > maxChapters ||
        items.map((item) => item.id).toSet().length != items.length) {
      throw const FormatException('批量章节数量或标识无效');
    }
    for (final item in items) {
      for (final url in {
        item.uri.toString(),
        if (item.request.isNotEmpty) item.request,
      }) {
        (_byUrl[url] ??= <String>{}).add(item.id);
      }
    }
  }
  static const maxChapters = 16;
  static const maxCharacters = 2 * 1024 * 1024;
  final Uri base;
  final List<BookChapter> items;
  final _byUrl = <String, Set<String>>{};
  final saved = <String, String>{};
  int _total = 0;

  List<Map<String, Object>> get rows => [
    for (final (i, item) in items.indexed)
      {
        ...legadoChapterData(item, item.index ?? i),
        'absoluteUrl': item.uri.toString(),
        'variables': item.chapterVariables,
      },
  ];

  String? _match(String identifier) {
    if (identifier.startsWith('row:')) {
      final i = int.tryParse(identifier.substring(4));
      return i != null && i >= 0 && i < items.length ? items[i].id : null;
    }
    if (!identifier.startsWith('url:')) return null;
    final raw = identifier.substring(4).trim();
    if (raw.isEmpty || raw.length > 65536 || int.tryParse(raw) != null) {
      return null;
    }
    try {
      final absolute = base.resolve(raw).toString();
      return <String>{...?_byUrl[raw], ...?_byUrl[absolute]}.singleOrNull;
    } on FormatException {
      return null;
    }
  }

  bool save(String identifier, Object? content) {
    if (content is! String || content.length > BookChapterPages.maxLength) {
      return false;
    }
    final id = _match(identifier);
    if (id == null) return false;
    final String body;
    try {
      body = legadoChapterText(content);
    } on BookChapterPageException {
      // The normalized paragraphs can exceed the cap even when the raw
      // input fits. Keep other members and fall back for this row only.
      return false;
    }
    if (body.isEmpty || body.length > BookChapterPages.maxLength) return false;
    final size = _total - (saved[id]?.length ?? 0) + body.length;
    if (size > maxCharacters) return false;
    _total = size;
    saved[id] = body;
    return true;
  }
}

String legadoBatchScript(String rule) {
  final raw = rule.trim();
  final js = RegExp(
    r'<js>(.*?)</js>|@js:(.*)$',
    dotAll: true,
    caseSensitive: false,
  );
  if (raw.isEmpty) throw const FormatException('缺少批量正文规则');
  if (!raw.toLowerCase().startsWith('<js>') &&
      !raw.toLowerCase().startsWith('@js:')) {
    return '$raw\n;true';
  }
  var offset = 0;
  final body = StringBuffer();
  for (final block in js.allMatches(raw)) {
    if (raw.substring(offset, block.start).trim().isNotEmpty) {
      throw const FormatException('批量正文规则只支持脚本');
    }
    body.writeln(block[1] ?? block[2]);
    body.writeln(';');
    offset = block.end;
  }
  if (offset != raw.length) throw const FormatException('批量正文脚本未闭合');
  return '${body}true';
}
