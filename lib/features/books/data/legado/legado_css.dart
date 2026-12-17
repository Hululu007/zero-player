import 'package:html/dom.dart' as dom;

import '../book_chapter_pages.dart';
import 'legado_jsoup.dart';
import 'legado_jsoup_text.dart';
import 'legado_rule_tokens.dart';

/// Download discovery only accepts a static link selector. Never retain
/// scripts, request templates or expressions as part of this optional rule.
bool isStaticBookDownloadRule(String rule) =>
    rule.length <= 512 &&
    rule.endsWith('@href') &&
    !rule.contains('##') &&
    !rule.toLowerCase().contains('addbookcase') &&
    RegExp(r'^[\w\u3400-\u9fff .#@\[\]=!+>-]+$').hasMatch(rule);

String? staticBookDownloadHref(dom.Document document, String rule) {
  if (!isStaticBookDownloadRule(rule)) return null;
  return selectLegadoCss(document, rule, list: false)
      .whereType<String>()
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toSet()
      .singleOrNull;
}

Iterable<Object?> selectLegadoCss(
  dom.Node node,
  String rule, {
  required bool list,
  int limit = 5000,
  bool groupFields = true,
}) {
  if (!list && rule.endsWith('::text')) {
    rule = '${rule.substring(0, rule.length - 6)}@text';
  }
  final steps = splitLegadoRule(rule, '@');
  if (steps.length > 12) throw const FormatException('Legado 选择器层数超过限制');
  final suffix = steps.last;
  final field =
      !list &&
          _isExtraction(suffix) &&
          (steps.length > 1 ||
              _directFields.contains(suffix) ||
              node.attributes.containsKey(suffix))
      ? steps.removeLast()
      : '';
  Iterable<dom.Node> result = [node];
  for (final step in steps.where((step) => step.isNotEmpty)) {
    result = result.expand((parent) => _step(parent, step, limit)).take(limit);
  }
  if (field.isEmpty) return result;
  if (!groupFields) return result.map((node) => _extract(node, field));
  return _strings(result, field);
}

// AnalyzeByJSoup.getResultLast returns one markup string for an Elements
// collection. Attribute lists omit blanks and duplicates, text lists don't
// discard a repeated paragraph.
Iterable<String> _strings(Iterable<dom.Node> nodes, String field) sync* {
  final name = field.toLowerCase();
  if (name == 'html' || name == 'all') {
    final joined = StringBuffer();
    for (final node in BookChapterPages.checkedNodes(nodes)) {
      final html = _extract(name == 'html' ? _withoutData(node) : node, field);
      if (html.isEmpty) continue;
      if (joined.isNotEmpty) joined.writeln();
      if (joined.length + html.length > BookChapterPages.maxBytes) {
        throw const BookChapterPageException(BookChapterPages.tooLarge);
      }
      joined.write(html);
    }
    if (joined.isNotEmpty) yield joined.toString();
    return;
  }
  final text = name == 'text' || name == 'textnodes' || name == 'owntext';
  final seen = <String>{};
  for (final node in BookChapterPages.checkedNodes(nodes)) {
    final value = _extract(node, field);
    if (text ? value.isNotEmpty : value.trim().isNotEmpty && seen.add(value)) {
      yield value;
    }
  }
}

// Jsoup removes nested script/style before returning the selected outer
// markup. Never edit the caller's tree: another field can request @all.
dom.Node _withoutData(dom.Node node) {
  List<dom.Element> data(dom.Node root) => switch (root) {
    dom.Element element => element.querySelectorAll('script,style'),
    dom.Document doc => doc.querySelectorAll('script,style'),
    _ => const [],
  };
  if (data(node).isEmpty) return node;
  final copy = node.clone(true);
  for (final e in data(copy)) {
    e.remove();
  }
  return copy;
}

bool _isExtraction(String suffix) =>
    RegExp(r'^[A-Za-z_][\w:-]*$').hasMatch(suffix);

const _directFields = {
  'text',
  'textNodes',
  'ownText',
  'html',
  'all',
  'href',
  'src',
  'alt',
  'title',
  'content',
  'value',
  'onclick',
};

