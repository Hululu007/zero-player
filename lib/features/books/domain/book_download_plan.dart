import 'book.dart';

final class BookDownloadPlan {
  const BookDownloadPlan(
    this.first,
    this.last,
    this.fallback, {
    this.chapterIds,
    this.refreshText = false,
    this.fullBook = false,
    this.preferDirect = false,
    this.aggregateLatest = false,
    this.aggregationPending = false,
    this.retryCount = defaultRetryCount,
  });

  static const defaultRetryCount = 3;
  static const maxRetryCount = 5;
  final int first, last;
  final int retryCount;
  final bool fallback, fullBook, aggregateLatest, preferDirect;
  final bool aggregationPending;
  final bool refreshText;
  final List<String>? chapterIds;

  String get sourceDescription => fallback ? '原源优先，失败后自动换源' : '只用原源';
  String get rangeDescription => fullBook
      ? '全本'
      : first == last
      ? '第$first章'
      : '第$first–$last章';

  BookDownloadPlan withFallback([bool enabled = true]) => BookDownloadPlan(
    first,
    last,
    enabled,
    chapterIds: chapterIds,
    refreshText: refreshText,
    fullBook: fullBook,
    preferDirect: preferDirect,
    aggregateLatest: aggregateLatest,
    aggregationPending: aggregationPending,
    retryCount: retryCount,
  );

  static BookDownloadPlan? fromJson(Object? value) {
    if (value case {
      'first': final int first,
      'last': final int last,
      'fallback': final bool fallback,
    }) {
      if (first >= 1 && last >= first) {
        final ids = (value as Map)['chapterIds'];
        if (ids is List &&
            (ids.length > bookTransferCatalogLimit ||
                ids.any((id) => id is! String))) {
          return null;
        }
        return BookDownloadPlan(
          first,
          last,
          fallback,
          fullBook: value['fullBook'] == true,
          preferDirect: value['preferDirect'] == true,
          aggregateLatest: value['aggregateLatest'] == true,
          aggregationPending: value['aggregationPending'] == true,
          retryCount: switch (value['retryCount']) {
            final int count => count.clamp(0, maxRetryCount),
            _ => defaultRetryCount,
          },
          chapterIds: ids is List ? ids.cast<String>().toList() : null,
        );
      }
    }
    return null;
  }

  Map<String, Object> toJson() => {
    'first': first,
    'last': last,
    'fallback': fallback,
    'fullBook': fullBook,
    if (preferDirect) 'preferDirect': true,
    'aggregateLatest': aggregateLatest,
    'retryCount': retryCount,
    if (aggregationPending) 'aggregationPending': true,
    'chapterIds': ?chapterIds,
  };
}
