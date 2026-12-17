import 'package:html/dom.dart' as dom;

import '../book_chapter_pages.dart';
import 'legado_jsoup_text.dart';

/// Legado runs ## regexes on Elements.outerHtml(), including its line breaks.
/// Serialize selected roots independently, without rewriting the live DOM.
String legadoOuterHtml(Iterable<dom.Node> roots, {required bool includeData}) {
  final writer = _MarkupWriter(includeData);
  for (final node in BookChapterPages.checkedNodes(roots)) {
    if (writer.output.isNotEmpty) writer.append('\n');
    writer.node(node, 0, false);
  }
  return writer.output.toString();
}

// Element.html() renders its children starting at depth zero and trims
// only the outer ASCII whitespace. Preserve spacing inside preformatted text.
String legadoInnerHtml(dom.Element element) {
  final writer = _MarkupWriter(true);
  writer._children(element, -1, _preserve.contains(element.localName));
  return legadoTrimText(writer.output.toString());
}

const _inlineContent = {
  'title',
  'p',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'pre',
  'address',
  'li',
  'th',
  'td',
  'script',
  'style',
};
const _void = {
  'meta',
  'link',
  'base',
  'frame',
  'img',
  'br',
  'wbr',
  'embed',
  'hr',
  'input',
  'keygen',
  'col',
  'command',
  'device',
  'area',
  'basefont',
  'bgsound',
  'menuitem',
  'param',
  'source',
  'track',
};
const _preserve = {'pre', 'plaintext', 'title', 'textarea', 'script', 'style'};
const _data = {'script', 'style'};
const _boolean = {
  'allowfullscreen',
  'async',
  'autofocus',
  'autoplay',
  'checked',
  'compact',
  'controls',
  'declare',
  'default',
  'defer',
  'disabled',
  'formnovalidate',
  'hidden',
  'inert',
  'ismap',
  'itemscope',
  'loop',
  'multiple',
  'muted',
  'nohref',
  'nomodule',
  'noresize',
  'noshade',
  'novalidate',
  'nowrap',
  'open',
  'playsinline',
  'readonly',
  'required',
  'reversed',
  'selected',
};
final _spaces = RegExp(r'[\x09\x0a\x0c\x0d ]+');
final _nonSpace = RegExp(r'[^\x09\x0a\x0c\x0d ]');
final _special = RegExp('[&<>\u00a0"]');

bool _block(dom.Node? node) =>
    node is dom.Document ||
    node is dom.Element && legadoMarkupBlock(node.localName);

final class _MarkupWriter {
  _MarkupWriter(this.includeData);

  final bool includeData;
  final output = StringBuffer();

  void append(String value) {
    if (output.length + value.length > BookChapterPages.maxBytes) {
      throw const BookChapterPageException(BookChapterPages.tooLarge);
    }
    output.write(value);
  }

  void _escaped(String value, {bool attribute = false}) {
    var start = 0;
    for (final match in _special.allMatches(value)) {
      if (match[0] == '"' && !attribute) continue;
      if (start < match.start) append(value.substring(start, match.start));
      append(switch (match[0]) {
        '&' => '&amp;',
        '<' => '&lt;',
        '>' => '&gt;',
        '"' => '&quot;',
        _ => '&nbsp;',
      });
      start = match.end;
    }
    if (start < value.length) append(value.substring(start));
  }

  void _indent(int depth) {
    if (output.isNotEmpty) append('\n${' ' * depth.clamp(0, 30)}');
  }

  void node(dom.Node current, int depth, bool preserve) {
    if (depth > 256) {
      throw const BookChapterPageException(BookChapterPages.tooLarge);
    }
    if (current is dom.Document) {
      _children(current, -1, false);
    } else if (current is dom.Element) {
      final tag = current.localName!;
      append('<$tag');
      current.attributes.forEach((key, value) {
        append(' $key');
        if (_boolean.contains(key) &&
            (value.isEmpty || value.toLowerCase() == key)) {
          return;
        }
        append('="');
        _escaped(value, attribute: true);
        append('"');
      });
      append('>');
      if (_void.contains(tag)) return;
      if (current.nodes.isNotEmpty) {
        _children(current, depth, preserve || _preserve.contains(tag));
      }
      append('</$tag>');
    } else if (current is dom.Comment) {
      append('<!--${current.data}-->');
    } else if (current is dom.DocumentType) {
      append('<!doctype ${current.name ?? 'html'}>');
    } else {
      _escaped(current.text ?? '');
    }
  }

  void _children(dom.Node parent, int depth, bool preserve) {
    final tag = parent is dom.Element ? parent.localName : null;
    final children = parent.nodes;
    // @html drops nested data even on a pre-parsed tree. A selected script
    // or style root itself is allowed, as is all inert data for @all.
    bool skip(dom.Node e) =>
        !includeData && e is dom.Element && _data.contains(e.localName);
    final block = _block(parent);
    final multiline =
        block &&
        !_inlineContent.contains(tag) &&
        !preserve &&
        children.where((e) => !skip(e)).take(5).any((e) => e is! dom.Text);

    var trimStart = true;
    dom.Node? significant;
    var closeOnOwnLine = false;
    var index = 0;
    while (index < children.length) {
      // For inner HTML Jsoup treats the first child as the serialization
      // root, so it cannot trim the next sibling's initial space.
      final root = depth < 0 && index == 0;
      final child = children[index++];
      if (skip(child)) continue;
      while (index < children.length && skip(children[index])) {
        index++;
      }
      final next = index < children.length ? children[index] : null;
      final blank = child is dom.Text && !_nonSpace.hasMatch(child.data);
      final newLine =
          !root &&
          !preserve &&
          !blank &&
          (_block(child) ||
              _block(significant) ||
              multiline && (significant == null || significant is dom.Comment));
      if (newLine && (block || child is! dom.Text)) {
        _indent(depth + 1);
        if (significant == null) closeOnOwnLine = true;
      }
      if (child is dom.Text) {
        if (_data.contains(tag)) {
          append(child.data);
        } else if (preserve) {
          _escaped(child.data);
        } else {
          var value = child.data.replaceAll(_spaces, ' ');
          if (block) {
            if (trimStart && value.startsWith(' ')) {
              value = value.substring(1);
            }
            final beforeBreak =
                blank &&
                next is! dom.Text &&
                (_block(significant) ||
                    multiline && significant is dom.Comment);
            if ((next == null || _block(next) || beforeBreak) &&
                value.endsWith(' ')) {
              value = value.substring(0, value.length - 1);
            }
          }
          _escaped(value);
        }
      } else {
        node(child, depth + 1, preserve);
      }
      trimStart =
          newLine &&
          (child is! dom.Element || _block(child)) &&
          child is! dom.Text;
      if (!blank) significant = child;
    }
    if (depth >= 0 && closeOnOwnLine) _indent(depth);
  }
}
