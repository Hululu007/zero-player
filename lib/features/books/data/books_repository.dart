import 'dart:async';
import '../application/book_reading_assistant.dart';
import '../application/book_configured_speech.dart';
import '../application/book_model_transport.dart';
import '../application/reader_local_speech.dart';
import '../application/reader_offline_speech.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../../core/channel_profile.dart';
import '../../../core/network/cancellation_token.dart';
import '../../../core/network/document_client.dart';
import '../../../core/network/header_policy.dart';
import '../../../core/network/media_http_client.dart';
import '../../../core/network/windows_public_https_route.dart';
import '../../../core/network/request_scheduler.dart';
import '../../settings/domain/book_parallelism.dart';
import '../../../core/network/source_certificate.dart';
import '../../../core/persistence/app_database.dart';
import '../../../media/gateway/offline_server.dart';
import '../../settings/data/model_scene_bindings.dart';
import '../../supervision/application/content_policy.dart';
import '../../supervision/application/external_sharing_policy.dart';
import '../../supervision/domain/adult_source_evidence.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../application/book_category_policy.dart';
import '../domain/book.dart';
import '../domain/book_search.dart';
import '../domain/legado_packages.dart';
import '../domain/book_source_risk.dart';
import '../domain/legado_source.dart';
import 'aoaostar_book_catalog.dart';
import 'audiobook_files.dart';
import 'book_client.dart';
import 'book_request_limits.dart';
import 'book_txt_volumes.dart';
import 'book_chapter_policy.dart';
import 'book_reading_cleanup.dart';
import 'reader_fonts.dart';
import 'book_comic_access.dart';
import 'book_cover_cache.dart';
import 'book_manga_website.dart';
import 'book_download_evidence.dart';
import 'book_download_guard.dart';
import 'book_download_source_health.dart';
import 'book_download_retry.dart' show waitForBookSource;
import 'book_latest_aggregation.dart';
import 'book_discovery_paging.dart';
import 'book_import.dart';
import 'book_builtin_domain_updates.dart';
import 'book_image_payload.dart';
import 'book_resource_limits.dart';
import 'book_mixed_content.dart';
import 'book_policy_evidence.dart';
import 'book_policy_tracker.dart';
import 'book_request_guard.dart';
import 'book_site_check.dart';
import 'book_site_inspection.dart';
import 'book_site_revision.dart';
import 'book_source_risk_store.dart';
import 'book_source_access.dart';
import 'book_source_editor.dart';
import 'book_source_links.dart';
import 'book_source_import_plan.dart';
import 'book_source_importer.dart';
import 'book_store.dart';
import 'book_catalog_rebuild.dart';
import 'book_catalog_window.dart';
import 'local_book_library.dart';
import 'legado/legado_encoding.dart';
import 'legado/legado_client.dart'
    show LegadoBookLookup, LegadoCatalogPages, LegadoDetailPage, LegadoPageSink;
import 'legado/legado_content_batch.dart';
import 'book_legado_cache.dart';
import 'legado/legado_cookies.dart';
import 'legado/legado_memory.dart';
import 'qidian_catalog.dart';
import 'ximalaya_audio_client.dart';

export 'book_source_import_plan.dart' show BookImportChanges;

part 'book_comic_download.dart';
part 'book_chapter_download.dart';
part 'book_legado_batch.dart';
part 'book_direct_text.dart';
part 'book_repository_discovery.dart';
part 'book_repository_certificates.dart';
part 'book_repository_builtin_catalog.dart';
part 'book_repository_editions.dart';
part 'book_repository_mutations.dart';
part 'book_repository_media_access.dart';
part 'book_repository_policy_review.dart';
part 'book_repository_request_policy.dart';
part 'book_repository_lookup.dart';
part 'book_repository_probe.dart';
part 'book_repository_text.dart';
part 'book_repository_site_checks.dart';
part 'book_repository_site_lease.dart';
part 'book_repository_shutdown.dart';
part 'book_site_observed_sources.dart';
part 'book_supervised_site_scan.dart';
part 'book_repository_source_access.dart';
part 'book_repository_source_changes.dart';

typedef BookEdition = ({Book book, List<BookChapter> chapters});
typedef VerifiedBookEdition = ({
  BookEdition edition,
  bool Function() isCurrent,
});
typedef BookEditionUpdate = ({
  BookSourceEntry? source,
  BookEdition? edition,
  int completed,
  int total,
  int eligible,
  bool failed,
});

final class BooksRepository {
  BooksRepository(
    AppDatabase db,
    Directory root,
    OfflineServer offline,
    this.policy,
    Future<void> Function(File, CancellationToken, String) validateAudio, {
    this.parallelismProvider,
    int coverCacheMiB = 32,
    this.allowAggregateCertificateExceptions,
    this.downloadText,
    this.readingAssistant,
    this.configuredAssistant,
    this.modelBindings,
    this.modelSharingPolicy,
    this.readerSpeech,
    this.onReaderOpened,
    LocalBookSpeechProvider? localSpeechProvider,
    LocalSpeechSynthesis? modelSpeechSynthesis,
    BookModelTransport? modelTransport,
    Future<int> Function()? localSpeechFreeSpace,
    RemoveLinkedDocument? removeLinkedLocalDocument,
    HoldLocalDocument? holdLocalDocument,
    Iterable<BookKind> activeKinds = BookKind.values,
  }) : _activeKinds = Set.unmodifiable(activeKinds),
       store = BookStore(db, applyChannelProfile: true),
       riskStore = BookSourceRiskStore(db),
       coverCache = BookCoverCache(
         Directory(p.join(root.path, 'book_covers')),
         maxMiB: coverCacheMiB,
       ) {
    speechCache = ReaderSpeechCache(store, freeSpace: localSpeechFreeSpace);
    readerLocalSpeech = localSpeechProvider == null
        ? null
        : ReaderLocalSpeechCache.shared(speechCache, localSpeechProvider);
    configuredSpeech =
        modelBindings == null ||
            modelSharingPolicy == null ||
            readerSpeech == null
        ? null
        : BookConfiguredSpeech(
            speechCache,
            synthesize: modelSpeechSynthesis,
            transport: modelTransport,
          );
    localBooks = LocalBookLibrary(
      store: store,
      documents: Directory(p.join(root.path, 'book_documents')),
      policy: policy,
      bookAllowed: bookAllowed,
      removeLinkedDocument: removeLinkedLocalDocument,
      holdDocument: holdLocalDocument,
    );
    audioFiles = AudiobookFiles(
      Directory(p.join(root.path, 'book_audio')),
      client,
      offline,
      validateAudio,
    );
    _coverSupervisionRestricted =
        policy.supervision.enabled || policy.supervision.corrupted;
    _coverAdultRestricted = policy.filterAdult;
    policy.addListener(_coverPolicyChanged);
    _discoveryPolicySnapshot = bookSitePolicySnapshot(policy);
    policy.addListener(_discoveryPolicyChanged);
    _bookPolicy = BookPolicyTracker(
      policy: policy,
      store: _bookPolicyEvidenceStore,
    );
    _sourceRiskChanges.addListener(_discoveryRiskChanged);
  }

