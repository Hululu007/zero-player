part of 'book_discovery_view.dart';

final class _ChannelPage {
  _ChannelPage(this.entry);
  final BookSourceEntry entry;
  String get id => entry.source.id;
  String? cursor;
  int number = 1;
  int emptyPages = 0;
  final seen = <String>{};
}

/// Keep a separate opaque cursor per source. Finish the channel previews
/// first so loading a new channel never pushes an existing grid down.
final class _AggregatePages {
  _AggregatePages(List<BookSourceEntry> sources)
    : pending = [
        for (final entry in sources.where((e) => e.favorite))
          _ChannelPage(entry),
        for (final entry in sources.where((e) => !e.favorite))
          _ChannelPage(entry),
      ];

  final List<_ChannelPage> pending;
  final next = <_ChannelPage>[];
  final paused = <_ChannelPage>[];
  final failed = <_ChannelPage>[];
  final more = <Book>[];
  final seen = <String>{};
  bool get canLoad => pending.isNotEmpty || next.isNotEmpty;
}

extension _BookDiscoveryAggregate on BookDiscoveryViewState {
  Future<void> _appendAggregate(
    _AggregatePages pages,
    CancellationToken token,
  ) async {
    final initial = pages.pending.isNotEmpty;
    final queue = initial ? pages.pending : pages.next;
    queue.removeWhere((page) => _hidden.contains(page.id));
    final cap = widget.repository.parallelism[BookPool.discovery];
    final batch = queue.take(cap.clamp(1, initial ? 4 : 2)).toList();
    queue.removeRange(0, batch.length);
    bool current() =>
        mounted &&
        !token.isCancelled &&
        identical(_token, token) &&
        identical(_aggregatePages, pages);
    final before = pages.seen.length;
    await Future.wait(
      batch.map((page) async {
        final id = page.id;
        try {
          final result = await widget.repository.aggregateDiscoveryPage(
            page.entry,
            token,
            page: page.number,
            cursor: page.cursor,
          );
          if (!current() || _hidden.contains(id)) return;
          final added = result.books
              .where(widget.repository.bookAllowed)
              .where((book) => pages.seen.add(book.id))
              .toList();
          _updateToolbar(() {
            _failures.remove(id);
            _certificateFailures.remove(id);
            if (!_results.containsKey(id) && added.isNotEmpty) {
              _resultOrder.add(id);
              _results[id] = added.take(10).toList();
              pages.more.addAll(added.skip(10));
            } else {
              pages.more.addAll(added);
            }
            page.emptyPages = added.isEmpty ? page.emptyPages + 1 : 0;
            final cursor = result.next;
            if (cursor != null && page.seen.add(cursor)) {
              page.number++;
              page.cursor = cursor;
              (page.emptyPages >= 2 ? pages.paused : pages.next).add(page);
            }
          });
        } on Exception catch (error) {
          if (!current() || _hidden.contains(id)) return;
          _updateToolbar(() {
            _failures.add(id);
            if (error is SourceCertificateFailure) _certificateFailures.add(id);
            pages.failed.add(page);
          });
        } finally {
          if (current() && initial) _completed++;
        }
      }),
    );
    if (!current()) return;
    _duplicatePages = pages.seen.length == before ? _duplicatePages + 1 : 0;
  }

  Future<void> _loadAggregateMore(
    _AggregatePages pages, {
    bool retry = false,
  }) async {
    final token = _token;
    if (_busy ||
        token == null ||
        token.isCancelled ||
        _channelsOnly ||
        !widget.active ||
        !identical(_aggregatePages, pages)) {
      return;
    }
    if (retry) {
      pages.next.addAll(pages.failed);
      pages.failed.clear();
    }
    if (!pages.canLoad && pages.paused.isNotEmpty) {
      pages.next.addAll(pages.paused);
      pages.paused.clear();
    }
    if (!pages.canLoad) return;
    _updateToolbar(() => _busy = true);
    try {
      await _appendAggregate(pages, token);
    } finally {
      if (mounted && identical(_token, token)) {
        _updateToolbar(() => _busy = false);
        _checkAfterLayout();
      }
    }
  }

  List<Widget> _aggregateTail(
    _AggregatePages pages,
    double gutter,
    double width,
  ) => [
    if (pages.pending.isEmpty && pages.more.isNotEmpty)
      _grid(
        pages.more.where((book) => !_hidden.contains(book.sourceId)).toList(),
        gutter,
        width,
      ),
    _aggregateFooter(pages),
  ];

  Widget _aggregateFooter(_AggregatePages pages) => SliverToBoxAdapter(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      child: Center(
        child: _busy
            ? const CircularProgressIndicator()
            : pages.canLoad || pages.paused.isNotEmpty
            ? _duplicatePages >= 2 || !pages.canLoad
                  ? TextButton(
                      onPressed: () => _loadAggregateMore(pages),
                      child: const Text('继续加载下一页'),
                    )
                  : const SizedBox.shrink()
            : pages.failed.isNotEmpty
            ? TextButton(
                onPressed: () => _loadAggregateMore(pages, retry: true),
                child: const Text('重试未加载的渠道'),
              )
            : const Text('没有更多作品'),
      ),
    ),
  );
}
