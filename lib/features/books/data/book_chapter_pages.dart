import '../../../core/network/document_client.dart';

final class BookChapterPageException extends FormatException {
  const BookChapterPageException(super.message);
}

/// A chapter can span many small HTML documents. Follow only links supplied
/// by the source and never publish a prefix if a loop or limit is reached.
final class BookChapterPages<Request extends Object> {
  static const maxPages = 128;
  static const maxBytes = 32 * 1024 * 1024;
  static const maxLength = 500000;
  static const maxNodes = 5000;

  static Iterable<T> checkedNodes<T>(Iterable<T> nodes) sync* {
    var count = 0;
    for (final node in nodes) {
      if (++count > maxNodes) throw const BookChapterPageException(tooLarge);
      yield node;
    }
  }

  static List<String> checkedLinks(Iterable<String> values) {
    final links = <String>{};
    for (final value in checkedNodes(values)) {
      for (final line in value.split('\n')) {
        final link = line.trim();
        if (link.isNotEmpty) links.add(link);
        if (links.length > maxPages) {
          throw const BookChapterPageException(tooMany);
        }
      }
    }
    return links.toList();
  }

  static const loop = '章节分页链接循环，正文未完整获取';
  static const unclearOrder = '无法确定章节分页顺序，本次正文未保存';
  static const tooMany = '章节分页超过 $maxPages 页，正文未完整获取';
  static const tooLarge = '章节正文超过大小限制';
  static const tooMuchData = '章节网页总大小超过 32 MiB，正文未完整获取';

  final _visited = <String, int>{};
  final _pending = <String, ({Request request, Set<String> predecessors})>{};
  final _body = StringBuffer();
  int _bytes = 0;
  int _count = 0;

  /// Merge the order constraints of all indexes, including links omitted on
  /// later pages. For example, `[1, 2, 7]` followed by `[2, 3, 7]` defers page 7.
  Request? next(Iterable<Request> links, String Function(Request) keyOf) {
    final listed = <String>{};
    var lastVisited = 0;
    String? previous;
    for (final link in links) {
      final key = keyOf(link);
      if (!listed.add(key)) continue;
      if (_visited[key] case final position?) {
        // Pages already appended must form an ordered prefix of this index.
        if (previous != null || position < lastVisited) {
          throw const BookChapterPageException(unclearOrder);
        }
        lastVisited = position;
        continue;
      }
      final target = _pending.putIfAbsent(
        key,
        () => (request: link, predecessors: <String>{}),
      );
      if (previous != null) target.predecessors.add(previous);
      previous = key;
      if (_count + _pending.length > maxPages) {
        throw const BookChapterPageException(tooMany);
      }
    }
    // An index can contain earlier pages. A lone next link must advance.
    if (listed.length == 1 && previous == null) {
      throw const BookChapterPageException(loop);
    }
    if (_pending.isEmpty) return null;

    // No candidate means a cycle. More than one leaves the next page
    // ambiguous. Neither case is safe to publish over an offline copy.
    final next = _pending.entries
        .where((entry) => entry.value.predecessors.isEmpty)
        .singleOrNull;
    if (next == null) throw const BookChapterPageException(unclearOrder);
    _pending.remove(next.key);
    for (final page in _pending.values) {
      page.predecessors.remove(next.key);
    }
    return next.value.request;
  }

  // Insertion order is the index order only when all links came from
  // a single page. Sliding indexes must still use next() to decide order.
  Iterable<Request> get pendingRequests =>
      _pending.values.map((v) => v.request);

  int begin(String key) {
    if (_visited.containsKey(key)) throw const BookChapterPageException(loop);
    if (_count >= maxPages) throw const BookChapterPageException(tooMany);
    _visited[key] = ++_count;
    return _count;
  }

  void received(Uri requested, Document response) {
    if (response.uri != requested) {
      final key = response.uri.toString();
      if (_visited.containsKey(key)) throw const BookChapterPageException(loop);
      _visited[key] = _count;
    }
    _bytes += response.bytes.length;
    if (_bytes > maxBytes) throw const BookChapterPageException(tooMuchData);
  }

  void append(String content) {
    final separator = _body.isEmpty ? '' : '\n\n';
    if (_body.length + separator.length + content.length > maxLength) {
      throw const BookChapterPageException(tooLarge);
    }
    _body
      ..write(separator)
      ..write(content);
  }

  String get text => _body.toString();
}
