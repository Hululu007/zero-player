part of 'legado_client.dart';

/// A table of contents may show just the current range plus the last page.
/// Fetching a visible page early must not fix its position in the book.
final class _TocQueue {
  _TocQueue(LegadoRequest first, int concurrency)
    : _items = [first],
      _scheduled = {first.targetKey},
      _width = concurrency.clamp(1, 8);

  final List<LegadoRequest> _items;
  final Set<String> _scheduled;
  final int _width;
  final _ready = Map<LegadoRequest, Document>.identity();

  int get length => _items.length;
  LegadoRequest operator [](int index) => _items[index];

  Future<Document> read(
    int index, {
    required bool sliding,
    required Future<Document> Function(LegadoRequest, int) fetch,
  }) async {
    final current = _items[index];
    final cached = _ready.remove(current);
    if (cached != null) return cached;
    // A previously fetched end page can remain pending through many windows.
    // Count it against the same memory/concurrency budget as the new pages.
    final available = _width - _ready.length;
    final batch = <LegadoRequest>[];
    for (final request in _items.skip(index).take(available)) {
      if (_ready.containsKey(request)) break;
      // Scripts can observe the page number. Wait for a stable position
      // before rendering, transforming a response or submitting a form.
      // Response scripts also depend on earlier variables for a complete
      // index. They must run at the head of the queue in either mode.
      if (batch.isNotEmpty &&
          (request.bodyScript.isNotEmpty ||
              sliding &&
                  (request.web != null ||
                      request.formFields != null ||
                      request.json != null))) {
        break;
      }
      batch.add(request);
    }
    final results = await Future.wait([
      for (final (offset, request) in batch.indexed) fetch(request, offset),
    ]);
    for (var i = 1; i < results.length; i++) {
      _ready[batch[i]] = results[i];
    }
    return results.first;
  }

  bool addFeed(LegadoRequest next) {
    if (!_scheduled.add(next.targetKey)) return false;
    if (length >= BookChapterPages.maxPages) {
      throw const FormatException('订阅分页超过安全上限，未完整加载');
    }
    _items.add(next);
    return true;
  }

  int schedule(
    BookSource source,
    int index,
    Uri base,
    List<String> links, {
    required int page,
    required bool textCatalog,
  }) {
    if (textCatalog && _items[index].reference.isEmpty) {
      _scheduled.add(base.toString());
    }
    if (links.isEmpty) return 0;
    final listed = <String>{};
    final additions = <String, LegadoRequest>{};
    for (final address in links) {
      if (address.startsWith('#') ||
          address.isEmpty ||
          RegExp(
            r'^javascript:(?:;|void\(0\);?)$',
            caseSensitive: false,
          ).hasMatch(address)) {
        continue;
      }
      final request = LegadoRequest.parse(source, base, address, page: page);
      final key = request.targetKey;
      if (!listed.add(key)) continue;
      if (!_scheduled.add(key)) continue;
      if (length + additions.length >= bookChapterPageLimit) {
        throw const FormatException('目录分页超过安全上限，未完整加载');
      }
      additions[key] = request;
    }
    if (additions.isEmpty) return 0;
    if (!textCatalog ||
        index + 1 == length ||
        listed.length == additions.length) {
      _items.addAll(additions.values);
    } else {
      _merge(index + 1, listed, additions);
    }
    return additions.length;
  }

  // Use shared pending links as anchors. For example [a,b,z], [b,c,z]
  // means a,b,c,z regardless of URL spelling or response completion order.
  // Keep the original request instances (and any preloaded documents).
  void _merge(
    int start,
    Iterable<String> listed,
    Map<String, LegadoRequest> additions,
  ) {
    final positions = {
      for (var i = start; i < length; i++) _items[i].targetKey: i,
    };
    var cursor = start;
    final ordered = <LegadoRequest>[];
    final pending = <LegadoRequest>[];
    for (final key in listed) {
      if (additions[key] case final request?) {
        pending.add(request);
        continue;
      }
      final anchor = positions[key];
      // Already parsed, including redirect aliases.
      if (anchor == null) continue;
      if (anchor < cursor) {
        throw const FormatException('目录分页顺序冲突，未覆盖原目录');
      }
      ordered.addAll(_items.getRange(cursor, anchor));
      ordered.addAll(pending);
      pending.clear();
      ordered.add(_items[anchor]);
      cursor = anchor + 1;
    }
    ordered.addAll(_items.getRange(cursor, length));
    ordered.addAll(pending);
    _items.replaceRange(start, length, ordered);
  }
}
