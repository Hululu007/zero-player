part of 'book_store.dart';

/// Local, per-revision choices. Never copied from a subscription or a
/// source JSON, even if the upstream record asks for the feature.
enum BookSiteOption {
  cookies('approvedSiteCookies'),
  searchRedirect('approvedSearchRedirect'),
  readingQueries('approvedReadingQueries'),
  bookLookup('approvedBookLookup');

  const BookSiteOption(this.key);
  final String key;

  bool supported(BookSource source) => switch (this) {
    cookies => source.supportsLegadoCookies,
    searchRedirect => source.supportsLegadoSearchRedirect,
    readingQueries => source.readingQueries.isNotEmpty,
    bookLookup => source.supportsLegadoLookup,
  };

  bool granted(BookSourceEntry entry) => switch (this) {
    cookies => entry.siteCookies,
    searchRedirect => entry.searchRedirect,
    readingQueries => entry.readingQueries,
    bookLookup => entry.bookLookup,
  };

  bool approved(BookSource source, Map state) =>
      state['enabled'] == true &&
      state[key] != null &&
      supported(source) &&
      state[key] == bookDownloadSourceFingerprint(source);

  static void revokeAll(Map state) {
    for (final option in values) {
      state.remove(option.key);
    }
  }
}

extension BookSiteOptionStore on BookStore {
  Future<void> setSiteOption(
    BookSiteOption option,
    BookSourceEntry reviewed,
    bool enabled,
    void Function(BookSourceEntry) check,
  ) => db.atomic(() async {
    final origin = reviewed.source;
    final key = 'books_source:${origin.id}';
    final saved = await read(key);
    if (saved is! Map || saved['removed'] == true || saved['enabled'] != true) {
      throw const FormatException('请先启用该书源');
    }
    final current = _sourceEntry(
      origin.builtin ? origin : BookSource.fromJson(saved['source'] as Map),
      saved,
    );
    final fingerprint = bookDownloadSourceFingerprint(origin);
    if (current.retired ||
        !option.supported(current.source) ||
        option.granted(current) != option.granted(reviewed) ||
        bookDownloadSourceFingerprint(current.source) != fingerprint ||
        current.source.needsScriptReview && !current.rulesReviewed && enabled) {
      throw const FormatException('书源或授权已变化，请刷新后重新确认');
    }
    check(current);
    final updated = Map.of(saved)..remove(option.key);
    if (enabled) updated[option.key] = fingerprint;
    await siteRevisions.change(origin.id);
    await write(key, updated);
    check(current);
  }, tables: {'app_meta'});
}
