import 'package:html/dom.dart' as dom;

import '../book_html.dart';
import 'legado_entities.dart';

// Resolve scalar entities after all selector and replacement stages. URL
// options can include a form, JSON or executable source. Leave those bytes
// alone and never let a decoded character introduce request options.
final _options = RegExp(r',\s*\{(?!\{)');
String legadoScalar(String raw, {bool address = false}) {
  if (!raw.contains('&')) return raw;
  final split = address ? raw.indexOf(_options) : -1;
  final part = split < 0 ? raw : raw.substring(0, split);
  final value = unescapeLegadoHtml(part);
  // Even a missing comma before a final {"method":"POST"} is valid in
  // some historic exports. Decoding an address must not create that syntax.
  if (address && value != part && RegExp(r'[{}<>\x00-\x1f]').hasMatch(value)) {
    return raw;
  }
  return split < 0 ? value : '$value${raw.substring(split)}';
}

final _escapedBreak = RegExp(r'\\r\\n|\\[rn]|\r\n?');
final _spaces = RegExp('[\u00a0]+|[\u2002\u2003]');
final _invisible = RegExp('[\u2009\u200c\u200d]');

String _paragraphText(String value) => value
    .replaceAll(_escapedBreak, '\n')
    .replaceAll(_spaces, ' ')
    .replaceAll(_invisible, '');

/// Legado's HtmlFormatter marks block boundaries before unescaping text.
/// Keep the reader's own paragraph separator and image callback. Decoding
/// plain JSON/text never activates a quoted tag or an embedded image.
String legadoChapterText(Object value, {String Function(dom.Element)? image}) {
  final dom.Node root;
  if (value is dom.Node) {
    root = value;
  } else {
    final text = value as String;
    root = RegExp(r'<[/!]?[A-Za-z]').hasMatch(text)
        ? parseBookHtml(text)
        : dom.Text(unescapeLegadoHtml(text));
  }
  return plainBookText(
    root,
    image: image,
    textFilter: _paragraphText,
    extraBlocks: const {'hr', 'dd', 'dl', 'dt', 'h4', 'h5', 'h6'},
  );
}
