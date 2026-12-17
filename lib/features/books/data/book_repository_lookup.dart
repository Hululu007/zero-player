part of 'books_repository.dart';

extension _BookRepositoryLookup on BooksRepository {
  // The title comes from the saved book, never from a script argument.
  // Keep this opt-in independent of ordinary searches and one-shot probes.
  LegadoBookLookup? _bookLookup(
    BookSource source,
    Book book,
    CancellationToken token,
    BookRequestGuard? guard,
  ) {
    if (guard == null ||
        !source.supportsLegadoLookup ||
        book.title.trim().isEmpty ||
        book.title.length > 160 ||
        book.uri.origin != source.endpoint.origin ||
        !_canPassDetails(source, book)) {
      return null;
    }
    final current = _sitePermission(source, book, BookSiteOption.bookLookup);
    if (!current()) return null;
    void check(Book target) {
      token.check();
      if (!current()) throw const RequestCancelled();
      if (target.sourceId != book.sourceId ||
          target.kind != BookKind.text ||
          target.uri.origin != source.endpoint.origin ||
          store.vault.isPrivate(target.id) ||
          !bookAllowed(target) ||
          !_bookPolicy.metadataAllowed(target)) {
        throw const ContentBlocked();
      }
      guard(target.uri, target.request);
    }

    Future<Book> search() async {
      check(book);
      final results = await _booksWithDiscoveryPolicy(
        source,
        book.title,
        token,
      );
      check(book);
      final exact = {
        for (final hit in results)
          if (hit.sourceId == book.sourceId &&
              hit.kind == book.kind &&
              hit.title == book.title &&
              hit.author == book.author)
            hit.id: hit,
      };
      if (exact.isEmpty) throw const FormatException('未找到书名和作者都相同的作品，已保留原目录');
      if (exact.length != 1) throw const FormatException('找到多个同名同作者的作品，已保留原目录');
      final hit = exact.values.single;
      check(hit);
      return hit;
    }

    return LegadoBookLookup(search, check);
  }
}