  final BookReadingAssistant? readingAssistant;
  final BookConfiguredAssistant? configuredAssistant;
  final ModelSceneBindings? modelBindings;
  final ExternalSharingPolicy Function()? modelSharingPolicy;
  final ReaderOfflineSpeech Function()? readerSpeech;
  final void Function(ReaderSpeechLocation?)? onReaderOpened;
  late final ReaderLocalSpeechCache? readerLocalSpeech;
  late final ReaderSpeechCache speechCache;
  late final BookConfiguredSpeech? configuredSpeech;

  late final LocalBookLibrary localBooks;
  Directory get documents => localBooks.documents;
  Future<String> localDocumentFormat(Book book) =>
      localBooks.documentFormat(book);
  File documentFile(Book book, String extension) =>
      localBooks.documentFile(book, extension);
  final BookStore store;
  final BookSourceRiskStore riskStore;
  late final _sourceEditor = BookSourceEditor(
    store: store,
    risks: riskStore,
    policy: policy,
    sourceAllowed: sourceAllowed,
    comicAllowed: comicAccess.allowed,
  );
  final _sourceRiskChanges = ValueNotifier<int>(0);
  final _moduleChanges = ValueNotifier<int>(0);
  Set<BookKind> _activeKinds;
  late final _allRiskChanges = Listenable.merge([
    _sourceRiskChanges,
    _bookPolicy.changes,
    _moduleChanges,
  ]);
  final _discoveryTokens = <CancellationToken, BookKind>{};
  final _moduleTokens = <CancellationToken, BookKind>{};
  final _chapterModelWork = <Completer<void>>{};
  final _discoveryCursors = <String, _DiscoveryCursor>{};
  late String _discoveryPolicySnapshot;
  int _discoveryRevision = 0;
  Listenable get sourceRiskChanges => _allRiskChanges;
  Listenable get moduleChanges => _moduleChanges;
  Listenable get sourceConfigurationChanges => _sourceRiskChanges;
  Listenable get bookPolicyChanges => _bookPolicy.changes;
  Listenable get bookObservationChanges => _bookPolicy.observationChanges;
  bool get sourceRisksReady => _sourceAccess.ready;
  bool get sourceRisksSuspended => _sourceAccess.suspended;
  bool get sourceRiskMutationPending =>
      _evidenceMutations > 0 || _evidenceClosing;
  bool get closing => _evidenceClosing;
  int get sourceConfigurationRevision => _sourceConfigurationRevision;
  bool get sourceConfigurationChanging => _sourceConfigurationMutations != 0;
  final BookCoverCache coverCache;
  final ContentPolicy policy;
  late final chapterPolicy = BookChapterPolicy(store, policy);
  late final readingCleanup = BookReadingCleanup(store);
  late final readerFonts = ReaderFontStore(
    Directory(p.join(documents.parent.path, 'reader_fonts')),
    client.network,
  );
  late final comicAccess = BookComicAccess(store, policy);
  late bool _coverSupervisionRestricted;
  late bool _coverAdultRestricted;

  void _coverPolicyChanged() {
    final supervisionRestricted =
        policy.supervision.enabled || policy.supervision.corrupted;
    final adultRestricted = policy.filterAdult;
    if ((supervisionRestricted && !_coverSupervisionRestricted) ||
        (adultRestricted && !_coverAdultRestricted)) {
      unawaited(coverCache.clear().onError((Object _, StackTrace _) {}));
    }
    _coverSupervisionRestricted = supervisionRestricted;
    _coverAdultRestricted = adultRestricted;
  }

