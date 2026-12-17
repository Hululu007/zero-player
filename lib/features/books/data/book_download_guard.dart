import '../../supervision/application/content_policy.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../domain/book.dart';
import 'book_site_check.dart';
import 'book_download_evidence.dart';
import 'book_source_risk_store.dart';
import 'book_store.dart';

typedef BookDownloadLease = ({int generation, int policy, int bookPolicy});
typedef _PersistentRead = ({
  Map<String, String> blocked,
  Iterable<BookSourceAssessment> assessments,
  Map<String, (BookSourceEntry, String, int?)> sources,
});

/// Checks both the requested work and the source that supplied its bytes.
final class BookDownloadGuard {
  BookDownloadGuard({
    required this.store,
    required this.risks,
    required this.policy,
    required this.sourceEntry,
    required this.verified,
    required this.epochs,
    required this.ready,
    required this.bookAllowed,
    required this.entryAllowed,
    required this.generation,
    required this.bookPolicyGeneration,
    required this.ensureReady,
  }) {
    _policySnapshot = bookSitePolicySnapshot(policy);
    policy.addListener(_policyChanged);
  }

  final BookStore store;
  final BookSourceRiskStore risks;
  final ContentPolicy policy;
  final BookSourceEntry? Function(String) sourceEntry;
  final Map<String, BookSource> verified;
  final Map<String, int> epochs;
  final bool Function() ready;
  final bool Function(Book) bookAllowed;
  final bool Function(BookSourceEntry) entryAllowed;
  final int Function() generation;
  final int Function() bookPolicyGeneration;
  final Future<void> Function() ensureReady;
  int _policyRevision = 0;
  late String _policySnapshot;

  void _policyChanged() {
    final next = bookSitePolicySnapshot(policy);
    if (next == _policySnapshot) return;
    _policySnapshot = next;
    _policyRevision++;
  }

  BookDownloadLease lease() => (
    generation: generation(),
    policy: _policyRevision,
    bookPolicy: bookPolicyGeneration(),
  );

  void _requireLease(BookDownloadLease? expected) {
    if (expected != null && expected != lease()) throw const ContentBlocked();
  }

  bool _sameEndpoints(BookDownloadEvidence evidence) =>
      identical(evidence.target, evidence.origin) &&
      identical(evidence.targetChapter, evidence.originChapter) &&
      evidence.targetFingerprint == evidence.originFingerprint &&
      evidence.targetEpoch == evidence.originEpoch;

  bool allowed(BookDownloadEvidence evidence) {
    if (!ready()) return false;
    return _sideAllowed(
          evidence.target,
          evidence.targetChapter,
          evidence.targetFingerprint,
          evidence.targetEpoch,
        ) &&
        (_sameEndpoints(evidence) ||
            _sideAllowed(
              evidence.origin,
              evidence.originChapter,
              evidence.originFingerprint,
              evidence.originEpoch,
            ));
  }

  bool _sideAllowed(
    Book book,
    BookChapter chapter,
    String fingerprint,
    int epoch,
  ) {
    final entry = sourceEntry(book.sourceId);
    return entry != null &&
        entry.source.kind == book.kind &&
        epochs[book.sourceId] == epoch &&
        epoch > 0 &&
        bookDownloadSourceFingerprint(entry.source) == fingerprint &&
        entryAllowed(entry) &&
        bookAllowed(book) &&
        chapter.titlesAllowed(policy.textAllowed);
  }

  Future<BookDownloadEvidence> capture(
    Book target,
    BookChapter targetChapter,
    Book origin,
    BookChapter originChapter,
  ) async {
    final request = await captureRequest(
      target,
      targetChapter,
      origin,
      originChapter,
    );
    return request.evidence;
  }

  /// The enabled source used for a download and its evidence must be taken
  /// from the same persistent snapshot, including custom source settings.
  Future<
    ({
      BookDownloadEvidence evidence,
      BookSource source,
      BookDownloadLease lease,
    })
  >
  captureRequest(
    Book target,
    BookChapter targetChapter,
    Book origin,
    BookChapter originChapter,
  ) async {
    await ensureReady();
    final expected = lease();
    late BookDownloadEvidence evidence;
    late BookSource source;
    // Only ensureContentEpoch can write. It already publishes its changes.
    await store.db.transaction(() async {
      _requireLease(expected);
      final targetEntry = await store.source(
        verified[target.sourceId],
        target.sourceId,
      );
      final sameSource = target.sourceId == origin.sourceId;
      final originEntry = sameSource
          ? targetEntry
          : await store.source(verified[origin.sourceId], origin.sourceId);
      if (targetEntry == null || originEntry == null || !originEntry.enabled) {
        throw const ContentBlocked();
      }
      final targetFingerprint = bookDownloadSourceFingerprint(
        targetEntry.source,
      );
      final originFingerprint = sameSource
          ? targetFingerprint
          : bookDownloadSourceFingerprint(originEntry.source);
      final targetEpoch = await store.ensureContentEpoch(
        target.sourceId,
        targetFingerprint,
      );
      final originEpoch = sameSource
          ? targetEpoch
          : await store.ensureContentEpoch(origin.sourceId, originFingerprint);
      evidence = BookDownloadEvidence(
        target: target,
        targetChapter: targetChapter,
        targetFingerprint: targetFingerprint,
        targetEpoch: targetEpoch,
        origin: origin,
        originChapter: originChapter,
        originFingerprint: originFingerprint,
        originEpoch: originEpoch,
      );
      source = originEntry.source;
      final read = await _persistentRead();
      read.sources[target.sourceId] = (
        targetEntry,
        targetFingerprint,
        targetEpoch,
      );
      read.sources[origin.sourceId] = (
        originEntry,
        originFingerprint,
        originEpoch,
      );
      await _validatePersistent(
        evidence,
        expected,
        checkSnapshot: false,
        persisted: read,
      );
    });
    _requireLease(expected);
    epochs[target.sourceId] = evidence.targetEpoch;
    epochs[origin.sourceId] = evidence.originEpoch;
    if (!allowed(evidence)) throw const ContentBlocked();
    return (evidence: evidence, source: source, lease: expected);
  }

