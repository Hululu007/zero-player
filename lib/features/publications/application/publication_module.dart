import '../../settings/domain/task_pool.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../../core/network/cancellation_token.dart';
import '../../../core/network/document_client.dart';
import '../../../core/network/media_http_client.dart';
import '../../../core/network/poster_repository.dart';
import '../../../core/persistence/app_database.dart';
import '../../books/data/book_site_check.dart';
import '../../books/data/book_store.dart';
import '../../books/domain/book.dart';
import '../../supervision/application/content_policy.dart';
import '../data/cloud_drive_accounts.dart';
import '../data/cloud_navhub_catalog.dart';
import '../data/cloud_resource_search.dart';
import '../data/cloud_shared_catalogs.dart';
import '../data/publication_hep_catalogue.dart';
import '../data/publication_reading.dart';
import '../data/publication_http.dart';
import '../data/publication_prelogin.dart';
import '../data/publication_recommendations.dart';
import '../data/publication_share.dart';
import '../data/publication_space.dart';
import '../data/publication_store.dart';
import '../data/publication_transfer.dart';
import '../data/website_prelogin.dart';
import '../domain/publication.dart';
import 'cloud_resource_download.dart';
import 'publication_acquisitions.dart';
import 'publication_android_worker.dart';
import 'publication_backup.dart';
import 'publication_collections.dart';
import 'publication_discovery.dart';
import 'publication_library.dart';
import 'publication_output.dart';
import 'publication_workflow.dart';
import 'publication_website_access.dart';

final class PublicationModule {
  PublicationModule(
    AppDatabase db,
    Directory directory,
    this.policy,
    this.legacy,
    Directory legacyDocuments,
    bool Function(Book) bookAllowed,
    MediaHttpClient transport, {
    bool allowLoopback = false,
    bool? android,
    Future<void> Function()? checkDownload,
    bool Function()? publicationEnabled,
    this.cloudEnabled,
    this.cloudSettings,
    Future<Directory> Function()? cloudCheckpointDirectory,
  }) {
    store = PublicationStore(db);
    space = PublicationSpace(store, directory);
    library = PublicationLibrary(
      store,
      space,
      legacy,
      legacyDocuments,
      policy,
      bookAllowed,
      moduleEnabled: publicationEnabled,
    );
    final policyHttp = publicationHttp(
      transport,
      policy,
      allowLoopback: allowLoopback,
    );
    final http = PublicationHttp(
      transport,
      allowLoopback: allowLoopback,
      authorize: (uri) {
        library.requireEnabled();
        policyHttp.authorize(uri);
      },
    );
    prelogin = PublicationPrelogin(
      store,
      http,
      library.requireImport,
      onChanged: () {
        _clearPreloginSessions();
        _clearCloudPreloginSessions();
      },
    );
    _websitePrelogin = WebsitePrelogin(prelogin);
    discovery = PublicationDiscovery(
      store,
      http,
      (text) =>
          publicationsEnabled && publicationAcquisitionAllowed(policy, text),
      prelogin: prelogin,
      limitProvider: (pool) => policy.settings.value.limit(pool),
    );
    recommendations = PublicationRecommendations(http, discovery.allowed);
    collections = PublicationCollections(store, discovery.allowed);
    covers = _createCovers(transport, http);
    final transfer = PublicationTransfer(
      http,
      space,
      rangeConcurrency: () =>
          policy.settings.value.limit(TaskPool.publicationRanges),
    );
    cloudAccounts = CloudDriveAccounts();
    shares = PublicationShareResolver(
      http,
      catalogueFor: discovery.catalogueFor,
      cloudAccounts: cloudAccounts,
      prelogin: prelogin,
    );
    _configureCloud(
      policyHttp,
      directory,
      checkDownload,
      cloudCheckpointDirectory,
    );
    final runner = PublicationAcquisitions(
      store,
      discovery,
      shares,
      transfer,
      library.requireImport,
      checkDownload: checkDownload,
      websitePrelogin: _websitePrelogin,
    );
    workflow = PublicationWorkflow(
      store,
      space,
      library,
      discovery,
      runner,
      transfer,
      android: android ?? Platform.isAndroid,
    );
    websites = PublicationWebsiteAccess(discovery, library, store, shares);
    reading = PublicationReading(store, legacy);
    output = PublicationOutput(library, PublicationBackup(library, reading));
    _watchAccess();
  }

