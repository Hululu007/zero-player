import 'package:html/dom.dart' as dom;

import '../book_chapter_pages.dart';

// Jsoup's text() is a label, not a serialization of the DOM or the final
// reader layout. Inline elements can divide a word without adding a space.
const _block = {
  'html',
  'head',
  'body',
  'frameset',
  'title',
  'base',
  'link',
  'meta',
  'style',
  'script',
  'noscript',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'p',
  'pre',
  'blockquote',
  'ul',
  'ol',
  'li',
  'dl',
  'dt',
  'dd',
  'address',
  'hr',
  'form',
  'fieldset',
  'table',
  'thead',
  'tbody',
  'tfoot',
  'tr',
  'th',
  'td',
  'caption',
  'col',
  'colgroup',
  'div',
  'main',
  'section',
  'nav',
  'aside',
  'hgroup',
  'header',
  'footer',
  'article',
  'figure',
  'figcaption',
  'details',
  'menu',
  'center',
  'dialog',
  'search',
};
// Breaks and a few legacy elements also start a line in outerHtml.
bool legadoMarkupBlock(String? tag) =>
    tag != 'base' &&
    (_block.contains(tag) ||
        const {
          'br',
          'frame',
          'noframes',
          'template',
          'plaintext',
          'dir',
          'applet',
          'marquee',
          'listing',
        }.contains(tag));

const _preserve = {'pre', 'textarea', 'plaintext', 'title'};
final _invisible = RegExp(r'[\u00ad\u200b]');
final _space = RegExp(r'[\x09\x0a\x0c\x0d \u00a0]+');
String legadoTrimText(String text) {
  var start = 0;
  var end = text.length;
  while (start < end && text.codeUnitAt(start) <= 32) {
    start++;
  }
  while (end > start && text.codeUnitAt(end - 1) <= 32) {
    end--;
  }
  return text.substring(start, end);
}

String _normalize(String text) =>
    text.replaceAll(_invisible, '').replaceAll(_space, ' ');

// The textNodes rule normalizes each direct TextNode independently. Nested
// emphasis and links do not contribute text and do not become blank lines.
String legadoTextNodes(dom.Node node) => node.nodes
    .whereType<dom.Text>()
    .map((part) => legadoTrimText(_normalize(part.data)))
    .where((line) => line.isNotEmpty)
    .join('\n');

String legadoElementText(
  dom.Node node, {
  bool own = false,
  bool whole = false,
}) {
  if (node is dom.Text) return whole ? node.data : _normalize(node.data);
  // Most chapter labels are a single text node with no whitespace to
  // normalize. They are also tested repeatedly by :matches and :not.
  if (node is dom.Element &&
      node.localName != 'script' &&
      node.localName != 'style' &&
      node.localName != 'br' &&
      node.nodes.length == 1 &&
      node.nodes.first is dom.Text) {
    final text = (node.nodes.first as dom.Text).data;
    if (text.length > BookChapterPages.maxBytes) {
      throw const BookChapterPageException(BookChapterPages.tooLarge);
    }
    if (whole) return text;
    if (!_space.hasMatch(text) && !_invisible.hasMatch(text)) {
      return legadoTrimText(text);
    }
  }
  final output = StringBuffer();
  var space = true;
  void gap() {
    if (!space) {
      output.write(' ');
      space = true;
    }
  }

  void append(dom.Node current, int depth, bool preserve) {
    if (depth > 80 || output.length > BookChapterPages.maxBytes) {
      throw const BookChapterPageException(BookChapterPages.tooLarge);
    }
    if (current is dom.Text) {
      if (current.data.isEmpty) return;
      var text = current.data;
      if (!whole && !preserve) {
        text = _normalize(text);
        if (space && text.startsWith(' ')) text = text.substring(1);
      }
      if (text.isEmpty) return;
      output.write(text);
      space = text.endsWith(' ');
      return;
    }
    final tag = current is dom.Element ? current.localName : null;
    if (tag == 'br') {
      if (whole) {
        output.write('\n');
      } else {
        gap();
      }
      return;
    }
    if (own && depth != 0) return;
    final block = !whole && (_block.contains(tag) || tag == 'textarea');
    if (block) gap();
    if (tag != 'script' && tag != 'style') {
      final keep = preserve || _preserve.contains(tag);
      for (final child in current.nodes) {
        append(child, depth + 1, keep);
      }
    }
    if (block && depth != 0) gap();
  }

  var preserve = false;
  var parent = node.parent;
  for (var i = 0; i < 5 && parent != null; i++) {
    if (_preserve.contains(parent.localName)) {
      preserve = true;
      break;
    }
    parent = parent.parent;
  }
  append(node, 0, preserve);
  if (output.length > BookChapterPages.maxBytes) {
    throw const BookChapterPageException(BookChapterPages.tooLarge);
  }
  final text = output.toString();
  return whole ? text : legadoTrimText(text);
}
