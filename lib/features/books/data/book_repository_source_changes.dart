part of 'books_repository.dart';

extension BookSourceCookies on BooksRepository {
  Future<void> setLegadoCookies(BookSourceEntry reviewed, bool enabled) =>
      _setSiteOption(BookSiteOption.cookies, reviewed, enabled);

  Future<void> setLegadoSearchRedirect(
    BookSourceEntry reviewed,
    bool enabled,
  ) => _setSiteOption(BookSiteOption.searchRedirect, reviewed, enabled);

  Future<void> setLegadoReadingQueries(
    BookSourceEntry reviewed,
    bool enabled,
  ) => _setSiteOption(BookSiteOption.readingQueries, reviewed, enabled);

  Future<void> setLegadoBookLookup(BookSourceEntry reviewed, bool enabled) =>
      _setSiteOption(BookSiteOption.bookLookup, reviewed, enabled);

  Future<void> _setSiteOption(
    BookSiteOption option,
    BookSourceEntry reviewed,
    bool enabled,
  ) => _withEvidenceMutation(() async {
    policy.supervision.require(SensitiveOperation.channels);
    await ensureSourceRiskLoaded();
    final current = _sourceAccess.entry(reviewed.source.id);
    if (current == null ||
        bookDownloadSourceFingerprint(current.source) !=
            bookDownloadSourceFingerprint(reviewed.source)) {
      throw const FormatException('书源已变化，请刷新后重试');
    }
    await store.setSiteOption(option, reviewed, enabled, (entry) {
      policy.supervision.require(SensitiveOperation.channels);
      if (closing ||
          !sourceEntryAllowed(entry) ||
          _sourceAccess.blocked(entry.source.id) ||
          enabled &&
              (policy.supervision.enabled || policy.supervision.corrupted)) {
        throw const ContentBlocked();
      }
    });
    await _refreshChangedSources();
  }, sourceConfiguration: true);
}

extension _BookRepositorySourceChanges on BooksRepository {
  Future<void> _restoreDefaultSources(BookKind kind) async {
    policy.supervision.require(SensitiveOperation.channels);
    await ensureSourceRiskLoaded();
    await _sourceEditor.restoreDefaults(kind, await _builtins);
    await _refreshChangedSources();
  }

  Future<void> _saveSource(
    BookSource source,
    Map<String, Object?> updates, {
    void Function()? validate,
  }) async {
    validate?.call();
    policy.supervision.require(SensitiveOperation.channels);
    await ensureSourceRiskLoaded();
    final retainedEvidence = await _sourceEditor.save(
      source,
      updates,
      builtin: _verifiedSources[source.id],
      validate: validate,
    );
    if (retainedEvidence != null) {
      _sourceAccess.rememberAssessment(retainedEvidence);
    }
    if (BookSourceEditor.changesConfiguration(updates)) {
      await _refreshChangedSources();
      if (updates.containsKey('group') || updates.containsKey('source')) {
        policy.refresh();
      }
    }
  }

  Future<void> _setSourcesEnabled(
    BookKind kind,
    Set<String> ids,
    bool enabled, {
    List<BookSourceEntry>? reviewed,
  }) async {
    final changed = await _sourceEditor.setEnabled(
      () => sources(kind),
      ids,
      enabled,
      reviewed: reviewed,
    );
    if (changed) await _refreshChangedSources();
  }

  Future<void> _blockSource(BookSource source) async {
    await ensureSourceRiskLoaded();
    await _sourceEditor.block(source);
    // Publish the committed restriction before rebuilding the full snapshot,
    // so an active offline player pauses as soon as the blacklist changes.
    _sourceAccess.block(source.id);
    policy.refresh();
    await refreshSourceRisks();
    policy.refresh();
  }

  Future<bool> _blocked(String id) async =>
      (await store.blockedSources()).containsKey(id);

  Future<void> _unblockSource(String id) async {
    await _sourceEditor.unblock(id);
    _sourceAccess.invalidate();
    await refreshSourceRisks();
    policy.refresh();
  }

  void _requireSubscriptionAccess() {
    policy.supervision.require(SensitiveOperation.channels);
    if (policy.supervision.enabled || policy.supervision.corrupted) {
      throw const ContentBlocked();
    }
  }