  final BookParallelism Function()? parallelismProvider;
  BookParallelism get parallelism =>
      parallelismProvider?.call() ?? const BookParallelism();
  late final _requests = RequestScheduler(
    globalLimit: 28,
    playbackReserve: 2,
    backgroundLimit: 20,
    originLimitProvider: () => parallelism[BookPool.origin],
  );
  late final MediaHttpClient _http = MediaHttpClient(
    maxConnectionsPerHost: BookPool.origin.maximum,
    scheduler: _requests,
    allowLegacyQueryEncoding: true,
    publicHttpsRoute: WindowsPublicHttpsRoute(const {
      'www.yymanhua.com',
      'image.yymanhua.com',
      'cover.yymanhua.com',
      'www.xmanhua.com',
      'image.xmanhua.com',
      'cover.xmanhua.com',
    }).connect,
  );
  @visibleForTesting
  final Future<String> Function(
    BookSource,
    Book,
    BookChapter,
    CancellationToken,
  )?
  downloadText;
  final bool Function()? allowAggregateCertificateExceptions;
  final _directText = <String, _DirectTextLinks>{};
  final _bookPages = _BookPageResponses();
  late final _scriptMemory = LegadoMemory(
    storage: (source) =>
        BookLegadoCache(store.db, source, bookSitePolicySnapshot(policy)),
  );
  late final _pacing = BookRequestLimits(read: store.read, write: store.write);
  late final client = BookClient(
    _pacing.attach(DocumentClient(_http, sourceCertificates: true)),
    parallelismProvider: () => parallelism,
    allowLegadoPage: _allowLegadoPage,
    allowLegadoChapter: (source, uri) =>
        source.legado?.chapterSite?.accepts(uri) == true &&
        _allowLegadoPage(source, source.endpoint) &&
        novelServiceAllowed(uri.host) &&
        !_restrictedBookTarget(source, uri, null),
    scriptMemory: _legadoMemory,
    siteCookies: _legadoCookies,
    readingApproval: _readingQueryApproval,
    bookLocation: _bookLocation,
    onTextDownload: (source, book, links) {
      _directText.remove(book.id);
      if (links.isEmpty || store.vault.isPrivate(book.id)) return;
      if (_directText.length >= 48) _directText.remove(_directText.keys.first);
      _directText[book.id] = (
        links: List.unmodifiable(links),
        fingerprint: bookDownloadSourceFingerprint(source),
        lease: downloadGuard.lease(),
      );
    },
  );
  late final qidian = QidianCatalog(
    DocumentClient(_http),
    policy,
    store.db,
    moduleEnabled: () => _activeKinds.contains(BookKind.text),
    requestScope: <T>(token, action) =>
        _withModuleRequest(BookKind.text, token, action),
  );
  late final AudiobookFiles audioFiles;
  late final Future<List<BookSource>> _builtins = _loadBuiltins();
  Future<void>? _siteObservation;
  int _siteObservationRestoreRevision = 0;
  @visibleForTesting
  Future<void> Function()? beforeSiteObservationTransactionForTesting;
  @visibleForTesting
  Future<void> Function()? afterSiteObservationWriteForTesting;
  final _verifiedSources = <String, BookSource>{};
  late final _sourceAccess = BookSourceAccess(policy);
  final _contentEpochs = <String, int>{};
  late final _bookPolicyEvidenceStore = BookPolicyEvidenceStore(store.db);
  late final BookPolicyTracker _bookPolicy;
  Future<void>? _riskLoading;
  final _sourceRiskReloads = <Completer<void>>{};
  @visibleForTesting
  Future<void> Function()? beforeSourceRiskPublishForTesting;
  int _sourceConfigurationRevision = 0, _sourceConfigurationMutations = 0;
  final _refreshingSubscriptions = <String>{};
  Future<void>? _seeding;
  int _evidenceMutations = 0;
  bool _evidenceClosing = false;
  Future<void>? _closing;
  final _pendingEvidenceMutations = <Completer<void>>{};
  _SiteScanLease? _siteScanLease;
  final _supervisedScans = <CancellationToken>{};
  final _supervisedScanDone = <Completer<void>>{};
  @visibleForTesting
  Future<void> Function()? beforeEvidenceMutationForTesting;
  @visibleForTesting
  Future<void> Function()? afterSiteRiskWriteForTesting;
  @visibleForTesting
  Future<void> Function()? afterSiteRiskCommitForTesting;
  @visibleForTesting
  Future<void> Function()? afterBookPolicyCommitForTesting;
  @visibleForTesting
  Future<void> Function()? beforeBookPolicyReviewWriteForTesting;
  @visibleForTesting
  Future<void> Function()? afterBookPolicyReviewWriteForTesting;
  @visibleForTesting
  Future<void> Function()? afterBookPolicyReviewCommitForTesting;
  @visibleForTesting
  Future<void> Function()? beforeBookPolicyReviewRegistrationForTesting;
  @visibleForTesting
  void Function()? afterBookPolicyReviewRegistrationForTesting;
  @visibleForTesting
  int pendingBookPolicyObservationsForTesting(String id) =>
      _bookPolicy.pendingCount(id);

  BookDownloadGuard? _downloadGuard;
  BookDownloadGuard get downloadGuard => _downloadGuard ??= BookDownloadGuard(
    store: store,
    risks: riskStore,
    policy: policy,
    sourceEntry: _sourceAccess.entry,
    verified: _verifiedSources,
    epochs: _contentEpochs,
    ready: () =>
        sourceRisksReady && !_evidenceClosing && _evidenceMutations == 0,
    bookAllowed: bookAllowed,
    entryAllowed: sourceEntryAllowed,
    generation: () => _sourceAccess.generation,
    bookPolicyGeneration: () => _bookPolicy.generation,
    ensureReady: ensureSourceRiskLoaded,
  );

  Future<void> ensureCatalog() async {
    if (closing || policy.supervision.enabled || policy.supervision.corrupted) {
      return;
    }
    final running = _seeding ??= _seedCatalog();
    try {
      await running;
    } finally {
      if (identical(_seeding, running)) _seeding = null;
    }
  }

  /// Load source metadata before exposing saved works or offline chapters.
  /// Source assessments are separate records and survive removal of a source.
  Future<void> ensureSourceRiskLoaded() async {
    if (closing) throw const RequestCancelled();
    if (store.db.hasActiveTransaction &&
        (!_sourceAccess.loaded || !comicAccess.loaded)) {
      // A reload can need the same database connection held by this transaction.
      throw const ContentBlocked('书源校验正在更新，请重试');
    }
    if (!comicAccess.loaded) await comicAccess.load();
    if (closing) throw const RequestCancelled();
    if (_sourceAccess.suspended) throw const ContentBlocked();
    if (_sourceAccess.loaded) return;
    final pending = _riskLoading ??= refreshSourceRisks();
    try {
      await pending;
    } finally {
      if (identical(_riskLoading, pending)) _riskLoading = null;
    }
    if (closing) throw const RequestCancelled();
  }

  Future<void> refreshSourceRisks() async {
    // Committed source mutations also refresh this in-memory snapshot. They
    // can finish successfully during shutdown without rebuilding the cache.
    if (closing) return;
    final generation = _sourceAccess.beginReload();
    final builtins = await _builtins;
    if (closing) return;
    final done = Completer<void>();
    _sourceRiskReloads.add(done);
    try {
      await _refreshSourceRisks(generation, builtins);
    } finally {
      _sourceRiskReloads.remove(done);
      done.complete();
    }
  }

  void suspendSourceRisks() {
    _sourceConfigurationRevision++;
    _siteObservationRestoreRevision++;
    _siteObservation = null;
    _sourceAccess.suspend();
    _sourceRiskChanges.value++;
  }

  Future<void> resumeSourceRisks() async {
    if (closing) throw const RequestCancelled();
    _sourceAccess.resume();
    try {
      await refreshSourceRisks();
    } finally {
      if (!_evidenceClosing) {
        _sourceRiskChanges.value++;
        unawaited(
          ensureSiteObservations().catchError((Object error, StackTrace _) {
            if (error is! RequestCancelled) {
              debugPrint('书源抽查版本初始化未完成: ${error.runtimeType}');
            }
          }),
        );
      }
    }
  }

