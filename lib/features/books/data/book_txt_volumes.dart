import 'dart:convert';
import 'dart:math' as math;

import 'package:html/dom.dart' as dom;

import '../../../core/network/document_client.dart';
import '../domain/book.dart';
import 'book_html.dart';

/// An advertised TXT index is only a hint until its entire table agrees
/// with the freshly fetched chapter count. Never follow a site's mirror.
Uri? bookVolumeIndex(Book book) {
  final uri = book.uri;
  if (book.kind != BookKind.text ||
      uri.scheme != 'https' ||
      uri.port != 443 ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    return null;
  }
  final pattern = switch (uri.host) {
    'www.suduguu.com' => RegExp(r'^/([1-9]\d{0,11})/$'),
    'www.deqixss.com' => RegExp(r'^/books/([1-9]\d{0,11})/$'),
    _ => null,
  };
  final id = pattern?.firstMatch(uri.path)?[1];
  return id == null ? null : uri.resolve('/$id/txt.html');
}

Uri? _resolve(Uri base, String href) {
  final relative = Uri.tryParse(href);
  return relative == null ? null : base.resolveUri(relative);
}

Uri? advertisedVolumeIndex(
  BookSource source,
  Book book,
  Uri base,
  dom.Document document,
) {
  final index = bookVolumeIndex(book);
  if (index == null ||
      base != book.uri ||
      source.endpoint.origin != index.origin) {
    return null;
  }
  for (final node in document.querySelectorAll('a[href]')) {
    final href = node.attributes['href']!;
    if (href.contains('txt.html') &&
        _resolve(base, href)?.removeFragment() == index) {
      return index;
    }
  }
  return null;
}

typedef BookTextVolume = ({int start, int end, Uri uri});

/// Offsets are zero-based and end-exclusive, as in List.sublist.
List<BookTextVolume>? parseBookTextVolumes((Document, Book, int) input) {
  final (page, book, count) = input;
  final index = bookVolumeIndex(book);
  if (index == null ||
      page.uri != index ||
      count < 1 ||
      count > bookTransferCatalogLimit) {
    return null;
  }
  final id = index.pathSegments.first;
  final sudu = index.host == 'www.suduguu.com';
  final links = <int, BookTextVolume>{};
  final range = RegExp(
    r'^(.*?)\((\d{1,6})-(\d{1,6})章\)\.txt$',
    caseSensitive: false,
  );
  for (final node in parseBookHtml(page.text).querySelectorAll('a[href]')) {
    final label = range.firstMatch(node.text.trim());
    if (label == null) continue;
    final first = int.parse(label[2]!);
    final last = int.parse(label[3]!);
    final start = first - 1;
    if (start < 0 ||
        start % 500 != 0 ||
        start >= count ||
        last != math.min(start + 500, count) ||
        links.containsKey(start) ||
        label[1]!.trim() != book.title.trim()) {
      return null;
    }
    final number = start ~/ 500 + 1;
    final expected = index.resolve(
      sudu
          ? '/txt/?id=$id&p=$number'
          : '/modules/article/packdown.php?aid=$id&start=$first&end=$last',
    );
    if (_resolve(index, node.attributes['href']!) != expected) return null;
    links[start] = (start: start, end: last, uri: expected);
  }
  if (links.length != (count + 499) ~/ 500) return null;
  return [for (var start = 0; start < count; start += 500) links[start]!];
}

/// Match the publisher's heading layout, not numbers in the title. Extra
/// chapters (prefaces, notes) and repeated titles are part of the catalog.
Map<String, String>? splitBookTextVolume(
  (Document, Book, BookTextVolume, List<BookChapter>) input,
) {
  final (data, book, volume, rows) = input;
  if (rows.isEmpty ||
      rows.length != volume.end - volume.start ||
      data.uri != volume.uri ||
      data.uri.origin != book.uri.origin) {
    return null;
  }
  final sudu = book.uri.host == 'www.suduguu.com';
  final text = data.text;
  if (text.contains('\x00') ||
      text.contains('\uFFFD') ||
      RegExp(
        r'<(?:!doctype|html|script|iframe)\b',
        caseSensitive: false,
      ).hasMatch(text)) {
    return null;
  }
  final lines = LineSplitter.split(text);
  final header = lines.take(4).toList();
  final title = '《${book.title.trim()}》';
  if (header.length < 4 ||
      !(header.first.trim() == title ||
          header.first.trim().startsWith('$title ')) ||
      (sudu
          ? header[2].trim() != '来源：速读谷'
          : header[1].trim() != '章节范围：${volume.start + 1}-${volume.end}章' ||
                header[2].trim() != '来源：得奇小说网')) {
    return null;
  }

  final names = rows.map((c) => c.title.trim()).toSet();
  if (names.contains('')) return null;
  final heading = RegExp(r'^第[零〇一二三四五六七八九十百千万两0-9]{1,12}[章节回卷部]');
  final bodies = <String, String>{};
  var current = -1;
  var body = StringBuffer();
  bool flush() {
    if (current < 0) return true;
    var content = body.toString().trimRight();
    if (sudu && current == rows.length - 1) {
      // Strip only the publisher's final, unindented footer, not a matching
      // sentence inside the chapter or a link supplied by another site.
      content = content.replaceFirst(
        RegExp(r'(?:^|\n)更多精彩小说，请访问：速读谷[^\n]{0,128}$'),
        '',
      );
    }
    content = content.trim();
    if (content.isEmpty || content.length > 500000) return false;
    bodies[rows[current].id] = content;
    body = StringBuffer();
    return true;
  }

  for (final line in lines.skip(4)) {
    final label = line.trim();
    if (label.isEmpty && body.isEmpty) continue;
    final possibleTitle =
        label.isNotEmpty &&
        label.length <= 160 &&
        (sudu ? line == label : line == ' $label ');
    if (possibleTitle && names.contains(label)) {
      if (!flush() ||
          ++current >= rows.length ||
          rows[current].title.trim() != label) {
        return null;
      }
      continue;
    }
    if (current < 0 || possibleTitle && heading.hasMatch(label)) return null;
    // An indented copy of the heading at the start of a chapter is
    // publisher formatting. It is not another entry in the catalog.
    if (body.isEmpty && label == rows[current].title.trim()) continue;
    body.writeln(line);
    if (body.length > 500002) return null;
  }
  if (current != rows.length - 1 || !flush() || bodies.length != rows.length) {
    return null;
  }
  return bodies;
}
