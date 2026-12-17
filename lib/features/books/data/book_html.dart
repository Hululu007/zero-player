import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

import 'book_chapter_pages.dart';

dom.Document parseBookHtml(
  String input, {
  bool keepNavigation = false,
  bool keepDataNodes = false,
}) => sanitizeBookHtml(
  html.parse(input),
  keepNavigation: keepNavigation,
  keepDataNodes: keepDataNodes,
);

dom.Document sanitizeBookHtml(
  dom.Document document, {
  bool keepNavigation = false,
  bool keepDataNodes = false,
  bool chapterLinks = false,
}) {
  final dataNodes = keepDataNodes ? '' : 'script, style, ';
  for (final node in document.querySelectorAll(
    '${dataNodes}iframe, object, embed, template, noscript, svg, '
    '[hidden], [aria-hidden="true"]${keepNavigation ? '' : ', form, nav'}',
  )) {
    node.remove();
  }
  if (chapterLinks) _filterChapterLinks(document, keepDataNodes);
  return document;
}

final _chapterLabel = RegExp(
  r'^(?:[上下前后後]一?[章節节]|(?:next|previous|prev)\s+chapter\b)',
  caseSensitive: false,
);

final _leadingArrows = RegExp(r'^[»›→>《〈\s]+');

/// Some sites reuse the "next page" button for the next chapter on the
/// last page. Keep element positions intact for indexed source selectors.
dom.Document chapterNavigation(String input, {bool keepDataNodes = false}) =>
    sanitizeBookHtml(
      html.parse(input),
      keepNavigation: true,
      keepDataNodes: keepDataNodes,
      chapterLinks: true,
    );

void _filterChapterLinks(dom.Document document, bool keepDataNodes) {
  for (final link in document.querySelectorAll('a[href]')) {
    var visible = link;
    if (keepDataNodes && link.querySelector('script,style') != null) {
      visible = link.clone(true);
      for (final node in visible.querySelectorAll('script,style')) {
        node.remove();
      }
    }
    final label = visible.text.trim().replaceFirst(_leadingArrows, '');
    if (_chapterLabel.hasMatch(label)) link.attributes.remove('href');
  }
}

String plainBookText(
  dom.Node node, {
  int? limit,
  bool own = false,
  String Function(dom.Element)? image,
  String Function(String)? textFilter,
  Set<String> extraBlocks = const {},
}) {
  final buffer = StringBuffer();
  void append(dom.Node current, int depth) {
    if (depth > 80 && limit == null) {
      throw const BookChapterPageException(BookChapterPages.tooLarge);
    }
    if (depth > 80 || (limit != null && buffer.length >= limit)) return;
    if (current is dom.Text) {
      final value = textFilter?.call(current.data) ?? current.data;
      if (limit == null) {
        if (buffer.length + value.length > BookChapterPages.maxBytes) {
          throw const BookChapterPageException(BookChapterPages.tooLarge);
        }
        buffer.write(value);
      } else {
        buffer.write(
          value.substring(0, value.length.clamp(0, limit - buffer.length)),
        );
      }
      return;
    }
    if (image != null && current is dom.Element && current.localName == 'img') {
      buffer.write(image(current));
      return;
    }
    final block =
        current is dom.Element &&
        (extraBlocks.contains(current.localName) ||
            const {
              'p',
              'div',
              'section',
              'article',
              'li',
              'blockquote',
              'br',
              'h1',
              'h2',
              'h3',
              'pre',
            }.contains(current.localName));
    if (block && buffer.isNotEmpty) buffer.write('\n');
    for (final child in current.nodes) {
      append(child, depth + 1);
    }
    if (block && buffer.isNotEmpty) buffer.write('\n');
  }

  if (own) {
    for (final child in node.nodes) {
      if (child is dom.Text ||
          (child is dom.Element && child.localName == 'br')) {
        append(child, 0);
      }
    }
  } else {
    append(node, 0);
  }
  final text = buffer
      .toString()
      .replaceAll('\r', '')
      .replaceAll(
        RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f\u202a-\u202e\u2066-\u2069]'),
        '',
      )
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .join('\n\n');
  if (limit == null && text.length > BookChapterPages.maxLength) {
    throw const BookChapterPageException(BookChapterPages.tooLarge);
  }
  return text;
}

Iterable<dom.Element> bookElements(
  dom.Node node,
  String rule, {
  int? limit = 5000,
}) {
  for (final alternative in rule.split('||')) {
    final elements = <dom.Element>{
      for (final selector in alternative.split('&&'))
        ..._select(node, selector, limit: limit).whereType<dom.Element>(),
    };
    if (elements.isNotEmpty) return elements;
  }
  return const [];
}