String _extract(dom.Node node, String field) {
  return switch (field.toLowerCase()) {
    'text' => legadoElementText(node),
    'owntext' => legadoElementText(node, own: true),
    'textnodes' => legadoTextNodes(node),
    'html' || 'all' => switch (node) {
      dom.Document doc => doc.outerHtml,
      dom.Element item => item.outerHtml,
      _ => node.text ?? '',
    },
    _ => node.attributes[field] ?? '',
  };
}

Iterable<dom.Element> _step(dom.Node node, String rule, int limit) {
  final indexed = RegExp(
    r'^(.*?)(?:\[([!\d,:.\- ]+)\]|([.!])(-?\d+(?:[:.]-?\d+)*))$',
  ).firstMatch(rule);
  final selector = (indexed?[1] ?? rule).replaceFirst(RegExp(r'\.$'), '');
  final classes =
      selector.startsWith('class.') &&
          RegExp(
            r'^[\w\u0080-\uffff:-]+(?:\s+[\w\u0080-\uffff:-]+)*$',
          ).hasMatch(selector.substring(6))
      ? selector.substring(6).split(RegExp(r'\s+'))
      : null;
  final base = _css(selector);
  final nodes = selector.startsWith('text.')
      ? legadoCssQuery(node, '*').where(
          (item) => _extract(item, 'ownText').contains(selector.substring(5)),
        )
      : classes != null &&
            (selector.contains(':') ||
                classes.any((v) => RegExp(r'^\d').hasMatch(v)))
      ? legadoCssQuery(
          node,
          '*',
        ).where((e) => classes.every(e.classes.contains))
      : base == 'children' || base.isEmpty
      ? node.children
      : legadoCssQuery(node, base);
  if (indexed == null) return nodes.take(limit);
  final candidates = nodes.take(limit).toList();
  // Legacy .n:m and !n:m enumerate individual positions. Only the
  // bracket syntax uses colons for an inclusive range with an optional step.
  final indices = indexed[2] ?? indexed[4]!.replaceAll(':', ',');
  return _indexed(
    candidates,
    indices,
    exclude: indexed[3] == '!' || indices.startsWith('!'),
  );
}

String _css(String selector) {
  final value = selector.trim();
  if (value.startsWith('class.')) {
    final classes = value.substring(6).trim().split(RegExp(r'\s+'));
    return '.${classes.join('.')}';
  }
  return value
      .replaceFirst(RegExp(r'^id\.'), '#')
      .replaceFirst(RegExp(r'^tag\.'), '');
}

Iterable<T> _indexed<T>(
  List<T> rows,
  String expression, {
  required bool exclude,
}) {
  if (rows.isEmpty) return const [];
  final chosen = <int>{};
  int position(String value, int fallback) {
    final parsed = int.tryParse(value.trim()) ?? fallback;
    return parsed < 0 ? rows.length + parsed : parsed;
  }

  for (final range in expression.replaceFirst('!', '').split(RegExp(r'[,.]'))) {
    final bounds = range.split(':');
    if (bounds.length == 1) {
      final at = position(bounds.first, rows.length);
      if (at >= 0 && at < rows.length) chosen.add(at);
      continue;
    }
    final start = position(bounds.first, 0);
    final end = position(bounds[1], rows.length - 1);
    if ((start < 0 && end < 0) ||
        (start >= rows.length && end >= rows.length)) {
      continue;
    }
    final from = start.clamp(0, rows.length - 1);
    final to = end.clamp(0, rows.length - 1);
    final step = int.tryParse(bounds.length > 2 ? bounds[2] : '') ?? 1;
    final stride = step > 0
        ? step.clamp(1, rows.length)
        : step > -rows.length
        ? rows.length + step
        : 1;
    for (
      var at = from;
      from <= to ? at <= to : at >= to;
      at += from <= to ? stride : -stride
    ) {
      chosen.add(at);
    }
  }
  if (exclude) {
    return rows.indexed
        .where((row) => !chosen.contains(row.$1))
        .map((row) => row.$2);
  }
  return chosen.map((index) => rows[index]);
}
