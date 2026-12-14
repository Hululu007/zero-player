part of 'books_repository.dart';

extension _BookRepositorySourceAccess on BooksRepository {
  Future<void> _refreshSourceRisks(
    int generation,
    List<BookSource> builtins,
  ) async {
    final entries = await store.sources(builtins, includeRetired: true);
    await store.observeTrackedSources(entries);
    final assessments = await riskStore.all();
    final contentEpochs = await store.contentEpochs();
    final blocked = await store.blockedSources();
    final bookEvidence = await _bookPolicyEvidenceStore.load();
    final beforePublish = beforeSourceRiskPublishForTesting;
    if (beforePublish != null) await beforePublish();
    if (closing) return;
    // Source findings and reviewed work evidence share this reload barrier.
    if (!_sourceAccess.publish(
      generation: generation,
      entries: entries,
      assessments: assessments,
      blocked: blocked.keys,
    )) {
      return refreshSourceRisks();
    }
    _contentEpochs
      ..clear()
      ..addAll(contentEpochs);
    _bookPolicy.mergeLoaded(bookEvidence);
  }

  Future<void> _markSourceRisk(
    BookSource source, {
    required bool adult,
    required bool quarantine,
  }) async {
    if (!adult && !quarantine) throw const FormatException('没有可保存的风险证据');
    _requireSubscriptionAccess();
    await ensureSourceRiskLoaded();
    late BookSourceAssessment assessment;
    await store.db.atomic(() async {
      _requireSubscriptionAccess();
      final current = await store.source(
        _verifiedSources[source.id],
        source.id,
      );
      if (current == null ||
          jsonEncode(current.source.toJson()) != jsonEncode(source.toJson())) {
        throw const FormatException('来源规则已变化，请重新检测');
      }
      assessment = await riskStore.addEvidence(
        source,
        adult: adult,
        quarantine: quarantine,
        rootPageEvidence: true,
      );
      _requireSubscriptionAccess();
    }, tables: {'app_meta'});
    _sourceAccess.rememberAssessment(assessment);
    policy.refresh();
  }

  bool _bookPolicyAllowed(Book book) {
    if (!_sourceAccess.loaded && book.sourceId != 'local') return false;
    final verified = _verifiedSources[book.sourceId];
    final sourceEntry = _sourceAccess.entry(book.sourceId);
    final ruleSource = sourceEntry?.source ?? verified;
    final restrictedBookAddress =
        policy.filterAdult &&
        ruleSource != null &&
        bookDiscoveryStaticBookDenied(
          ruleSource,
          book,
          [
            ...?ruleSource.legado?.categories,
            ...ruleSource.discoveryCategories,
          ].where((category) => !bookCategoryAllowed(policy, category)),
        );
    return _sourceAccess.kindAllowed(book.kind) &&
        (book.kind != BookKind.comic ||
            book.sourceId == 'local' ||
            (sourceEntry != null && comicAccess.allowed(sourceEntry.source))) &&
        !restrictedBookAddress &&
        !_sourceAccess.blocked(book.sourceId) &&
        !(sourceEntry == null && quarantinedBookSourceId(book.sourceId)) &&
        !(sourceEntry != null &&
            quarantinedBookSourceId(book.sourceId) &&
            book.uri.host.toLowerCase() !=
                sourceEntry.source.endpoint.host.toLowerCase()) &&
        !(policy.filterAdult &&
            sourceEntry == null &&
            verified == null &&
            book.sourceId != 'local' &&
            book.sourceId != qidianRecommendationId) &&
        !quarantinedBookHost(book.uri.host) &&
        !_sourceAccess.assessedQuarantined(book.sourceId, book.uri.host) &&
        (sourceEntry == null || _sourceAccess.entryAllowed(sourceEntry)) &&
        (book.kind != BookKind.text ||
            !BookSourceAccess.retiredNewsHost(book.uri.host)) &&
        (!policy.supervision.enabled ||
            (verified != null && _sourceAccess.sourceAllowed(verified))) &&
        !(policy.filterAdult &&
            (knownAdultHost(book.uri.host) ||
                adultBookHost(book.uri.host) ||
                adultBundledSourceId(book.sourceId) ||
                _sourceAccess.assessedAdult(book.sourceId, book.uri.host))) &&
        _bookPolicy.allows(book);
  }

  Future<BookSource> _active(Book book) async {
    if (!bookAllowed(book)) throw const ContentBlocked();
    return _enabledSource(book.kind, book.sourceId);
  }

  Future<BookSource> _enabledSource(BookKind kind, String id) async {
    await ensureSourceRiskLoaded();
    await _builtins;
    if (await _blocked(id)) throw const ContentBlocked();
    final entry = await store.source(_verifiedSources[id], id);
    if (entry == null || !entry.enabled || entry.source.kind != kind) {
      throw const FormatException('请先启用该来源');
    }
    if (!comicAccess.allowed(entry.source)) {
      throw const ContentBlocked('漫画渠道未通过监管授权，仅新人漫画可直接启用');
    }
    if (!sourceEntryAllowed(entry)) {
      throw const ContentBlocked();
    }
    return entry.source;
  }
}