  Future<void> validate(
    BookDownloadEvidence evidence, {
    BookDownloadLease? expected,
  }) async {
    await ensureReady();
    final current = expected ?? lease();
    await store.db.transaction(() => _validatePersistent(evidence, current));
    _requireLease(current);
    if (!allowed(evidence)) throw const ContentBlocked();
  }

  /// Shares the source and risk rows among proof checks in one read transaction.
  Future<void> withReadValidation(
    BookDownloadLease expected,
    Future<void> Function(Future<void> Function(BookDownloadEvidence)) read,
  ) async {
    await ensureReady();
    _requireLease(expected);
    await store.db.transaction(() async {
      final persisted = await _persistentRead();
      _requireLease(expected);
      var open = true;
      try {
        await read((evidence) async {
          if (!open) throw StateError('The proof read transaction has ended');
          await _validatePersistent(evidence, expected, persisted: persisted);
        });
      } finally {
        open = false;
      }
    });
    _requireLease(expected);
    if (!ready()) throw const ContentBlocked();
  }

  Future<_PersistentRead> _persistentRead() async => (
    blocked: await store.blockedSources(),
    assessments: (await risks.all()).values,
    sources: <String, (BookSourceEntry, String, int?)>{},
  );

  Future<void> _validatePersistent(
    BookDownloadEvidence evidence,
    BookDownloadLease expected, {
    bool checkSnapshot = true,
    _PersistentRead? persisted,
  }) async {
    _requireLease(expected);
    if (!ready() || (checkSnapshot && !allowed(evidence))) {
      throw const ContentBlocked();
    }
    final read = persisted ?? await _persistentRead();
    for (final side in [
      (
        evidence.target,
        evidence.targetChapter,
        evidence.targetFingerprint,
        evidence.targetEpoch,
      ),
      if (!_sameEndpoints(evidence))
        (
          evidence.origin,
          evidence.originChapter,
          evidence.originFingerprint,
          evidence.originEpoch,
        ),
    ]) {
      final (book, chapter, fingerprint, epoch) = side;
      final sourceId = book.sourceId;
      var source = read.sources[sourceId];
      if (source == null) {
        final entry = await store.source(verified[sourceId], sourceId);
        if (entry == null) {
          throw const ContentBlocked();
        }
        source = read.sources[sourceId] = (
          entry,
          bookDownloadSourceFingerprint(entry.source),
          await store.contentEpoch(sourceId),
        );
      }
      final (entry, currentFingerprint, currentEpoch) = source;
      if (read.blocked.containsKey(sourceId) ||
          !entryAllowed(entry) ||
          entry.source.kind != book.kind ||
          currentFingerprint != fingerprint ||
          currentEpoch != epoch ||
          !bookAllowed(book) ||
          !chapter.titlesAllowed(policy.textAllowed) ||
          _persistedRestriction(entry.source, book, read.assessments)) {
        throw const ContentBlocked();
      }
    }
    _requireLease(expected);
    if (!ready() || (checkSnapshot && !allowed(evidence))) {
      throw const ContentBlocked();
    }
  }

  bool _persistedRestriction(
    BookSource source,
    Book book,
    Iterable<BookSourceAssessment> assessments,
  ) {
    final hosts = {
      source.endpoint.host.toLowerCase(),
      book.uri.host.toLowerCase(),
      ...source.additionalLegadoHosts,
      ...source.mediaHosts.map((host) => host.toLowerCase()),
    };
    for (final risk in assessments) {
      final sameId = risk.sourceId == source.id;
      final sameHost = hosts.contains(risk.host);
      if ((sameId && risk.quarantined) || (sameHost && risk.quarantinedHost)) {
        return true;
      }
      if (policy.filterAdult &&
          ((sameId && risk.adult) || (sameHost && risk.adultHost))) {
        return true;
      }
    }
    return false;
  }

  void dispose() => policy.removeListener(_policyChanged);
}
