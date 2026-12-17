import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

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

  // SourceHtmlParser enables Tag.SelfClose. An explicit Jsoup.parse in
  // JavaScript still uses the ordinary HTML parser.
  final _selfClosed = Expando<bool>();
  bool canCopyForScript(dom.Document doc) => _selfClosed[doc] != true;

  dom.Document parse(
    String input, {
    bool keepNavigation = false,
    bool chapterLinks = false,
    bool keepDataNodes = false,
  }) {
    dom.Document build(bool data) {
      final parser = input.contains('/>') ? _SourceParser(input) : null;
      final doc = sanitizeBookHtml(
        parser?.parse() ?? html.parse(input),
        keepNavigation: keepNavigation || chapterLinks,
        keepDataNodes: data,
        chapterLinks: chapterLinks,
      );
      if (parser?.closed == true) _selfClosed[doc] = true;
      return doc;
    }

    final doc = build(keepDataNodes);
    if (!keepDataNodes && _data.hasMatch(input)) {
      _pages[doc] = _MarkupPage(() => build(true));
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

// html5lib reports a trailing solidus only after the tokenizer has parsed
// a real non-void start tag. A slash in an unquoted URL, comment, script,
// or attribute value must never act as an end tag.
final class _SourceParser extends html.HtmlParser {
  _SourceParser(String super.input);
  bool closed = false;
  static final _name = RegExp(r'^[a-z][a-z0-9:_-]*$');
  final _closers = <String, void Function()>{};

  @override
  void parseError(
    span,
    String errorcode, [
    Map<String, Object?>? datavars = const {},
  ]) {
    if (errorcode == 'non-void-element-with-trailing-solidus') {
      final tag = datavars?['name'];
      if (tag is String &&
          _name.hasMatch(tag) &&
          tree.openElements.lastOrNull?.localName == tag) {
        final close = _closers[tag] ?? _closer(tag);
        close();
        closed = true;
        return;
      }
    }
    super.parseError(span, errorcode, datavars);
  }

  void Function() _closer(String tag) {
    // Feed a normal end tag back into the same tree builder, including
    // formatting, raw text and table modes. Token types stay in html.
    final end = html.HtmlParser('</$tag>').tokenizer..moveNext();
    final token = end.current;
    void close() {
      tokenizer.state = tokenizer.dataState;
      tokenizer.tokenQueue.addFirst(token);
    }

    if (_closers.length < 64) _closers[tag] = close;
    return close;
  }
}
