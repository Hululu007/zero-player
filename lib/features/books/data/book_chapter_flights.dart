part of 'books_repository.dart';

typedef _ChapterPayload = ({
  String body,
  String? title,
  List<BookChapterSegment>? segments,
});

/// Share only extraction. Each caller retains its own policy lease, title
/// handling, cancellation and (for downloads) transaction and evidence.
extension _BookChapterFlights on BooksRepository {
  Future<_ChapterPayload> _fetchText(
    BookSource source,
    Book book,
    BookChapter chapter,
    CancellationToken token, {
    Book? target,
  }) async {
    token.check();
    final vault = store.vault;
    int? session(Book item) =>
        vault.isPrivate(item.id) ? vault.captureSession() : null;
    final originSession = session(book);
    final destination = target ?? book;
    final targetSession = session(destination);
    final cookies = source.legado == null ? null : _legadoCookies(source, book);
    final lease = downloadGuard.lease();
    final key = (
      bookDownloadSourceFingerprint(source),
      _contentEpochs[source.id] ?? 1,
      sourceConfigurationRevision,
      lease,
      jsonEncode(book.toJson()),
      jsonEncode(chapter.toJson()),
      chapter.body,
      destination.id,
      originSession,
      targetSession,
      SourceCertificate.current,
      Zone.current[_probeMemory],
      Zone.current[_legadoPageProbe],
      cookies?.jar,
      cookies?.revision,
    );
    final flight = _chapterFlights.putIfAbsent(key, _ChapterFlight.new);
    final subscriber = Completer<_ChapterPayload>();
    flight.listeners.add(subscriber);
    final unsubscribe = flight.retries.subscribe();
    void remove() {
      if (identical(_chapterFlights[key], flight)) _chapterFlights.remove(key);
    }

    final detach = token.listen(() {
      if (!flight.listeners.remove(subscriber)) return;
      subscriber.completeError(const RequestCancelled());
      if (flight.listeners.isEmpty) {
        remove();
        flight.token.cancel();
      }
    });
    if (flight.listeners.length == 1) {
      unawaited(
        flight.run(
          () => _withBookRequestGuard(source, book, flight.token, (
            active,
            guard,
          ) async {
            String? name;
            List<BookChapterSegment>? parts;
            final body = await client.text(
              source,
              chapter,
              active,
              book: book,
              catalogPages: _chapterPages(source, book),
              onContentTitle: (value) => name = value,
              onSegments: (value) => parts = List.unmodifiable(value),
              requestGuard: guard,
            );
            return (body: body, title: name, segments: parts);
          }),
          remove,
        ),
      );
    }
    try {
      final result = await subscriber.future;
      token.check();
      if (originSession != null) vault.checkSession(originSession);
      if (targetSession != null) vault.checkSession(targetSession);
      if (lease != downloadGuard.lease() ||
          originSession != session(book) ||
          targetSession != session(destination)) {
        throw const ContentBlocked();
      }
      return result;
    } finally {
      detach();
      unsubscribe();
    }
  }
}

final class _ChapterFlight {
  final retries = BookTransferRetries();
  final token = CancellationToken();
  final listeners = <Completer<_ChapterPayload>>{};
  Future<void> run(
    Future<_ChapterPayload> Function() fetch,
    void Function() remove,
  ) async {
    try {
      final value = await retries.run(fetch);
      for (final waiter in listeners) {
        waiter.complete(value);
      }
    } catch (error, stack) {
      for (final waiter in listeners) {
        waiter.completeError(error, stack);
      }
    } finally {
      listeners.clear();
      remove();
    }
  }
}
