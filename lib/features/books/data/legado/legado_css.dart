import 'package:html/dom.dart' as dom;

import '../book_chapter_pages.dart';
import 'legado_jsoup.dart';
import 'legado_jsoup_markup.dart';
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
  LegadoPageLinks? pageLinks,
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
    result = result
        .expand((parent) => _step(parent, step, limit, groupFields))
        .take(limit);
  }
  if (field.isEmpty) return result;
  if (!groupFields) return result.map((node) => _extract(node, field));
  final values = _strings(result, field, pageLinks);
  if (pageLinks != null &&
      field == 'href' &&
      steps.length == 1 &&
      steps.single.startsWith('text.')) {
    return pageLinks.withWrappedLabel(node, steps.single.substring(5), values);
  }
  return values;
}

// AnalyzeByJSoup.getResultLast returns one markup string for an Elements
// collection. Attribute lists omit blanks and duplicates, text lists don't
// discard a repeated paragraph.
Iterable<String> _strings(
  Iterable<dom.Node> nodes,
  String field,
  LegadoPageLinks? pageLinks,
) sync* {
  final name = field.toLowerCase();
  if (name == 'html' || name == 'all') {
    final joined = legadoOuterHtml(nodes, includeData: name == 'all');
    if (joined.isNotEmpty) yield joined;
    return;
  }
  final text = name == 'text' || name == 'textnodes' || name == 'owntext';
  final seen = <String>{};
  for (final node in BookChapterPages.checkedNodes(nodes)) {
    final value = _extract(node, field);
    if (pageLinks != null && pageLinks.skip(node, name, value)) continue;
    if (text ? value.isNotEmpty : value.trim().isNotEmpty && seen.add(value)) {
      yield value;
    }
  }
}

// Ignore inert pagination controls after indexing but before attribute
// deduplication and || fallback. Do not rewrite the DOM or chapter targets.
final class LegadoPageLinks {
  LegadoPageLinks._(this._base, this._toc);

  static LegadoPageLinks? forRule(
    String rule,
    Uri base, {
    required bool chapterPage,
  }) {
    // Scripts, replacements and templates may use placeholders as data.
    if (rule.isEmpty ||
        rule.contains('##') ||
        rule.contains('{') ||
        legadoFieldMarker.hasMatch(rule)) {
      return null;
    }
    return LegadoPageLinks._(
      base,
      !chapterPage && rule.contains('||') ? base : null,
    );
  }

  final Uri _base;
  final Uri? _toc;

  static const _labels = {'下一页', '下页', '后一页', '下一頁', '下頁', '後一頁', 'next page'};
  static final _template = RegExp(
    r'[<>{}\\\x00-\x1f]|@js:',
    caseSensitive: false,
  );
  static final _arrows = RegExp(r'^[»›→>\s]+|[»›→>\s]+$');

  // Keep ordinary ownText selection, including its order and fallback
  // behavior. A static next-page label may span several inline elements.
  // Only accept a single unambiguous link in the filtered navigation DOM.
  Iterable<String> withWrappedLabel(
    dom.Node root,
    String label,
    Iterable<String> direct,
  ) sync* {
    var found = false;
    for (final value in direct) {
      found = true;
      yield value;
    }
    label = label.toLowerCase();
    if (found || (label != '下一' && !_labels.contains(label))) return;
    String? address;
    for (final link in legadoCssQuery(root, 'a')) {
      final raw = link.attributes['href']?.trim() ?? '';
      if (link.children.isEmpty ||
          raw.isEmpty ||
          raw.length > 4096 ||
          raw.startsWith('#') ||
          _template.hasMatch(raw) ||
          link.attributes.containsKey('onclick') ||
          link.attributes.containsKey('download') ||
          link.attributes.containsKey('disabled') ||
          link.attributes['aria-disabled'] == 'true') {
        continue;
      }
      final visible = legadoElementText(link).toLowerCase();
      final text = visible.replaceAll(_arrows, '');
      if (!_labels.contains(text) || !text.startsWith(label)) continue;
      final uri = Uri.tryParse(raw);
      if (uri == null ||
          uri.userInfo.isNotEmpty ||
          uri.hasAuthority && uri.host.isEmpty ||
          uri.hasScheme && uri.scheme != _base.scheme) {
        continue;
      }
      final resolved = _base.resolveUri(uri);
      if (resolved.host.isEmpty || resolved.origin != _base.origin) continue;
      if (address != null && _base.resolve(address) != resolved) {
        throw const FormatException('“下一页”指向多个地址，无法确定翻页顺序');
      }
      address ??= raw;
    }
    if (address != null) yield address;
  }

  static final _inert = RegExp(
    r'^javascript:\s*(?:;|void\s*\(\s*0\s*\)\s*;?)$',
    caseSensitive: false,
  );

  bool skip(dom.Node node, String field, String raw) {
    if (node is! dom.Element) return false;
    final option = field == 'value' && node.localName == 'option';
    if (!option && (field != 'href' || node.localName != 'a')) return false;
    final value = raw.trim();
    if (value == '#' || _inert.hasMatch(value)) {
      // A click handler may require dynamic loading. Keep the original
      // failure rather than marking an incomplete chapter as downloaded.
      return (node.attributes['onclick'] ?? '').trim().isEmpty;
    }
    // A one-item dropdown for the current catalog page must not hide a
    // real next link. Chapter URLs still go through the loop detector.
    final toc = _toc;
    if (!option || toc == null || value.isEmpty) return false;
    final target = Uri.tryParse(value);
    return target != null && toc.resolveUri(target) == toc;
  }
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

Iterable<dom.Element> _step(
  dom.Node node,
  String rule,
  int limit,
  bool ignoreCase,
) {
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
  String normalize(String text) => ignoreCase ? text.toLowerCase() : text;
  final needle = selector.startsWith('text.')
      ? normalize(selector.substring(5))
      : null;
  final nodes = needle != null
      ? legadoCssQuery(
          node,
          '*',
        ).where((item) => normalize(_extract(item, 'ownText')).contains(needle))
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
