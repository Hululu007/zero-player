import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

import '../domain/reading_mark.dart';

const epubStartAttribute = 'data-zero-player-start';
const epubEndAttribute = 'data-zero-player-end';

/// Coordinates refer to normalized text from the sanitized spine document.
final class EpubSource {
  EpubSource(String markup) : this._(markup, annotate: true);

  static String canonicalText(String markup) =>
      EpubSource._(markup, annotate: false).text;

  static EpubSearchText searchText(String markup) =>
      EpubSource._(markup, annotate: false, buildSearch: true)._search!;

  EpubSource._(
    String markup, {
    required bool annotate,
    bool buildSearch = false,
  }) {
    final fragment = html.parseFragment(markup);
    final buffer = StringBuffer();
    final search = buildSearch ? _SearchTextBuilder() : null;

    void visit(dom.Node node, {bool searchable = true}) {
      if (node is dom.Text) {
        final parent = node.parentNode;
        if (parent == null) return;
        final text = node.text.replaceAll(_space, ' ');
        if (annotate && text.trim().isNotEmpty) {
          final span = dom.Element.tag('span')
            ..attributes[epubStartAttribute] = buffer.length.toString()
            ..attributes[epubEndAttribute] = (buffer.length + text.length)
                .toString()
            ..text = node.text;
          parent.insertBefore(span, node);
          node.remove();
        }
        if (searchable) search?.append(text, buffer.length);
        buffer.write(text);
        return;
      }
      if (node is! dom.Element) return;
      final start = buffer.length;
      final tag = node.localName;
      final visible = searchable && !_searchExcluded.contains(tag);
      final boundary = visible && _searchBlocks.contains(tag);
      if (boundary) search?.boundary(start);
      if (tag == 'img' || tag == 'br') {
        if (visible) {
          if (tag == 'br') {
            search?.append(' ', start);
          } else {
            search?.boundary(start);
          }
        }
        buffer.write('\uFFFC');
      }
      for (final child in node.nodes.toList()) {
        visit(child, searchable: visible);
      }
      if (boundary) search?.boundary(buffer.length);
      if (!annotate) return;
      node.attributes[epubStartAttribute] = start.toString();
      node.attributes[epubEndAttribute] = buffer.length.toString();
      final id = node.id.isNotEmpty ? node.id : node.attributes['name'];
      if (id != null) destinations.putIfAbsent(id, () => start);
    }

    for (final node in fragment.nodes.toList()) {
      visit(node);
    }
    text = buffer.toString();
    _search = search?.finish();
    htmlContent = annotate ? fragment.outerHtml : '';
  }

  static final _space = RegExp(r'\s+');
  static const _searchExcluded = {'rt', 'rp', 'script', 'style'};
  static const _searchBlocks = {
    'address',
    'article',
    'aside',
    'blockquote',
    'caption',
    'dd',
    'div',
    'dl',
    'dt',
    'figcaption',
    'figure',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'hr',
    'li',
    'ol',
    'p',
    'pre',
    'section',
    'table',
    'td',
    'th',
    'tr',
    'ul',
  };
  late final EpubSearchText? _search;
  late final String text;
  late final String htmlContent;
  final destinations = <String, int>{};

  List<int>? renderedOffsets(int start, String rendered) {
    if (start + rendered.length <= text.length &&
        text.startsWith(rendered, start)) {
      return null;
    }
    final offsets = <int>[start];
    var source = start;
    var i = 0;
    for (final whitespace in _space.allMatches(rendered)) {
      while (i < whitespace.start && source < text.length) {
        if (rendered.codeUnitAt(i++) != text.codeUnitAt(source++)) return null;
        offsets.add(source);
      }
      if (source >= text.length) return null;
      final code = text.codeUnitAt(source);
      if (code != 32 && code != 0xfffc) return null;
      var next = source + 1;
      while (next < text.length &&
          (text.codeUnitAt(next) == 32 || text.codeUnitAt(next) == 0xfffc)) {
        next++;
      }
      while (i < whitespace.end) {
        i++;
        offsets.add(i == whitespace.end ? next : source);
      }
      source = next;
    }
    while (i < rendered.length && source < text.length) {
      if (rendered.codeUnitAt(i++) != text.codeUnitAt(source++)) return null;
      offsets.add(source);
    }
    return i == rendered.length ? offsets : null;
  }

  int? textStart(dom.Element element, String rendered) {
    final start = epubElementStart(element);
    final end = int.tryParse(element.attributes[epubEndAttribute] ?? '');
    if (start == null || end == null || end <= start || end > text.length) {
      return null;
    }
    final visible = rendered.replaceAll(_space, ' ').trim();
    if (visible.isEmpty) return null;
    final first = text
        .substring(start, end)
        .replaceAll('\uFFFC', ' ')
        .indexOf(visible);
    return first == -1
        ? start
        : (start + first - (rendered.length - rendered.trimLeft().length))
              .clamp(start, end);
  }
}

int? epubElementStart(dom.Element? element) =>
    int.tryParse(element?.attributes[epubStartAttribute] ?? '');

/// Search ignores ruby annotations, joins line breaks with spaces and stops
/// at block boundaries. The source offsets still use the original index.
final class EpubSearchText {
  const EpubSearchText(this.text, this._runs);

  final String text;
  final List<({int start, int delta})> _runs;

  ReadingRange sourceRange(int start, int end) =>
      (start: _sourceOffset(start), end: _sourceOffset(end - 1) + 1);

  List<ReadingRange> sourceParts(int start, int end) {
    final parts = <ReadingRange>[];
    var from = start;
    for (var i = _runFor(start) + 1; i < _runs.length; i++) {
      final boundary = _runs[i].start;
      if (boundary >= end) break;
      parts.add(sourceRange(from, boundary));
      from = boundary;
    }
    parts.add(sourceRange(from, end));
    return parts;
  }

  int _sourceOffset(int offset) => offset + _runs[_runFor(offset)].delta;

  int _runFor(int offset) {
    var low = 0, high = _runs.length;
    while (low + 1 < high) {
      final mid = (low + high) ~/ 2;
      if (_runs[mid].start <= offset) {
        low = mid;
      } else {
        high = mid;
      }
    }
    return low;
  }
}

final class _SearchTextBuilder {
  final _text = StringBuffer();
  final _runs = <({int start, int delta})>[];
  int? _space, _boundary;

  void boundary(int offset) {
    if (_text.isNotEmpty) _boundary ??= offset;
    _space = null;
  }

  void append(String text, int start) {
    for (var i = 0; i < text.length; i++) {
      final code = text.codeUnitAt(i);
      if (code == 32) {
        if (_text.isNotEmpty) _space ??= start + i;
        continue;
      }
      if (_boundary case final boundary?) {
        _write(0, boundary);
      } else if (_space case final space?) {
        _write(32, space);
      }
      _boundary = _space = null;
      _write(code, start + i);
    }
  }

  void _write(int code, int offset) {
    final delta = offset - _text.length;
    if (_runs.lastOrNull?.delta != delta) {
      _runs.add((start: _text.length, delta: delta));
    }
    _text.writeCharCode(code);
  }

  EpubSearchText finish() => EpubSearchText(_text.toString(), _runs);
}