  void _watchAccess() {
    _policyState = bookSitePolicySnapshot(policy);
    _lastCloudEnabled = cloudsEnabled;
    cloudSettings?.addListener(_syncCloudAccess);
    policy.addListener(_policyChanged);
    legacy.vault.addListener(output.revoke);
  }

  PosterRepository _createCovers(
    MediaHttpClient transport,
    PublicationHttp http,
  ) => PosterRepository(
    DocumentClient(transport),
    concurrency: TaskPool.publicationCovers.maximum,
    concurrencyProvider: () =>
        policy.settings.value.limit(TaskPool.publicationCovers),
    networkTimeout: const Duration(seconds: 9),
    headers: (uri) => {
      ...posterHeaders(uri),
      if (hostIn(uri, 'doubanio.com')) 'Referer': 'https://book.douban.com/',
      if (isHepCover(uri)) 'Referer': '${hepHome.origin}/',
    },
    validateTarget: (uri) {
      validatePublicationAddress(uri);
      if (uri.scheme != 'https' || uri.port != 443) {
        throw const FormatException('图书封面地址无效');
      }
      http.authorize(uri);
    },
  );

  void _configureCloud(
    PublicationHttp policyHttp,
    Directory directory,
    Future<void> Function()? checkDownload,
    Future<Directory> Function()? checkpointDirectory,
  ) {
    final http = PublicationHttp(
      policyHttp.transport,
      allowLoopback: policyHttp.allowLoopback,
      authorize: (uri) {
        _requireCloudEnabled();
        policyHttp.authorize(uri);
      },
    );
    cloudPrelogin = PublicationPrelogin(
      store,
      http,
      requireCloudAccess,
      moduleAccess: () => cloudAccess.value,
      onChanged: () {
        cloudShares.clearPreloginSessions();
        prelogin.revoke();
        _clearPreloginSessions();
      },
    );
    cloudShares = PublicationShareResolver(
      http,
      cloudAccounts: cloudAccounts,
      prelogin: cloudPrelogin,
    );
    cloudResources = CloudResourceDownload(
      cloudShares,
      requireCloudAccess,
      checkDownload: checkDownload,
      checkpointDirectory: checkpointDirectory,
      rangeConcurrency: () => policy.settings.value.limit(TaskPool.cloudRanges),
      authorizeCheckpoint: _requireCloudContent,
      authorizeCheckpointAddress: policyHttp.authorize,
    );
    cloudNavHub = CloudNavHubCatalog(http, directory);
    cloudCatalogs = CloudSharedCatalogs(http, directory);
    cloudSearch = CloudResourceSearch(
      http,
      cloudNavHub,
      concurrency: () => policy.settings.value.limit(TaskPool.cloudSearch),
    );
  }