/// Static selectors with Legado's fallback and combined results.
String bookField(dom.Node node, String rule, {bool long = false}) {
  if (rule.isEmpty) return '';
  for (final alternative in rule.split('||')) {
    final values = [
      for (final part in alternative.split('&&'))
        _field(node, part.trim(), long: long),
    ].where((value) => value.isNotEmpty);
    if (values.isNotEmpty) return values.join(long ? '\n\n' : '\n');
  }
  return '';
}

/// Unlike ordinary metadata fields, an index can give every remaining page.
List<String> bookChapterLinks(dom.Node node, String rule) {
  if (rule.isEmpty) return const [];
  Iterable<String> values(String part) sync* {
    final (selector, field) = _bookFieldRule(part);
    if (field == 'next') {
      yield _field(node, part, long: false);
      return;
    }
    for (final match in _select(node, selector, limit: null)) {
      yield _value(match, field, false);
    }
  }

  for (final alternative in rule.split('||')) {
    final links = BookChapterPages.checkedLinks(
      alternative.split('&&').expand((part) => values(part.trim())),
    );
    if (links.isNotEmpty) return links;
  }
  return const [];
}

Iterable<dom.Node> _select(dom.Node node, String rule, {int? limit = 5000}) {
  if (rule.isEmpty) return [node];
  final steps = rule.split('@');
  if (steps.length > 8) throw const FormatException('选择器层数超过限制');
  Iterable<dom.Node> selected = [node];
  for (final selector in steps) {
    final matches = selected.expand((parent) => _selectStep(parent, selector));
    selected = limit == null
        ? BookChapterPages.checkedNodes(matches)
        : matches.take(limit);
  }
  return selected;
}

Iterable<dom.Element> _selectStep(dom.Node node, String rule) {
  final index = RegExp(r':eq\((-?\d+)\)$').firstMatch(rule);
  final selector = index == null ? rule : rule.substring(0, index.start);
  final contains = RegExp(r':contains\(([^()]+)\)$').firstMatch(selector);
  final css = contains == null
      ? selector
      : selector.substring(0, contains.start);
  if (css.isEmpty) return const [];
  final elements = switch (node) {
    dom.Document doc => doc.querySelectorAll(css),
    dom.Element element => element.querySelectorAll(css),
    _ => const <dom.Element>[],
  };
  final filtered = contains == null
      ? elements
      : elements
            .where((element) => element.text.contains(contains[1]!))
            .toList();
  if (index == null) return filtered;
  final offset = int.tryParse(index[1]!);
  if (offset == null) return const [];
  final position = offset < 0 ? filtered.length + offset : offset;
  return position >= 0 && position < filtered.length
      ? [filtered[position]]
      : const [];
}

String bookImageSelector(String rule) => rule
    .split('||')
    .map(
      (alternative) => alternative
          .split('&&')
          .map(
            (part) => _bookFieldRule(
              part
                  .trim()
                  .replaceFirst(RegExp(r'^@css:'), '')
                  .replaceFirst(RegExp(r'@html$'), ''),
            ).$1,
          )
          .join('&&'),
    )
    .join('||');

(String, String) _bookFieldRule(String rule) {
  const operations = {
    'text',
    'ownText',
    'href',
    'src',
    'alt',
    'title',
    'value',
    'content',
    'filename',
    'next',
  };
  final separator = rule.lastIndexOf('@');
  final suffix = separator == -1 ? '' : rule.substring(separator + 1);
  final explicit = operations.contains(suffix);
  final selector = explicit ? rule.substring(0, separator) : rule;
  return (selector, explicit ? suffix : 'text');
}

String _field(dom.Node node, String rule, {required bool long}) {
  final (selector, field) = _bookFieldRule(rule);
  if (field == 'next') {
    return bookElements(node, 'a[href]')
            .take(5000)
            .where((a) => RegExp(r'^\s*下一页\s*[>»›]?\s*$').hasMatch(a.text))
            .firstOrNull
            ?.attributes['href'] ??
        '';
  }
  final selected = _select(node, selector, limit: long ? null : 5000);
  if (!long) {
    return selected
            .map((item) => _value(item, field, false))
            .where((value) => value.isNotEmpty)
            .firstOrNull ??
        '';
  }
  final pages = BookChapterPages();
  for (final item in selected) {
    final value = _value(item, field, true);
    if (value.isNotEmpty) pages.append(value);
  }
  return pages.text;
}

String _value(dom.Node node, String field, bool long) {
  return switch (field) {
    'text' => long ? plainBookText(node) : (node.text ?? '').trim(),
    'ownText' =>
      long
          ? plainBookText(node, own: true)
          : node.nodes
                .whereType<dom.Text>()
                .map((text) => text.data.trim())
                .where((value) => value.isNotEmpty)
                .join(' '),
    'filename' =>
      Uri.tryParse(node.attributes['href'] ?? '')?.pathSegments.lastOrNull ??
          '',
    _ => node.attributes[field] ?? '',
  };
}