  Future<({BookSourceImport parsed, BookImportChanges changes})> _subscribe(
    String address,
    CancellationToken token,
    BookKind kind, {
    required bool refreshAlternate,
  }) async {
    _requireSubscriptionAccess();
    final uri = bookSourceLink(address);
    final file = kind == BookKind.text ? LegadoPackage.match(uri) : null;
    // Use the location explicitly selected by the user for this request
    // only. Keep ownership, refresh lock and bookmark on the original URL.
    final owner = refreshAlternate
        ? LegadoPackage.alternateSubscription(uri)
        : uri;
    if (owner == null || (refreshAlternate && file == null)) {
      throw const FormatException('仅内置书源和订阅源支持切换下载地址刷新');
    }
    final id = bookSubscriptionId(owner);
    final locks = {id, if (refreshAlternate) bookSubscriptionId(uri)};
    if (locks.any(_refreshingSubscriptions.contains)) {
      throw const FormatException('此订阅正在刷新');
    }
    _refreshingSubscriptions.addAll(locks);
    try {
      Future<void> checkOwner() async {
        if (!refreshAlternate) return;
        final links = await subscriptions();
        token.check();
        _requireSubscriptionAccess();
        if (!links.any((link) => link.url == owner) ||
            links.any((link) => link.url == uri)) {
          throw const FormatException('订阅已发生变化，请重新选择');
        }
      }

      await checkOwner();
      final input = await BookSourceDocuments(client.network, (host) {
        _requireSubscriptionAccess();
        return policy.textAllowed(host) &&
            !(policy.filterAdult && knownAdultHost(host));
      }).load(uri, token);
      token.check();
      final all = await parseBookSourcesOffThread(
        input,
        stageSearchSites: kind == BookKind.text,
      );
      final parsed = file == null ? all : _novelPackage(file, all);
      token.check();
      if (parsed.sources.isEmpty) {
        throw FormatException('没有可导入来源${parsed.issueSummary}');
      }
      await checkOwner();
      final changes = await importSources(
        parsed.sources,
        subscription: owner,
        token: token,
      );
      return (parsed: parsed, changes: changes);
    } finally {
      _refreshingSubscriptions.removeAll(locks);
    }
  }

  BookSourceImport _novelPackage(LegadoPackage file, BookSourceImport all) {
    if (file.kind == LegadoPackageKind.speech) {
      throw const FormatException('请从在线朗读引擎中加载音色');
    }
    final samples = all.sources
        .where(
          (source) =>
              source.kind == BookKind.text &&
              source.legado != null &&
              (file.kind == LegadoPackageKind.rss
                  ? source.format == BookFormat.feed
                  : source.format == BookFormat.html),
        )
        .toList();
    final omitted = all.sources.length - samples.length;
    return BookSourceImport(samples, all.duplicates, {
      ...all.issues,
      if (omitted > 0) '非本类来源': omitted,
    });
  }

  Future<BookImportChanges> _importSources(
    List<BookSource> incoming, {
    Uri? subscription,
    CancellationToken? token,
    bool fromCatalog = false,
    String? catalogRevision,
    bool? catalogAdultFilter,
  }) async {
    policy.supervision.require(SensitiveOperation.channels);
    await ensureSourceRiskLoaded();
    final result =
        await BookSourceImporter(
          store: store,
          policy: policy,
          sourceAllowed: sourceAllowed,
          adultAssessed: _sourceAccess.adultAssessed,
          assessAdult: (source) => riskStore.addEvidence(
            source,
            adult: true,
            quarantine: false,
            rootPageEvidence: false,
          ),
        ).importSources(
          incoming,
          builtins: await _builtins,
          subscription: subscription,
          token: token,
          fromCatalog: fromCatalog,
          catalogRevision: catalogRevision,
          catalogAdultFilter: catalogAdultFilter,
        );
    for (final assessment in result.assessments) {
      _sourceAccess.rememberAssessment(assessment);
    }
    final changes = result.changes;
    if (changes.added > 0 || changes.updated > 0) {
      _sourceAccess.invalidate(unload: true);
      _sourceRiskChanges.value++;
      await refreshSourceRisks();
      _sourceRiskChanges.value++;
      policy.refresh();
    }
    if (result.assessments.isNotEmpty || result.recoveredQuarantine) {
      policy.refresh();
    }
    return changes;
  }

  Future<void> _removeSource(BookSource source) async {
    policy.supervision.require(SensitiveOperation.channels);
    await ensureSourceRiskLoaded();
    final retainedEvidence = await _sourceEditor.remove(
      source,
      builtin: _verifiedSources[source.id],
    );
    if (retainedEvidence != null) {
      _sourceAccess.rememberAssessment(retainedEvidence);
    }
    await _refreshChangedSources();
    policy.refresh();
  }
}