  final ContentPolicy policy;
  final BookStore legacy;
  late final PublicationStore store;
  late final PublicationSpace space;
  late final PublicationLibrary library;
  late final PublicationDiscovery discovery;
  late final PublicationRecommendations recommendations;
  late final PublicationCollections collections;
  late final PosterRepository covers;
  late final PublicationShareResolver shares;
  late final PublicationShareResolver cloudShares;
  late final CloudResourceDownload cloudResources;
  late final CloudDriveAccounts cloudAccounts;
  late final PublicationPrelogin prelogin;
  late final PublicationPrelogin cloudPrelogin;
  late final WebsitePrelogin _websitePrelogin;
  late final CloudNavHubCatalog cloudNavHub;
  late final CloudSharedCatalogs cloudCatalogs;
  late final CloudResourceSearch cloudSearch;
  late final PublicationWorkflow workflow;
  late final PublicationWebsiteAccess websites;
  late final PublicationReading reading;
  late final PublicationOutput output;
  late String _policyState;
  final bool Function()? cloudEnabled;
  final Listenable? cloudSettings;
  late bool _lastCloudEnabled;
  final _cloudAccess = ValueNotifier(CancellationToken());
  late final _publicationAccess = ValueNotifier(publicationsEnabled);
  bool _closed = false;

  bool get publicationsEnabled => library.enabled;
  Listenable get publicationAccessChanges => _publicationAccess;
  bool get cloudsEnabled => !_closed && (cloudEnabled?.call() ?? true);
  ValueListenable<CancellationToken> get cloudAccess => _cloudAccess;

  void requireCloudAccess(String text) {
    _requireCloudEnabled();
    _requireCloudContent(text);
  }

  void _requireCloudEnabled() {
    if (!cloudsEnabled) {
      throw const PublicationFailure(PublicationProblem.cloudModuleDisabled);
    }
  }

  void _requireCloudContent(String text) {
    if (!publicationAcquisitionAllowed(policy, text)) {
      throw const PublicationFailure(PublicationProblem.blocked);
    }
  }

  void _syncCloudAccess() {
    final enabled = cloudsEnabled;
    if (_lastCloudEnabled == enabled) return;
    _lastCloudEnabled = enabled;
    if (!enabled) _revokeCloudAccess();
  }

  Future<void> syncPublicationAccess({required bool automaticImport}) async {
    if (_closed) return;
    if (!publicationsEnabled) {
      library.invalidateModuleAccess();
      _publicationAccess.value = false;
      final suspension = workflow.suspendModule();
      _revokePublicationAccess();
      await suspension;
      return;
    }
    await workflow.waitForModuleSuspension();
    if (_closed || !publicationsEnabled) return;
    _publicationAccess.value = true;
    workflow.setAutomaticImportPaused(!automaticImport);
    if (automaticImport) workflow.enableAutomaticImport(output);
  }

  void _policyChanged() {
    final current = bookSitePolicySnapshot(policy);
    if (_policyState == current) return;
    _policyState = current;
    _revokePublicationAccess();
    workflow.revoke();
    _revokeCloudAccess();
    cloudAccounts.clear();
  }

  void _revokePublicationAccess() {
    discovery.cancel();
    discovery.clearZlibrarySessions();
    prelogin.revoke();
    _clearPreloginSessions();
    recommendations.clear();
    covers.clear();
    websites.revoke();
    output.revoke();
  }

  void _revokeCloudAccess() {
    _cloudAccess.value.cancel();
    _cloudAccess.value = CancellationToken();
    cloudResources.cancel();
    _clearCloudPreloginSessions();
    cloudNavHub.cancel();
    cloudCatalogs.cancel();
    cloudSearch.clearPanHubSession();
    cloudSearch.configureHaiSou(null);
  }

  void _clearPreloginSessions() {
    discovery.clearZlibraryPreloginSessions();
    shares.clearPreloginSessions();
    _websitePrelogin.revoke();
  }

  void _clearCloudPreloginSessions() {
    cloudPrelogin.revoke();
    cloudShares.clearPreloginSessions();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    legacy.vault.removeListener(output.revoke);
    policy.removeListener(_policyChanged);
    cloudSettings?.removeListener(_syncCloudAccess);
    _publicationAccess.dispose();
    _revokePublicationAccess();
    _revokeCloudAccess();
    cloudAccounts.clear();
    _cloudAccess.dispose();
    discovery.close();
    recommendations.clear();
    covers.close();
    await websites.close();
    await workflow.close();
  }
}
