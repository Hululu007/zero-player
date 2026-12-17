import 'dart:convert';

import 'package:html/dom.dart' as dom;

import '../../domain/book.dart';
import '../book_mixed_content.dart';
import '../book_resource_limits.dart';

/// Keep only a canonical img tag while applying the chapter cleanup rule.
/// Each URL is resolved at its own page, including redirected continuations.
final class LegadoIllustrations {
  LegadoIllustrations(this.source, this.base);
  final BookSource source;
  final Uri base;
  final addresses = <Uri>[];

  String image(dom.Element element) {
    for (final key in const [
      'data-src',
      'data-lazy-src',
      'data-original',
      'data-echo',
      'src',
    ]) {
      final raw = element.attributes[key]?.trim();
      if (raw == null || raw.isEmpty || raw.startsWith('#')) continue;
      final Uri uri;
      try {
        uri = source.resolve(base, raw, media: true);
      } on FormatException {
        // Ignore undeclared media and try the next lazy-loading attribute.
        continue;
      }
      if (uri == base.removeFragment()) continue;
      if (addresses.length >= BookResourceLimits.chapterImages) {
        throw const FormatException('章节插图数量超过限制');
      }
      addresses.add(uri);
      return tag(uri);
    }
    return '';
  }

  static String tag(Uri uri) =>
      '<img src="${uri.toString().replaceAll('&', '&amp;')}">';

  static final _tag = RegExp(r'<img src="[^"]*">');

  static String finish(
    BookSource source,
    String content,
    List<Uri> addresses,
    void Function(List<BookChapterSegment>) emit,
  ) {
    if (addresses.isEmpty) return content;
    final allowed = {for (final uri in addresses) tag(uri): uri};
    final raw = source.legado!.chapterFields['imageStyle']?.toUpperCase();
    final style =
        const {'TEXT', 'FULL', 'LEFT', 'RIGHT', 'SINGLE'}.contains(raw)
        ? raw!
        : 'DEFAULT';
    final parts = <BookChapterSegment>[];
    final images = <String>[];
    final text = <String>[];
    void append(String value) {
      final clean = value.trim();
      if (clean.isEmpty) return;
      text.add(clean);
      parts.add(BookTextSegment(clean));
    }

    var start = 0;
    for (final match in _tag.allMatches(content)) {
      append(content.substring(start, match.start));
      start = match.end;
      // A replacement can remove, reorder or repeat existing tags. It must
      // never create a new network target outside the captured page.
      final address = allowed[match[0]];
      if (address == null) continue;
      if (images.length >= BookResourceLimits.chapterImages) {
        throw const FormatException('章节插图数量超过限制');
      }
      images.add(address.toString());
      parts.add(BookImageSegment(address, style: style));
    }
    append(content.substring(start));
    if (images.isNotEmpty) emit(parts);
    if (text.isNotEmpty) return text.join('\n\n');
    if (images.isEmpty) throw const FormatException('净化后章节正文为空');
    return jsonEncode(images);
  }
}