  /// Called only for independently supported adult or site-mismatch evidence.
  /// The observed root host applies across kinds and IDs, never sibling hosts.
  /// A successful health check cannot remove this persistent assessment.
  Future<void> markSourceRisk(
    BookSource source, {
    bool adult = false,
    bool quarantine = false,
  }) => _withEvidenceMutation(
    () => _markSourceRisk(source, adult: adult, quarantine: quarantine),
  );

  /// Risk review is separate from ordinary source lists, which hide the source.
  /// Content policy also applies to the review list itself.
  Future<List<BookSourceRiskEntry>> sourceRiskEntries() async {
    _requireSubscriptionAccess();
    await ensureSourceRiskLoaded();
    final result = _sourceAccess.riskEntries();
    _requireSubscriptionAccess();
    return result;
  }

  /// Revalidate a displayed review against current evidence and policy.
  bool sourceRiskEntryAllowed(BookSourceRiskEntry entry) =>
      _sourceAccess.riskEntryAllowed(entry);

  /// Explicit manual review is required. A stale review cannot clear a newer
  /// finding, and a bundled fixed quarantine cannot be cleared here.
  Future<void> clearSourceRisk(BookSourceRiskEntry entry) async {
    _requireSubscriptionAccess();
    // A review invalidates every older homepage sample, including results
    // shared by several source IDs for the same host.
    await _withEvidenceMutation(
      () => _clearSourceRisk(entry),
      sourceConfiguration: true,
    );
  }

  void setActiveKinds(Set<BookKind> kinds) {
    if (closing || setEquals(_activeKinds, kinds)) return;
    _activeKinds = Set.unmodifiable(kinds);
    _discoveryCursors.removeWhere((_, cursor) => !kinds.contains(cursor.kind));
    for (final entry in [
      ..._discoveryTokens.entries,
      ..._moduleTokens.entries,
    ]) {
      if (!kinds.contains(entry.value)) entry.key.cancel();
    }
    final siteScan = _siteScanLease;
    if (siteScan != null && !kinds.containsAll(siteScan.kinds)) {
      siteScan.token.cancel();
    }
    _moduleChanges.value++;
  }

  bool kindAllowed(BookKind kind) =>
      _activeKinds.contains(kind) && _sourceAccess.kindAllowed(kind);
  bool sourceAllowed(BookSource source) =>
      _activeKinds.contains(source.kind) && _sourceAccess.sourceAllowed(source);

  /// Evaluate both source metadata and the user's stored group at display time.
  bool sourceEntryAllowed(BookSourceEntry entry) =>
      _activeKinds.contains(entry.source.kind) &&
      _sourceAccess.entryAllowed(entry);

  /// Live findings also affect the category of an already visible source.
  bool sourceAssessedAdult(BookSource source) =>
      _sourceAccess.assessedAdult(source.id, source.endpoint.host) ||
      source.mediaHosts.any(
        (host) => _sourceAccess.assessedAdult(source.id, host),
      );

  bool bookAllowed(Book book) =>
      _activeKinds.contains(book.kind) && _bookPolicyAllowed(book);

  /// Shared publication documents follow the same local content rules.
  bool localBookPolicyAllowed(Book book) =>
      book.sourceId == 'local' && _bookPolicyAllowed(book);

  Future<List<BookSourceEntry>> sources(
    BookKind kind, {
    bool enabledOnly = false,
    BookSourceRowCache? rowCache,
  }) async {
    if (!_activeKinds.contains(kind)) return const [];
    await ensureSourceRiskLoaded();
    if (closing) throw const RequestCancelled();
    final blocked = await store.blockedSources();
    final builtins = await _builtins;
    if (closing) throw const RequestCancelled();
    final entries = await store.sources(
      builtins,
      enabledOnly: enabledOnly,
      rowCache: rowCache,
    );
    if (closing) throw const RequestCancelled();
    return entries
        .where(
          (entry) =>
              entry.source.kind == kind &&
              !supersededBundledBookSource(entry) &&
              !blocked.containsKey(entry.source.id) &&
              (!enabledOnly || comicAccess.allowed(entry.source)) &&
              sourceEntryAllowed(entry),
        )
        .map(
          (entry) => comicAccess.allowed(entry.source)
              ? entry
              : BookSourceEntry(
                  entry.source,
                  false,
                  entry.favorite,
                  entry.group,
                  entry.health,
                  entry.checkedAt,
                  subscriptionId: entry.subscriptionId,
                  fromCatalog: entry.fromCatalog,
                ),
        )
        .toList();
  }

  Future<BookSourceEntry?> sourceEntry(BookKind kind, String id) async {
    await ensureSourceRiskLoaded();
    await _builtins;
    if (await _blocked(id)) return null;
    final entry = await store.source(_verifiedSources[id], id);
    if (entry == null ||
        entry.source.kind != kind ||
        !sourceEntryAllowed(entry)) {
      return null;
    }
    return entry;
  }

  Future<List<LegadoCategory>> categories(
    BookKind kind,
    String sourceId,
    CancellationToken token, {
    SourceCertificateFailure? temporaryCertificate,
  }) => _certificateRequest(
    sourceId,
    temporaryCertificate,
    () => _discoveryCategories(kind, sourceId, token),
  );

  Future<BookDiscoveryPage> discover(
    BookKind kind,
    String sourceId,
    CancellationToken token, {
    LegadoCategory? category,
    int page = 1,
    String? cursor,
    SourceCertificateFailure? temporaryCertificate,
  }) => _certificateRequest(
    sourceId,
    temporaryCertificate,
    () => _discoverPage(
      kind,
      sourceId,
      token,
      category: category,
      page: page,
      cursor: cursor,
    ),
  );

  Future<void> restoreDefaultSources(BookKind kind) => _withEvidenceMutation(
    () => _restoreDefaultSources(kind),
    sourceConfiguration: true,
  );

