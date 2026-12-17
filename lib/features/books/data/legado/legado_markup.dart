import 'package:html/dom.dart' as dom;

import '../book_html.dart';

/// The ordinary document is always sanitized. A text source may explicitly
/// request inert HTML data with @all or select a script/style tag itself.
/// Keep that view local to markup extraction, never to navigation or display.
final class LegadoMarkup {
  final _pages = Expando<_MarkupPage>();
  static final _data = RegExp(
    r'<(?:style|script)(?=[\s/>])',
    caseSensitive: false,
  );
  static final _field = RegExp(r'(?:^|@)(all|html)$', caseSensitive: false);
  static final _tag = RegExp(r'\b(?:style|script)\b', caseSensitive: false);

  static bool readsData(String rule) {
    final match = _field.firstMatch(rule);
    return match != null &&
        (match[1]!.toLowerCase() == 'all' || _tag.hasMatch(rule));
  }

  dom.Document parse(
    String input, {
    bool keepNavigation = false,
    bool chapterLinks = false,
  }) {
    final doc = chapterLinks
        ? chapterNavigation(input)
        : parseBookHtml(input, keepNavigation: keepNavigation);
    if (_data.hasMatch(input)) {
      _pages[doc] = _MarkupPage(
        () => chapterLinks
            ? chapterNavigation(input, keepDataNodes: true)
            : parseBookHtml(
                input,
                keepNavigation: keepNavigation,
                keepDataNodes: true,
              ),
      );
    }
    return doc;
  }

  static final _startTag = RegExp(r'^\s*<([a-zA-Z][^\s/>]*)');

  // Some list scripts return a single serialized element per row instead
  // of a Jsoup handle. A bare attribute still refers to that element. Keep
  // the original string for JS, regexes and templates. Never guess which
  // link to use for a document, mixed content or a group of sibling rows.
  static dom.Node attributeScope(dom.Document doc, String raw, String rule) {
    final body = doc.body;
    final item = body?.children.singleOrNull;
    if (item == null ||
        !item.attributes.containsKey(rule) ||
        _startTag.firstMatch(raw)?[1]?.toLowerCase() != item.localName ||
        body!.nodes.whereType<dom.Text>().any(
          (t) => t.data.trim().isNotEmpty,
        )) {
      return doc;
    }
    return item;
  }

  dom.Node scope(dom.Node item) {
    var root = item;
    while (root.parentNode != null) {
      root = root.parentNode!;
    }
    if (root is! dom.Document) return item;
    return _pages[root]?.scope(root, item) ?? item;
  }
}

final class _MarkupPage {
  _MarkupPage(this._parse);
  final dom.Document Function() _parse;
  late final dom.Document _raw = _parse();
  Map<dom.Element, dom.Element>? _rows;

  dom.Node scope(dom.Document clean, dom.Node row) {
    if (identical(row, clean)) return _raw;
    if (row is! dom.Element) return row;
    // Different rows can have identical visible markup. Pair elements by
    // tree order, omitting only the two kinds removed from the clean copy.
    final rows = _rows ??= _index(clean);
    return rows[row] ?? row;
  }

  Map<dom.Element, dom.Element> _index(dom.Document clean) {
    final matches = Map<dom.Element, dom.Element>.identity();
    final raw = _raw
        .querySelectorAll('*')
        .where((e) => e.localName != 'style' && e.localName != 'script')
        .iterator;
    for (final element in clean.querySelectorAll('*')) {
      if (!raw.moveNext() || raw.current.localName != element.localName) {
        return const {};
      }
      matches[element] = raw.current;
    }
    return raw.moveNext() ? const {} : matches;
  }
}
