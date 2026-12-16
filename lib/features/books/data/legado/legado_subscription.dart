import 'package:html/dom.dart' as dom;

import '../../domain/book.dart';
import '../../domain/legado_packages.dart';
import '../book_html.dart';
import 'yuque_book_list.dart';

/// Both directory records currently select #content h3. When it no longer
/// exists, interpret only the corresponding publisher's public data.
List<BookChapter> publishedSubscription(
  BookSource source,
  Uri page,
  Object? root,
  String html,
) {
  if (source.kind != BookKind.text ||
      source.legado?.rules['articles'] != 'id.content@h3' ||
      source.legado?.rules['articleTitle'] != 'a@textNodes' ||
      source.legado?.rules['articleLink'] != 'a@href') {
    return const [];
  }
  if (page.origin == 'https://legado.aoaostar.com' &&
      (page.path.isEmpty || page.path == '/') &&
      root is dom.Document) {
    final found = <LegadoPackage, BookChapter>{};
    for (final row in root.querySelectorAll('li').take(1000)) {
      if (!row.children.any((item) => item.localName == 'p')) continue;
      final link = row.querySelector('a[href]')?.attributes['href'];
      if (link == null) continue;
      final uri = page.resolve(link);
      final file = LegadoPackage.match(uri);
      if (file == null || uri.host != page.host) continue;
      final info = row
          .querySelectorAll('li')
          .where((node) => node.querySelector('a') == null)
          .map((node) => bookLabel(node.text))
          .where((line) => line.isNotEmpty)
          .take(8);
      found[file] = BookChapter(
        file.name,
        uri,
        body: [
          file.kind.label,
          file.name,
          ...info,
          uri.toString(),
        ].join('\n\n'),
      );
    }
    return found.values.toList();
  }
  if (page == Uri.parse('https://www.yuque.com/legado/wiki')) {
    final data = yuquePageData(html);
    final book = data['book'];
    if (book is! Map ||
        book['namespace'] != 'legado/wiki' ||
        book['public'] != 1) {
      return const [];
    }
    final toc = book['docs'] ?? book['toc'];
    if (toc is! List) return const [];
    final published = book['docs'] != null;
    final chapters = <BookChapter>[];
    for (final doc in toc.whereType<Map>().take(500)) {
      if (published
          ? doc['public'] != 1 || doc['status'] != 1
          : doc['type'] != 'DOC' || doc['visible'] != 1 || doc['public'] == 0) {
        continue;
      }
      final slug = published ? doc['slug'] : doc['url'];
      final title = bookLabel(doc['title']);
      if (title.isEmpty ||
          slug is! String ||
          !RegExp(r'^[a-zA-Z0-9_-]{1,96}$').hasMatch(slug)) {
        continue;
      }
      chapters.add(
        BookChapter(title, page.replace(path: '/legado/wiki/$slug')),
      );
    }
    return chapters;
  }
  return const [];
}

bool isWikiArticle(BookSource source, Uri uri) =>
    source.endpoint == Uri.parse('https://www.yuque.com/legado/wiki') &&
    source.format == BookFormat.feed &&
    source.kind == BookKind.text &&
    source.legado?.rules['articles'] == 'id.content@h3' &&
    uri.origin == source.endpoint.origin &&
    RegExp(r'^/legado/wiki/[a-zA-Z0-9_-]{1,96}$').hasMatch(uri.path);

String publicWikiText(Uri page, String html) {
  final doc = yuquePageData(html)['doc'];
  if (doc is! Map ||
      doc['slug'] != page.pathSegments.last ||
      doc['public'] != 1 ||
      doc['status'] != 1) {
    throw const FormatException('未找到公开的订阅正文');
  }
  final content = doc['body_html'] ?? doc['body'];
  if (content is! String || content.trim().isEmpty) {
    final summary = bookLabel(doc['description'], 1000);
    return [
      if (summary.isNotEmpty) '内容摘要\n$summary',
      '本页未提供完整正文，请在语雀阅读原文。',
      page.toString(),
    ].join('\n\n');
  }
  return plainBookText(parseBookHtml(content));
}