  Future<void> saveSource(BookSource source, Map<String, Object?> updates) =>
      BookSourceEditor.changesConfiguration(updates)
      ? _withEvidenceMutation(
          () => _saveSource(source, updates),
          sourceConfiguration: true,
        )
      : _saveSource(source, updates);

  Future<void> setSourcesEnabled(
    BookKind kind,
    Set<String> ids,
    bool enabled, {
    List<BookSourceEntry>? reviewed,
  }) => _withEvidenceMutation(
    () => _setSourcesEnabled(kind, ids, enabled, reviewed: reviewed),
    sourceConfiguration: true,
  );

  Future<void> authorizeAndEnableComics(List<BookSource> selection) =>
      _authorizeAndEnableComics(selection);

  Future<void> blockSource(BookSource source) => _withEvidenceMutation(
    () => _blockSource(source),
    sourceConfiguration: true,
  );

  Future<void> unblockSource(String id) => _withEvidenceMutation(
    () => _unblockSource(id),
    sourceConfiguration: true,
  );

  Future<({BookSourceImport parsed, BookImportChanges changes})> subscribe(
    String address,
    CancellationToken token, {
    BookKind kind = BookKind.text,
    bool refreshAlternate = false,
  }) => _withModuleRequest(
    kind,
    token,
    (active) =>
        _subscribe(address, active, kind, refreshAlternate: refreshAlternate),
  );

  Future<List<BookSourceSubscription>> subscriptions() async {
    if (policy.supervision.enabled || policy.supervision.corrupted) return [];
    return (await store.subscriptions())
        .where(
          (entry) =>
              policy.textAllowed(entry.url.host) &&
              !(policy.filterAdult && knownAdultHost(entry.url.host)),
        )
        .toList();
  }

  Future<({BookSourceImport parsed, BookImportChanges changes})> importCatalog(
    AoaoStarBookCatalog catalog,
    CancellationToken token, {
    String? packId,
  }) async {
    _requireSubscriptionAccess();
    token.check();
    final parsed = await catalog.read(packId: packId);
    token.check();
    final changes = await importSources(
      parsed.sources,
      fromCatalog: true,
      token: token,
    );
    return (parsed: parsed, changes: changes);
  }

  Future<void> removeSubscription(BookSourceSubscription entry) async {
    _requireSubscriptionAccess();
    if (_refreshingSubscriptions.contains(entry.id)) {
      throw const FormatException('请先完成订阅刷新');
    }
    await store.deleteSubscription(entry);
  }

  Future<BookImportChanges> importSources(
    List<BookSource> incoming, {
    Uri? subscription,
    CancellationToken? token,
    bool fromCatalog = false,
    String? catalogRevision,
    bool? catalogAdultFilter,
  }) => _withEvidenceMutation(
    () => _importSources(
      incoming,
      subscription: subscription,
      token: token,
      fromCatalog: fromCatalog,
      catalogRevision: catalogRevision,
      catalogAdultFilter: catalogAdultFilter,
    ),
    sourceConfiguration: true,
  );

  Future<void> removeSource(BookSource source) => _withEvidenceMutation(
    () => _removeSource(source),
    sourceConfiguration: true,
  );

  Future<void> probe(
    BookSource source,
    String query,
    CancellationToken cancellation, {
    BookSourceEntry? reviewedSearch,
  }) => _probe(source, query, cancellation, reviewedSearch: reviewedSearch);

  Future<({List<Book> books, int failed})> find(
    BookKind kind,
    String query,
    CancellationToken token, {
    String? sourceId,
    LegadoCategory? category,
    int page = 1,
    int? maxSources,
    Map<String, int> searchPages = const {},
    Set<String>? sourceIds,
    String? preferredSource,
    String? excludedSource,
    bool skipQidian = false,
    bool favorites = false,
    BookSearchField field = BookSearchField.all,
    List<BookSourceEntry>? availableSources,
    void Function(BookSearchUpdate)? onProgress,
    void Function(String, Exception)? onSourceFailure,
    Map<String, SourceCertificateFailure> temporaryCertificates = const {},
  }) => _find(
    kind,
    query,
    token,
    sourceId: sourceId,
    category: category,
    page: page,
    maxSources: maxSources,
    searchPages: searchPages,
    sourceIds: sourceIds,
    preferredSource: preferredSource,
    excludedSource: excludedSource,
    skipQidian: skipQidian,
    favorites: favorites,
    field: field,
    availableSources: availableSources,
    onProgress: onProgress,
    onSourceFailure: onSourceFailure,
    temporaryCertificates: temporaryCertificates,
  );

  /// A supplied body provider owns its catalogue; it has no independent
  /// network catalogue endpoint to refresh.
  bool get canRefreshDownloadCatalog => downloadText == null;

  Future<List<BookChapter>> chapters(
    Book book,
    CancellationToken token, {
    bool refresh = false,
    bool persistCatalog = true,
    bool resolveDownloads = false,
  }) async {
    token.check();
    if (book.sourceId != 'local') await ensureSourceRiskLoaded();
    if (!bookAllowed(book) || await _blocked(book.sourceId)) {
      throw const ContentBlocked();
    }
    token.check();
    final saved = await store.entry(book) ?? await store.detachedEntry(book);
    token.check();
    if (!bookAllowed(book) || await _blocked(book.sourceId)) {
      throw const ContentBlocked();
    }
    token.check();
    final catalogRevision = _catalogReparseRevision(book, saved);
    if (saved != null &&
        saved.chapters.isNotEmpty &&
        !refresh &&
        catalogRevision == null) {
      _bookPages.detail.take(token);
      _bookPages.catalog.take(book);
      return _withContentTitles(book, _visibleSavedCatalog(book, saved), token);
    }
    final source = await _active(book);
    final fresh = await _guardedBookChapters(
      source,
      book,
      token,
      reuseDetail: !refresh && catalogRevision == null,
      resolveDownloads: resolveDownloads && !store.vault.isPrivate(book.id),
    );
    token.check();
    if (persistCatalog && fresh.isNotEmpty && catalogRevision != null) {
      await store.updateShelfChapters(
        book,
        fresh,
        catalogRevision: catalogRevision,
      );
    }
    token.check();
    return _withContentTitles(book, fresh, token);
  }

