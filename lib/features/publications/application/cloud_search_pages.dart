import '../data/cloud_resource_search.dart';

/// Continuations belong to one query and filter set. A failed or cancelled
/// request leaves the same continuation available to both retry buttons.
final class CloudSearchPages {
  PanHubCursor? _cursor;
  int _page = 1;
  bool _more = false;
  bool get hasPanHub => _cursor != null;
  bool get hasHaiSou => _more;
  void clearPanHub() => _cursor = null;

  Future<List<CloudSearchHit>> panHub(
    Future<List<CloudSearchHit>> Function(
      PanHubCursor?,
      void Function(PanHubCursor?),
    )
    request,
    bool Function() current,
  ) async {
    PanHubCursor? next;
    final rows = await request(_cursor, (cursor) => next = cursor);
    if (current()) _cursor = next;
    return rows;
  }

  Future<List<CloudSearchHit>> haiSou(
    Future<({List<CloudSearchHit> rows, bool more})> Function(int) request,
    bool Function() current,
  ) async {
    final page = _page;
    final result = await request(page);
    if (current()) {
      _page = page + 1;
      _more = result.more;
    }
    return result.rows;
  }
}