  Future<Book> details(
    Book book,
    CancellationToken token, {
    bool refresh = false,
  }) async {
    token.check();
    if (refresh) _bookPages.search.take(book);
    final observation = book.sourceId == 'local'
        ? null
        : _bookPolicy.startObservation(book.id);
    try {
      if (book.sourceId != 'local') await ensureSourceRiskLoaded();
      if (!bookAllowed(book)) throw const ContentBlocked();
      if (book.sourceId == 'local') return book;
      final source = await _active(book);
      observation!.check();
      return await _guardedBookDetails(source, book, token, observation);
    } finally {
      observation?.close();
    }
  }

  Future<void> checkFollowing(BookKind kind, CancellationToken token) =>
      _checkFollowing(kind, token);

  /// Refreshes only the books currently shown on this shelf, including books
  /// that have not been marked as followed.
  Future<void> checkShelfUpdates(
    Iterable<BookShelfEntry> entries,
    CancellationToken token,
  ) async {
    token.check();
    await ensureSourceRiskLoaded();
    BookCatalogCapacityExceeded? capacityError;
    for (final entry in entries) {
      token.check();
      final book = entry.book;
      if (book.sourceId == 'local' || !bookAllowed(book)) continue;
      try {
        final fresh = await chapters(book, token, refresh: true);
        token.check();
        if (fresh.isNotEmpty && bookAllowed(book)) {
          await store.updateShelfChapters(book, fresh);
        }
      } on BookCatalogCapacityExceeded catch (error) {
        capacityError = error;
      } on Exception {
        token.check();
      }
    }
    if (capacityError != null) throw capacityError;
  }

  Future<List<BookEdition>> alternatives(
    Book book,
    CancellationToken token, {
    bool refresh = false,
    bool includeCurrent = false,
    void Function(BookEditionUpdate)? onProgress,
    Duration? timeLimit,
    void Function()? onTimeLimit,
    int? maxSources,
    void Function(VerifiedBookEdition)? onVerified,
    BookPool? pool,
  }) => _inspectEditions(
    book,
    token,
    refresh: refresh,
    includeCurrent: includeCurrent,
    workers: parallelism[pool ?? BookOperation.editions.forKind(book.kind)],
    onProgress: onProgress,
    timeLimit: timeLimit,
    onTimeLimit: onTimeLimit,
    maxSources: maxSources,
    onVerified: onVerified,
  );

  BookChapter? matchingChapter(
    List<BookChapter> chapters,
    BookChapter reference,
  ) {
    final key = bookIdentity(reference.ruleTitle);
    if (key.isEmpty) return null;
    final matches = chapters
        .where((chapter) => bookIdentity(chapter.ruleTitle) == key)
        .take(2)
        .toList();
    return matches.length == 1 ? matches.single : null;
  }

  void requireBook(Book book, BookChapter chapter) {
    if (!_activeKinds.contains(book.kind)) {
      throw const ContentBlocked('该阅读模块已停用');
    }
    if (!bookAllowed(book)) {
      throw const ContentBlocked('作品或来源被内容策略限制，可能涉及来源隔离、作品标记或监管规则；章节未读取');
    }
    if (!chapter.titlesAllowed(policy.textAllowed)) {
      throw const ContentBlocked('章节标题触发成人过滤或监管关键词规则；标题及命中词未公开');
    }
    if (!_chapterTargetAllowed(book, chapter)) {
      throw const ContentBlocked('章节地址未通过来源及网络访问策略检查');
    }
  }

  void requireDownloadEvidence(BookDownloadEvidence? evidence) {
    if (evidence != null && !downloadGuard.allowed(evidence)) {
      throw const ContentBlocked();
    }
  }

  /// Unlabelled legacy files are readable but are not download evidence.
  Future<({String? body, BookDownloadEvidence? evidence})> offlineText(
    Book book,
    BookChapter chapter,
    CancellationToken token, {
    String? fingerprint,
  }) async {
    token.check();
    await chapterPolicy.load();
    if (book.sourceId != 'local') await ensureSourceRiskLoaded();
    requireBook(book, chapter);
    final proven = await store.provenText(
      book,
      chapter,
      fingerprint: fingerprint,
    );
    if (proven != null) {
      await downloadGuard.validate(proven.evidence);
      token.check();
      requireBook(book, chapter);
      chapterPolicy.prepare(book, chapter, proven.body);
      requireDownloadEvidence(proven.evidence);
      return (body: proven.body, evidence: proven.evidence);
    }
    if (fingerprint != null) {
      throw const FormatException('此版本缺少已校验的底本正文');
    }
    final body = await store.text(book, chapter);
    token.check();
    requireBook(book, chapter);
    if (body != null) chapterPolicy.prepare(book, chapter, body);
    return (body: body, evidence: null);
  }

  Future<Set<String>> savedAudio(Book book) async => {
    ...await audioFiles.saved(book),
    ...await store.provenChapters('audio', book),
  };

  /// Explicit downloads may reuse only evidence that is currently valid.
  /// Unlabelled legacy data and stale revisions remain stored but are not
  /// counted as a successful new download.
  Future<Set<String>> reusableDownloads(
    Book book,
    Iterable<BookChapter> chapters,
    CancellationToken token, {
    void Function(int checked, int total)? onProgress,
  }) async {
    if (book.kind == BookKind.comic) {
      return _reusableComicDownloads(book, chapters, token);
    }
    await chapterPolicy.load();
    final type = book.kind == BookKind.audio ? 'audio' : 'text';
    final indexed = await store.provenChapters(type, book);
    final pending = chapters
        .where((chapter) => indexed.contains(chapter.id))
        .toList();
    final result = <String>{};
    // Proofs are independent per chapter, so validating a few at a time keeps
    // the pre-scan off the critical path for long catalogs.
    if (book.kind == BookKind.text) {
      // A short read transaction shares risk rows across multiple proofs.
      // Yield between batches so a large resume cannot monopolize the store.
      if (pending.isEmpty) return result;
      await ensureSourceRiskLoaded();
      final lease = downloadGuard.lease();
      const limit = BookStoreTextBatch.chapterLimit;
      final slice = Stopwatch()..start();
      for (var start = 0; start < pending.length; start += limit) {
        token.check();
        final end = math.min(start + limit, pending.length);
        Future<void> yieldForReader() async {
          if (slice.elapsedMilliseconds < 10) return;
          await Future<void>.delayed(Duration.zero);
          token.check();
          slice.reset();
        }

        await downloadGuard.withReadValidation(lease, (validate) async {
          Future<void> verify(BookChapter chapter, ProvenBookText? text) async {
            await yieldForReader();
            if (text == null) return;
            await validate(text.evidence);
            chapterPolicy.prepare(book, chapter, text.body);
            if (text.segments.isNotEmpty &&
                !await _completeIllustrations(book, chapter, text, token)) {
              return;
            }
            result.add(chapter.id);
          }

          if (!await store.isPrivateBook(book.id)) {
            final batch = pending.sublist(start, end);
            await store.visitPublicProvenTextBatch(book, batch, token.check, (
              index,
              version,
            ) async {
              try {
                await verify(batch[index], version?.text);
              } on RequestCancelled {
                rethrow;
              } on Exception {
                token.check();
              }
            });
            return;
          }
          for (var index = start; index < end; index++) {
            token.check();
            final chapter = pending[index];
            try {
              await verify(chapter, await store.provenText(book, chapter));
            } on RequestCancelled {
              rethrow;
            } on Exception {
              token.check();
            }
          }
        });
        onProgress?.call(end, pending.length);
        await yieldForReader();
      }
      return result;
    }
    var cursor = 0;
    Future<void> scan() async {
      while (cursor < pending.length) {
        final chapter = pending[cursor++];
        token.check();
        try {
          final audio = await store.provenAudio(book, chapter);
          if (audio == null) continue;
          final lease = downloadGuard.lease();
          await downloadGuard.validate(audio.evidence, expected: lease);
          final session = await audioFiles.openProven(
            book,
            chapter,
            audio.directory,
            audio.evidence,
          );
          try {
            await downloadGuard.validate(audio.evidence, expected: lease);
            token.check();
          } finally {
            session.close();
          }
          token.check();
          result.add(chapter.id);
        } on RequestCancelled {
          rethrow;
        } on Exception {
          // A stale or damaged proof is not usable; a fresh download can replace
          // the pointer while retaining all previous records and files.
          token.check();
        }
      }
    }

    await Future.wait(
      List.generate(
        math.max(
          1,
          math.min(parallelism[BookPool.audioVerify], pending.length),
        ),
        (_) => scan(),
      ),
    );
    return result;
  }

  Future<void> removeSavedAudio(Book book, {BookChapter? chapter}) =>
      audioFiles.removeDownloaded(
        book,
        chapter: chapter,
        clearProof: () => store.clearProvenAudio(book, chapter: chapter),
      );

  Future<({OfflineSession session, BookDownloadEvidence? evidence})>
  openOfflineAudio(
    Book book,
    BookChapter chapter,
    CancellationToken token,
  ) async {
    await ensureSourceRiskLoaded();
    token.check();
    requireBook(book, chapter);
    var saved = await store.provenAudio(book, chapter);
    if (saved == null && !await audioFiles.contains(book, chapter)) {
      await download(book, chapter, token);
      saved = await store.provenAudio(book, chapter);
      if (saved == null) throw const FormatException('离线音频来源记录缺失');
    }
    if (saved != null) {
      final evidence = saved.evidence;
      final lease = downloadGuard.lease();
      await downloadGuard.validate(evidence, expected: lease);
      token.check();
      final session = await audioFiles.openProven(
        book,
        chapter,
        saved.directory,
        evidence,
      );
      try {
        await downloadGuard.validate(evidence, expected: lease);
        token.check();
        requireBook(book, chapter);
        requireDownloadEvidence(evidence);
        return (session: session, evidence: evidence);
      } on Object {
        session.close();
        rethrow;
      }
    }
    final session = await audioFiles.open(book, chapter);
    try {
      token.check();
      requireBook(book, chapter);
      return (session: session, evidence: null);
    } on Object {
      session.close();
      rethrow;
    }
  }

  Future<String> readText(
    Book book,
    BookChapter chapter,
    CancellationToken token, {
    bool offlineOnly = false,
    bool cacheOnly = false,
    void Function(RebuiltPositions)? onPositions,
  }) => _readText(
    book,
    chapter,
    token,
    offlineOnly: offlineOnly,
    cacheOnly: cacheOnly,
    onPositions: onPositions,
  );

  Future<List<BookChapterSegment>> mixedReading(
    Book book,
    BookChapter chapter,
    CancellationToken token, {
    bool offlineOnly = false,
    String? expectedText,
  }) async {
    token.check();
    if (book.sourceId != 'local') await ensureSourceRiskLoaded();
    if (policy.supervision.enabled) return const [];
    await chapterPolicy.load();
    // Optional mixed-layout caches must not bypass transformed/reviewed text.
    if (chapterPolicy.hasOverrides) return const [];
    requireBook(book, chapter);
    final proven = await store.provenText(book, chapter);
    if (proven != null) {
      await downloadGuard.validate(proven.evidence);
      token.check();
      requireBook(book, chapter);
      if (proven.evidence.origin.sourceId != book.sourceId ||
          !proven.segments.any((part) => part is BookImageSegment)) {
        return const [];
      }
      final images = proven.segments.whereType<BookImageSegment>();
      if (offlineOnly && images.any((part) => part.digest.isEmpty)) {
        return const [];
      }
      if (expectedText != null && proven.body != expectedText) return const [];
      final source = offlineOnly
          ? _sourceAccess.entry(book.sourceId)?.source
          : await _active(book);
      if (source == null) return const [];
      token.check();
      requireDownloadEvidence(proven.evidence);
      for (final part in proven.segments) {
        switch (part) {
          case BookTextSegment text when !policy.textAllowed(text.text):
            throw const ContentBlocked();
          case BookImageSegment image:
            source.requestTarget(image.address, media: true);
            if (_restrictedBookTarget(source, image.address, null)) {
              throw const ContentBlocked();
            }
          default:
            break;
        }
      }
      return proven.segments;
    }
    if (offlineOnly) return const [];
    final parts = await store.mixedReading(book, chapter);
    if (expectedText != null &&
        parts.whereType<BookImageSegment>().any(
          (part) => part.style.isNotEmpty,
        ) &&
        parts
                .whereType<BookTextSegment>()
                .map((part) => part.text)
                .join('\n\n') !=
            expectedText) {
      return const [];
    }
    if (!parts.any((part) => part is BookImageSegment)) return const [];
    final source = await _active(book);
    token.check();
    if (!sourceAllowed(source) ||
        !bookAllowed(book) ||
        await _blocked(book.sourceId)) {
      throw const ContentBlocked();
    }
    for (final part in parts) {
      switch (part) {
        case BookTextSegment text when !policy.textAllowed(text.text):
          throw const ContentBlocked();
        case BookImageSegment image:
          source.requestTarget(image.address, media: true);
          if (_restrictedBookTarget(source, image.address, null)) {
            throw const ContentBlocked();
          }
        default:
          break;
      }
    }
    return parts;
  }

  /// A failed chapter can only fall back to an unambiguous same-author edition.
  Future<({String text, Book sourceBook, BookChapter sourceChapter})>
  readWithFallback(
    Book book,
    BookChapter chapter,
    CancellationToken token, {
    bool automatic = true,
    bool offlineOnly = false,
    void Function(List<BookChapterSegment>)? onSegments,
    void Function(RebuiltPositions)? onPositions,
  }) async {
    try {
      var resolved = chapter;
      return (
        text: await _readText(
          book,
          chapter,
          token,
          offlineOnly: offlineOnly,
          onPositions: onPositions,
          onResolved: (value) => resolved = value,
          onSegments: onSegments,
        ),
        sourceBook: book,
        sourceChapter: resolved,
      );
    } on ContentBlocked {
      rethrow;
    } on Exception {
      token.check();
      requireBook(book, chapter);
      if (offlineOnly ||
          !automatic ||
          book.sourceId == 'local' ||
          isRebuiltBookChapter(chapter)) {
        rethrow;
      }
      await for (final candidate in _readingEditions(book, token)) {
        token.check();
        if (!candidate.isCurrent()) continue;
        final edition = candidate.edition;
        final match = matchingChapter(edition.chapters, chapter);
        if (match == null) continue;
        final String text;
        var resolved = match;
        try {
          text = await _readText(
            edition.book,
            match,
            token,
            onResolved: (value) => resolved = value,
            onSegments: onSegments,
          );
        } on Exception {
          token.check();
          continue;
        }
        if (await _blocked(book.sourceId)) throw const ContentBlocked();
        token.check();
        requireBook(book, chapter);
        if (!candidate.isCurrent()) continue;
        return (text: text, sourceBook: edition.book, sourceChapter: resolved);
      }
      token.check();
      rethrow;
    }
  }

  Future<List<int>> coverBytes(Book book, CancellationToken token) =>
      _withModuleRequest(
        book.kind,
        token,
        (active) => _coverBytes(book, active),
      );

  Future<Map<Uri, List<int>>> offlineComicForExport(
    Book book,
    BookChapter chapter,
    CancellationToken token,
  ) => _offlineComicForExport(book, chapter, token);

  Future<List<Uri>> chapterImages(
    Book book,
    BookChapter chapter,
    CancellationToken token, {
    bool offlineOnly = false,
    void Function(Uri, Document)? onImageResponse,
  }) => _guardedChapterImages(
    book,
    chapter,
    token,
    offlineOnly: offlineOnly,
    onImageResponse: onImageResponse,
  );

  Future<List<Uri>> imageAddressesInText(
    Book book,
    BookChapter chapter,
    String body,
    CancellationToken token,
  ) async {
    await ensureSourceRiskLoaded();
    requireBook(book, chapter);
    final source = await _active(book);
    return _withBookRequestGuard(source, book, token, (active, guard) async {
      final images = parseBookImageAddresses(source, chapter.uri, body);
      for (final image in images) {
        guard?.call(image, null);
      }
      active.check();
      if ((policy.supervision.enabled && images.isNotEmpty) ||
          !sourceAllowed(source) ||
          !bookAllowed(book) ||
          await _blocked(book.sourceId)) {
        throw const ContentBlocked();
      }
      active.check();
      requireBook(book, chapter);
      return images;
    });
  }

  Future<List<int>> chapterImageBytes(
    Book book,
    Uri image,
    CancellationToken token, {
    bool offlineOnly = false,
    BookChapter? chapter,
    int maxBytes = BookResourceLimits.imageBytes,
    Document? imageResponse,
  }) => _guardedChapterImageBytes(
    book,
    image,
    token,
    offlineOnly: offlineOnly,
    chapter: chapter,
    maxBytes: maxBytes,
    imageResponse: imageResponse,
  );

  Future<void> download(
    Book book,
    BookChapter chapter,
    CancellationToken token, {
    List<BookEdition> alternatives = const [],
    List<(Book, BookChapter)> matchedAlternatives = const [],
    bool tryOriginal = true,
    BookDownloadSourceHealth? sourceHealth,
  }) => _downloadChapter(
    book,
    chapter,
    token,
    alternatives: alternatives,
    matchedAlternatives: matchedAlternatives,
    tryOriginal: tryOriginal,
    sourceHealth: sourceHealth,
  );

  Future<Book> importLocal(File file, {CancellationToken? cancellation}) {
    if (!_activeKinds.contains(BookKind.text)) {
      throw const FormatException('该阅读模块已停用');
    }
    return localBooks.importLocal(file, cancellation: cancellation);
  }

  Future<void> removeLocalBook(Book book) => localBooks.removeLocalBook(book);

  Future<T> runChapterModelWork<T>(
    CancellationToken token,
    Future<T> Function(CancellationToken) run,
  ) async {
    if (closing) throw const RequestCancelled();
    final done = Completer<void>();
    _chapterModelWork.add(done);
    try {
      return await _withModuleRequest(BookKind.text, token, run);
    } finally {
      _chapterModelWork.remove(done);
      done.complete();
    }
  }

  Future<void> close() {
    final running = _closing;
    if (running != null) return running;
    _evidenceClosing = true;
    _bookPolicy.beginClose();
    final done = Completer<void>();
    _closing = done.future;
    unawaited(
      _close().then<void>(
        (_) => done.complete(),
        onError: (Object error, StackTrace stack) =>
            done.completeError(error, stack),
      ),
    );
    return done.future;
  }

  Future<void> _close() => _closeBooksRepository(this);
}
