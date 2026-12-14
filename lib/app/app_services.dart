import '../features/settings/domain/task_pool.dart';
import '../core/platform/audio_playback_coordinator.dart';
import '../media/content_filter/fingerprints/feature_repository.dart';
import 'dart:async';
import '../core/diagnostics/local_error_log.dart';
import 'startup_failure.dart';
import 'dart:io';
import '../features/supervision/application/content_policy.dart';
import '../features/supervision/application/supervision_controller.dart';
import '../features/supervision/application/external_sharing_policy.dart';
import '../features/supervision/application/installation_access.dart';
import '../features/supervision/domain/supervision_rules.dart';
import '../features/supervision/data/content_records.dart';
import 'package:flutter/foundation.dart';
import '../core/platform/close_resources.dart';
import '../core/platform/desktop_speech_window.dart';
import '../core/platform/android_speech_background.dart';
import '../core/platform/android_speech_clip.dart';
import '../features/discovery/data/synopsis_repository.dart';
import '../features/sources/application/builtin_sources.dart';
import '../features/sources/application/background_source_monitor.dart';
import '../features/sources/application/source_probe.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/network/document_client.dart';
import '../core/network/cancellation_token.dart';
import '../core/network/media_http_client.dart';
import '../core/network/request_scheduler.dart';
import '../core/network/windows_public_https_route.dart';
import '../core/network/poster_repository.dart';
import '../core/persistence/app_database.dart';
import '../core/persistence/application_ownership.dart';
import '../media/cache/segment_index.dart';
import '../core/platform/platform_services.dart';
import '../features/catalog/data/provider_factory.dart';
import '../features/catalog/domain/catalog_item.dart';
import '../features/discovery/data/recommendation_repository.dart';
import '../features/downloads/application/download_scheduler.dart';
import '../features/downloads/application/download_resolver.dart';
import '../features/downloads/application/download_failover.dart';
import '../features/downloads/data/download_repository.dart';
import '../features/library/data/history_repository.dart';
import '../features/live/data/live_repository.dart';
import '../features/live/data/live_audit_defaults.dart';
import '../features/radio/data/radio_repository.dart';
import '../features/radio/application/radio_controller.dart';
import '../features/books/application/audiobook_controller.dart';
import '../features/books/application/book_site_monitor.dart';
import '../features/books/application/book_reading_assistant.dart';
import '../features/books/application/book_configured_speech.dart';
import '../features/books/application/extractive_book_assistant.dart';
import '../features/books/application/book_model_transport.dart';
import '../features/books/application/reader_local_speech.dart';
import '../features/books/application/reader_offline_speech.dart';
import '../features/books/application/reader_speech_clip_output.dart';
import '../core/platform/background_audio_group.dart';
import '../features/music/data/myfreemp3_client.dart';
import '../features/music/data/music_repository.dart';
import '../features/music/application/music_controller.dart';
import '../features/music/application/music_browser.dart';
import '../features/music/data/music_library.dart';
import '../features/music/application/music_downloads.dart';
import '../features/music/data/music_recommendations.dart';
import '../features/music/data/music_style_catalog.dart';
import '../features/music/application/music_open_api.dart';
import '../features/playback/domain/player_engine.dart';
import '../features/playback/application/line_probe.dart';
import '../features/playback/application/local_video.dart';
import '../features/playback/data/local_video_repository.dart';
import '../features/books/data/books_repository.dart';
import '../features/publications/application/publication_module.dart';
import '../features/publications/application/publication_workflow.dart';
import '../features/publications/data/publication_space.dart';
import '../features/publications/domain/publication.dart';
import '../features/books/data/book_download_coordinator.dart';
import '../media/engine/media_kit_engine.dart';
import '../features/live/data/live_health_repository.dart';
import '../features/live/application/live_probe.dart';
import '../features/live/application/channel_preflight.dart';
import '../features/live/application/builtin_live_sources.dart';
import '../features/playback/data/skip_repository.dart';
import '../features/settings/application/settings_controller.dart';
import '../features/settings/data/backup_service.dart';
import '../features/settings/data/lan_access_store.dart';
import '../features/settings/data/model_scene_bindings.dart';
import '../features/settings/data/model_service_store.dart';
import '../features/sources/application/subscription_service.dart';
import '../features/sources/application/awesome_zhuiju_discovery.dart';
import '../features/sources/application/awesome_zhuiju_sync.dart';
import '../features/sources/application/awesome_zhuiju_verification.dart';
import '../media/network/video_decode_check.dart';
import '../features/sources/data/source_repository.dart';
import '../media/cache/segment_fetcher.dart';
import '../media/cache/segment_store.dart';
import '../media/export/ffmpeg_exporter.dart';
import '../media/gateway/media_gateway.dart';
import '../media/gateway/offline_server.dart';
import '../media/content_filter/content_filter_service.dart';
import 'app_destinations.dart';
import 'reading_navigation.dart';
import '../features/books/domain/book.dart';

final servicesProvider = Provider<AppServices>(
  (ref) => throw StateError('Services not initialized'),
);

final class AppServices {
  AppServices.scoped(
    this.root,
    this.db, {
    this.radioEngine,
    this.musicEngine,
    PlatformServices? platform,
    this.openRequests,
    this.allowPrivateNetworks = false,
    this.channelAuditOverride,
    this.bookReadingAssistant,
    this.configuredBookAssistant,
    this.bookSpeechProvider,
    this.modelSpeechSynthesis,
    this.enableModelTransport = false,
  }) : platform = platform ?? PlatformServices();
  final bool allowPrivateNetworks;
  final LiveAuditDefaults? channelAuditOverride;
  final BookReadingAssistant? bookReadingAssistant;
  final BookConfiguredAssistant? configuredBookAssistant;
  final LocalBookSpeechProvider? bookSpeechProvider;
  final LocalSpeechSynthesis? modelSpeechSynthesis;
  final bool enableModelTransport;
  final PlayerEngine Function()? radioEngine;
  final PlayerEngine Function()? musicEngine;
  MusicOpenApi? _musicOpenApi;
  MusicOpenApi get musicOpenApi => _musicOpenApi ??= MusicOpenApi(
    musicPlayer,
    moduleAccess: () => mediaModuleAccess('/music'),
  );
  MusicRecommendations? _musicRecommendations;
  MusicRecommendations get musicRecommendations =>
      _musicRecommendations ??= MusicRecommendations(
        network,
        db,
        styleCatalog: MusicStyleCatalog(music),
        moduleAccess: () => mediaModuleAccess('/music'),
        sourceAllowed: (provider) =>
            contentPolicy.sourceAllowed(music.sourceFor(provider)),
        textAllowed: contentPolicy.textAllowed,
      );
  MusicLibrary? _musicLibrary;
  MusicLibrary get musicLibrary => _musicLibrary ??= MusicLibrary(db);
  MusicDownloads? _musicDownloads;
  MusicDownloads get musicDownloads => _musicDownloads ??= MusicDownloads(
    db,
    Directory(p.join(root.path, 'music_downloads')),
    music,
    http,
    fetcher,
    offline,
    validate: exporter.validateAudio,
    moduleAccess: () => mediaModuleAccess('/music'),
  );
  late final music = MusicRepository(
    MyFreeMp3Client(network),
    policy: contentPolicy,
  );
  MusicBrowser? _musicBrowser;
  MusicBrowser get musicBrowser => _musicBrowser ??= MusicBrowser(
    music,
    db: db,
    moduleAccess: () => mediaModuleAccess('/music'),
  );
  final _audioPlayback = AudioPlaybackCoordinator();
  MusicController? _musicPlayer;
  MusicController get musicPlayer => _musicPlayer ??= _createMusicPlayer();
  MusicController? get musicPlayerIfCreated => _musicPlayer;
  MusicController _createMusicPlayer() {
    final controller = MusicController(
      music,
      musicEngine ??
          () => MediaKitEngine(
            videoOutput: false,
            gateway: gateway,
            networkTimeout: const Duration(seconds: 30),
            audioReadAhead: const Duration(seconds: 8),
            isTrustedResource: offline.isRegisteredResource,
            isTrustedPlaylist: offline.isRegisteredPlaylist,
          ),
      playbackCoordinator: _audioPlayback,
      beforePlay: () async {
        await _readerSpeech?.interrupt(ReaderSpeechInterruption.otherPlayback);
        await _radioPlayer?.pause();
        await _audiobookPlayer?.pause();
      },
      libraryFactory: () => musicLibrary,
      downloadsFactory: () => musicDownloads,
      settings: settings,
    );
    _backgroundAudio.add(controller);
    _scheduleActivityUpdate();
    return controller;
  }

  final _backgroundAudio = BackgroundAudioGroup(const []);
  ReaderOfflineSpeech? _readerSpeech;
  ReaderSpeechClipOutput? _speechClipOutput;
  ReaderOfflineSpeech get readerSpeech =>
      _readerSpeech ??= _createReaderSpeech();
  ReaderOfflineSpeech? get readerSpeechIfCreated => _readerSpeech;

  ReaderOfflineSpeech _createReaderSpeech() {
    final speech = ReaderOfflineSpeech(
      androidBackground: Platform.isAndroid ? AndroidSpeechBackground() : null,
      desktopWindow: Platform.isWindows && platform.desktop != null
          ? DesktopSpeechWindow()
          : null,
      takeAudio: (current) => _audioPlayback.run(() async {
        if (current()) await _pauseOtherAudio();
      }),
      clipOutput: _speechClipOutput ??= ReaderSpeechClipOutput(
        offline,
        () => MediaKitEngine(
          videoOutput: false,
          isTrustedResource: offline.isRegisteredResource,
          drainAudioOnEnd: true,
          stateInterval: Duration.zero,
        ),
        android: Platform.isAndroid ? const AndroidSpeechClip() : null,
      ),
    );
    _backgroundAudio.add(speech);
    _scheduleActivityUpdate();
    return speech;
  }

  void _readerOpened(ReaderSpeechLocation? location) =>
      _readerSpeech?.readerOpened(location);

  final _activityRevision = ValueNotifier(0);
  bool _activityUpdateScheduled = false;
  Listenable get activityServices => _activityRevision;

  void _scheduleActivityUpdate() {
    if (_activityUpdateScheduled || _closing != null) return;
    _activityUpdateScheduled = true;
    scheduleMicrotask(() {
      _activityUpdateScheduled = false;
      if (_closing == null) _activityRevision.value++;
    });
  }

  RadioController? _radioPlayer;
  RadioController get radioPlayer => _radioPlayer ??= _createRadioPlayer();
  RadioController? get radioPlayerIfCreated => _radioPlayer;
  RadioController _createRadioPlayer() {
    final controller = RadioController(
      radioEngine ?? () => MediaKitEngine(videoOutput: false, gateway: gateway),
      policy: contentPolicy,
      moduleEnabled: () => moduleEnabled('/radio'),
      playbackCoordinator: _audioPlayback,
      beforePlay: () async {
        await _readerSpeech?.interrupt(ReaderSpeechInterruption.otherPlayback);
        await _musicPlayer?.pause();
        await _audiobookPlayer?.pause();
      },
    );
    _backgroundAudio.add(controller);
    _scheduleActivityUpdate();
    return controller;
  }

  Future<void> pauseAudioForVideo() async {
    await _readerSpeech?.interrupt(ReaderSpeechInterruption.otherPlayback);
    await _pauseOtherAudio();
  }

  Future<void> _pauseOtherAudio() async {
    await _radioPlayer?.pause();
    await _musicPlayer?.pause();
    await _audiobookPlayer?.pause();
  }

  BooksRepository? _books;
  BooksRepository get books => _books ??= BooksRepository(
    db,
    root,
    offline,
    contentPolicy,
    exporter.validateAudiobook,
    activeKinds: _activeBookKinds,
    readingAssistant: bookReadingAssistant,
    configuredAssistant:
        configuredBookAssistant ??
        BookConfiguredAssistant(transport: _bookModels),
    modelBindings: ModelSceneBindings(modelServices),
    modelSharingPolicy: () => externalSharingPolicy,
    readerSpeech: () => readerSpeech,
    onReaderOpened: _readerOpened,
    localSpeechProvider: bookSpeechProvider,
    modelSpeechSynthesis: modelSpeechSynthesis,
    modelTransport: _bookModels,
    localSpeechFreeSpace: () => publicationDiskFree(root),
    parallelismProvider: () => settings.value.bookParallelism,
    coverCacheMiB: settings.value.bookCoverCacheMiB,
    allowAggregateCertificateExceptions: () =>
        settings.value.bookAggregateCertificateExceptions,
    removeLinkedLocalDocument: (book, remove, clearOffline) =>
        publications.library.removeLegacyDocument(book, remove, clearOffline),
    holdLocalDocument: (book, file) =>
        publications.library.holdLegacyDocument(book, file),
  );
  PublicationModule? _publications;
  PublicationModule get publications => _publications ??= PublicationModule(
    db,
    Directory(p.join(root.path, 'publications')),
    contentPolicy,
    books.store,
    books.documents,
    books.localBookPolicyAllowed,
    http,
    allowLoopback: allowPrivateNetworks,
    publicationEnabled: () => availableDestination(publicationReadingPath),
    cloudEnabled: () => moduleEnabled('/cloud-resources'),
    cloudSettings: settings,
    checkDownload: () async {
      if (!settings.value.allowMetered && await platform.isMetered()) {
        throw const PublicationFailure(PublicationProblem.metered);
      }
    },
  );

  Future<void> syncPublicationModule() async {
    final existing = _publications;
    if (!availableDestination(publicationReadingPath)) {
      if (existing != null) {
        await existing.syncPublicationAccess(automaticImport: false);
      } else if (Platform.isAndroid) {
        await PublicationWorkflow.pauseAndroidModule();
      }
      return;
    }
    final automatic = settings.value.publicationAutomaticImport;
    final module = existing ?? (automatic ? publications : null);
    await module?.syncPublicationAccess(automaticImport: automatic);
  }

  BookSiteChecks? _bookSiteChecks;
  BookSiteChecks get bookSiteChecks =>
      _bookSiteChecks ??= BookSiteChecks(books);
  BookSiteMonitor? _bookSiteMonitor;
  BookSiteMonitor get bookSiteMonitor => _bookSiteMonitor ??= BookSiteMonitor(
    bookSiteChecks,
    settings,
    activeKinds: _activeBookKinds,
  );
  BookDownloadCoordinator? _bookDownloads;
  BookDownloadCoordinator get bookDownloads {
    if (_bookDownloads case final coordinator?) return coordinator;
    final coordinator = _bookDownloads = BookDownloadCoordinator(
      books,
      activeKinds: _activeBookKinds,
    );
    _scheduleActivityUpdate();
    return coordinator;
  }

  BookDownloadCoordinator? get bookDownloadsIfCreated => _bookDownloads;
  void lockOpenBookVault() => _books?.store.vault.lock();

  bool bookModuleEnabled(BookKind kind) => switch (kind) {
    BookKind.text => settings.value.networkNovelsEnabled,
    BookKind.comic => settings.value.networkComicsEnabled,
    BookKind.audio => settings.value.networkAudiobooksEnabled,
  };

  Set<BookKind> get _activeBookKinds =>
      BookKind.values.where(bookModuleEnabled).toSet();

  Future<void> syncBookModules() async {
    final kinds = _activeBookKinds;
    final suspendedAudio = kinds.contains(BookKind.audio)
        ? null
        : _audiobookPlayer;
    suspendedAudio?.save();
    final downloads = _bookDownloads?.setActiveKinds(kinds);
    _books?.setActiveKinds(kinds);
    final monitoring = _bookSiteMonitor?.setActiveKinds(kinds);
    if (kinds.isNotEmpty) bookSiteMonitor.start();
    await Future.wait([
      ?downloads,
      ?monitoring,
      ?suspendedAudio?.stop(),
      if (!kinds.contains(BookKind.text)) ...[
        ?_readerSpeech?.interrupt(ReaderSpeechInterruption.access),
        ?_books?.configuredSpeech?.stop(),
        ?_speechClipOutput?.releasePlayer(),
      ],
    ]);
  }

  AudiobookController? _audiobookPlayer;
  AudiobookController get audiobookPlayer =>
      _audiobookPlayer ??= _createAudiobookPlayer();
  AudiobookController? get audiobookPlayerIfCreated => _audiobookPlayer;
  AudiobookController _createAudiobookPlayer() {
    final controller = AudiobookController(
      books,
      createAudiobookEngine,
      pauseForAudiobook,
    );
    _backgroundAudio.add(controller);
    _scheduleActivityUpdate();
    return controller;
  }

  Future<void> pauseForAudiobook() async {
    await _readerSpeech?.interrupt(ReaderSpeechInterruption.otherPlayback);
    await _radioPlayer?.pause();
    await _musicPlayer?.pause();
  }

  PlayerEngine createAudiobookEngine() => MediaKitEngine(
    videoOutput: false,
    gateway: gateway,
    isTrustedResource: offline.isRegisteredResource,
  );

  final Stream<String>? openRequests;
  Stream<String> get localOpenRequests =>
      openRequests ?? _ownership?.channel.requests ?? const Stream.empty();
  final Directory root;

  /// In-session browsing context; distinct from the user's saved home default.
  String? searchSourceId;
  final AppDatabase db;
  final PlatformServices platform;
  late final _requestScheduler = RequestScheduler(
    globalLimit: 20,
    playbackReserve: 2,
  );
  late final MediaHttpClient http = MediaHttpClient(
    scheduler: _requestScheduler,
    allowPrivateNetworks: allowPrivateNetworks,
    allowLanOrigin: lanAccess.allows,
    publicHttpsRoute: WindowsPublicHttpsRoute(const {
      'kgbook.com',
      'www.kgbook.com',
      'zh.z-lib.by',
      'zh.z101.by',
      'zh.z-library.sk',
      's3proxy-alp2-covers.cdn-zlib.sk',
    }).connect,
  );
  BookModelTransport? _modelTransport;
  BookModelTransport? get _bookModels => enableModelTransport
      ? _modelTransport ??= BookModelTransport(
          modelServices,
          MediaHttpClient(scheduler: _requestScheduler),
        )
      : null;
  late final lanAccess = LanAccessStore(
    db,
    authorize: () => supervision.require(SensitiveOperation.settings),
    onChanged: () => http.resetConnections(),
  );
  late final network = DocumentClient(http);
  late final posters = PosterRepository(
    network,
    concurrency: TaskPool.posters.maximum,
    concurrencyProvider: () => settings.value.limit(TaskPool.posters),
  );
  late final SupervisionController supervision = SupervisionController(
    db,
    protectContentFilter: () => installationAccess.protectContentFilter,
  );
  ExternalSharingPolicy? _externalSharingPolicy;
  ExternalSharingPolicy get externalSharingPolicy =>
      _externalSharingPolicy ??= ExternalSharingPolicy(supervision);
  late final modelServices = ModelServiceStore(
    db,
    authorize: () => supervision.require(SensitiveOperation.settings),
  );
  late final InstallationAccess installationAccess = InstallationAccess(
    db,
    authorizeProtectionChange: () {
      if (!supervision.configured) {
        throw const FormatException('请先设置监管密码');
      }
      supervision.require(SensitiveOperation.supervision);
    },
    onProtectionChanged: supervision.invalidatePermissions,
  );
  late final settings = SettingsController(
    db,
    authorize: () => supervision.require(SensitiveOperation.settings),
    adultFilterRequired: () => supervision.enabled,
    prepareAuthorization: installationAccess.load,
    authorizeAdultDisable: installationAccess.requireAdultAccess,
    authorizeContentFilter: () =>
        supervision.require(SensitiveOperation.contentFilter),
  );
  late final contentPolicy = ContentPolicy(settings, supervision);
  void _authorizeChannels() => supervision.require(SensitiveOperation.channels);
  bool _canEnableChannels() => supervision.allows(SensitiveOperation.channels);
  late final sources = SourceRepository(
    db,
    policy: contentPolicy,
    authorize: _authorizeChannels,
    canEnable: _canEnableChannels,
  );
  late final builtins = BuiltinSources(sources);
  late final sourceProbe = SourceProbe(sources, network);
  late final sourceMonitor = BackgroundSourceMonitor(sourceProbe, settings);
  late final subscriptions = SubscriptionService(network, sources, live: live);
  late final awesomeZhuiju = AwesomeZhuijuSync(
    sources,
    live,
    AwesomeZhuijuDiscovery(sources, live, subscriptions),
    AwesomeZhuijuVerification(
      network,
      VideoDecodeCheck(gateway).sample,
      policy: contentPolicy,
    ),
  );
  late final history = HistoryRepository(db, policy: contentPolicy);
  bool moduleEnabled(String path) {
    final kind = bookReadingKind(path);
    if (kind != null) return bookModuleEnabled(kind);
    return switch (path) {
      '/' || '/search' || '/calendar' => settings.value.cinemaEnabled,
      '/live' => settings.value.liveEnabled,
      '/radio' => settings.value.radioEnabled,
      '/music' => settings.value.musicEnabled,
      '/cloud-resources' => settings.value.cloudResourcesEnabled,
      '/local' => settings.value.localVideoEnabled,
      publicationReadingPath => settings.value.publicationsEnabled,
      _ => true,
    };
  }

  bool availableDestination(String path) =>
      destinationAvailable(path, television: platform.television) &&
      moduleEnabled(path);

  final _mediaAccess = <String, CancellationToken>{};
  CancellationToken? _automaticSubscriptions;
  Future<void>? _automaticRefresh;

  CancellationToken mediaModuleAccess(String path) {
    if (_closing != null || !moduleEnabled(path)) {
      return CancellationToken()..cancel();
    }
    return _mediaAccess.putIfAbsent(path, CancellationToken.new);
  }

  Future<void> syncMediaModules() async {
    for (final path in ['/', '/live', '/radio', '/music']) {
      if (!moduleEnabled(path)) _mediaAccess.remove(path)?.cancel();
    }
    if (moduleEnabled('/') && settings.value.subscriptionAutoRefresh) {
      _refreshAutomaticSubscriptions();
    } else {
      _automaticSubscriptions = null;
    }
    if (!moduleEnabled('/music')) {
      _musicBrowser?.suspendModule();
      _musicRecommendations?.suspendModule();
    }
    await Future.wait([
      if (!moduleEnabled('/')) downloadScheduler.suspendModule(),
      if (!moduleEnabled('/radio')) ?_radioPlayer?.suspendModule(),
      if (!moduleEnabled('/music')) ...[
        ?_musicPlayer?.stop(),
        ?_musicDownloads?.suspendModule(),
        ?_musicOpenApi?.stop(),
      ],
    ]);
  }

  void _refreshAutomaticSubscriptions() {
    final token = mediaModuleAccess('/');
    if (identical(_automaticSubscriptions, token)) return;
    _automaticSubscriptions = token;
    _automaticRefresh = (_automaticRefresh ?? Future<void>.value())
        .then((_) async {
          if (token.isCancelled || _closing != null) return;
          await settings.runAutomatic(
            (s) => s.cinemaEnabled && s.subscriptionAutoRefresh,
            (access) => withLinkedCancellation(
              token,
              access,
              (request) => subscriptions.refreshDue(
                cancellation: request,
                refreshLive: () =>
                    moduleEnabled('/live') && settings.value.liveAutoRefresh,
              ),
            ),
          );
        })
        .catchError((Object _) {});
  }

  bool visibleWatchEntry(WatchEntry entry) =>
      moduleEnabled(entry.sourceId == 'local' ? '/local' : '/') &&
      history.allows(entry);

  late final localVideo = LocalVideo(
    requireItem: (item) {
      if (!settings.value.localVideoEnabled) {
        throw const FormatException('请先在设置中启用本地视频');
      }
      contentPolicy.requireItem(item);
    },
    latestHistory: (id) => history.latest('local', id),
    openFile: offline.openLocal,
    rememberPath: LocalVideoRepository(db).remember,
  );
  late final episodeProbe = EpisodeProbe(
    findSource: sources.find,
    network: network,
    http: http,
    policy: contentPolicy,
  );
  late final skips = SkipRepository(db);
  late final filterFeatures = FeatureRepository(
    db,
    authorize: () => supervision.require(SensitiveOperation.contentFilter),
  );
  late final live = LiveRepository(
    db,
    network,
    defaults: channelAudit,
    moduleAccess: () => mediaModuleAccess('/live'),
    verifyUpdates: (channels, token, {force = false}) =>
        channelPreflight.refresh(
          channels.where((c) => contentPolicy.channelAllowed(c)).toList(),
          token,
          force: force,
        ),
    policy: contentPolicy,
    authorize: _authorizeChannels,
    canEnable: _canEnableChannels,
  );
  late final radio = RadioRepository(
    db,
    network,
    snapshotDirectory: Directory(p.join(root.path, 'radio_snapshots')),
    preflight: ChannelPreflight(
      channelAudit,
      liveHealth,
      liveProbe,
      concurrency: () => settings.value.limit(TaskPool.radioRefresh),
    ),
    moduleAccess: () => mediaModuleAccess('/radio'),
    policy: contentPolicy,
    authorize: _authorizeChannels,
  );
  late final liveHealth = LiveHealthRepository(
    db,
    authorize: _authorizeChannels,
    canEnable: _canEnableChannels,
  );
  late final liveProbe = LiveProbe(http, liveHealth);
  late final channelAudit = channelAuditOverride ?? LiveAuditDefaults.bundled();
  late final channelPreflight = ChannelPreflight(
    channelAudit,
    liveHealth,
    liveProbe,
    concurrency: () => settings.value.limit(TaskPool.liveRefresh),
  );
  late final builtinLive = BuiltinLiveSources(live);
  late final synopses = SynopsisRepository(
    network,
    db,
    concurrency: () => settings.value.limit(TaskPool.cinemaSynopsis),
  );
  late final recommendations = RecommendationRepository(network, db);
  late final backup = BackupService(
    db,
    authorize: () => supervision.require(SensitiveOperation.restore),
    authorizeExport: () => supervision.require(SensitiveOperation.export),
    authorizeAdultDisable: installationAccess.requireAdultAccess,
  );

  Future<void> restoreBackup(BackupPreview preview) async {
    final bookRepository = _books;
    bookRepository?.suspendSourceRisks();
    try {
      await backup.restore(preview);
      contentPolicy.forgetSources();
      if (preview.tables['subscriptions']!.any(BuiltinSources.isBuiltin)) {
        await builtins.initialize();
      }
      await sources.all(includeSuppressed: true);
      await settings.load();
      await _musicLibrary?.reload();
    } finally {
      try {
        await bookRepository?.resumeSourceRisks();
      } finally {
        contentPolicy.refresh();
      }
    }
  }

  late final store = SegmentStore(
    Directory(p.join(root.path, 'segments')),
    metadata: SegmentIndex(db),
  );
  late final fetcher = SegmentFetcher(store, http);
  late final gateway = MediaGateway(store, client: http);
  late final offline = OfflineServer(store);
  late final contentFilter = ContentFilterService(
    Directory(p.join(root.path, 'content_filter')),
    http,
    isTrustedInput: (uri) =>
        gateway.isRegisteredResource(uri) || offline.isRegisteredResource(uri),
    isPlaylist: (uri) =>
        gateway.isRegisteredPlaylist(uri) || offline.isRegisteredPlaylist(uri),
  );
  late final downloads = DownloadRepository(
    db,
    Directory(p.join(root.path, 'downloads')),
    policy: contentPolicy,
  );
  late final downloadScheduler = DownloadScheduler(
    downloads,
    fetcher,
    http,
    offline,
    settings,
    isMetered: platform.isMetered,
    validateMp4: exporter.validate,
    exporter: exporter,
    resolve: (task, token) =>
        resolveDownload(task, downloads, sources, network, token),
    failover: DownloadFailover(sources, network, settings),
  );
  final exporter = FfmpegExporter();
  Future<void>? _closing;
  ApplicationOwnership? _ownership;
  static final _failedOwners = <ApplicationOwnership>[];
  StreamSubscription<void>? _sourcePolicyChanges;
  Timer? _sourcePolicyTimer;
  Future<void>? _sourcePolicyRefresh;
  final _closeHooks = <Future<void> Function()>{};

  void Function() addCloseHook(Future<void> Function() hook) {
    if (_closing != null) throw StateError('Application services are closing');
    _closeHooks.add(hook);
    return () => _closeHooks.remove(hook);
  }

  static Future<AppServices> create({
    Directory? dataDirectory,
    BookConfiguredAssistant? configuredBookAssistant,
    LocalSpeechSynthesis? modelSpeechSynthesis,
  }) async {
    if (_failedOwners.isNotEmpty) throw const ApplicationRestartRequired();
    final directory = dataDirectory ?? await getApplicationSupportDirectory();
    await directory.create(recursive: true);
    final ownership = Platform.isWindows
        ? await ApplicationOwnership.acquire(directory)
        : null;
    final services = AppServices.scoped(
      directory,
      AppDatabase(File(p.join(directory.path, 'zero-player.sqlite'))),
      configuredBookAssistant: configuredBookAssistant,
      modelSpeechSynthesis: modelSpeechSynthesis,
      enableModelTransport: true,
      bookReadingAssistant: BookReadingAssistant(
        const ExtractiveBookAssistant(),
        budget: ExtractiveBookAssistant.dailyBudget,
        purposes: ExtractiveBookAssistant.purposes,
        supportsCustomPrompts: false,
      ),
    );
    services._ownership = ownership;
    try {
      await services._initialize();
      return services;
    } catch (startupError, startupStack) {
      try {
        await services.close();
      } catch (error, stack) {
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: error,
            stack: stack,
            library: 'startup cleanup',
          ),
        );
        Error.throwWithStackTrace(
          ApplicationRestartRequired(
            startupError: startupError,
            cleanupError: error,
          ),
          startupStack,
        );
      }
      rethrow;
    }
  }

  Future<void> _initialize() async {
    final services = this;
    await services.supervision.load();
    await services.lanAccess.load();
    await services.settings.load();
    await services.builtins.initialize();
    await services.sources.all(includeSuppressed: true);
    _sourcePolicyChanges = db
        .changesFor(const {'sources', 'source_overrides', 'source_memberships'})
        .listen((_) {
          _sourcePolicyTimer ??= Timer(const Duration(milliseconds: 100), () {
            _sourcePolicyTimer = null;
            if (_closing == null) {
              _sourcePolicyRefresh =
                  (_sourcePolicyRefresh ?? Future<void>.value())
                      .then((_) async {
                        if (_closing == null) {
                          await sources.all(includeSuppressed: true);
                        }
                      })
                      .catchError((Object _) {});
            }
          });
        });
    await services.builtinLive.initialize();
    await services.store.initialize();
    LocalErrorLog.attach(File(p.join(root.path, 'runtime-errors.json')));
    await services.platform.initialize(
      windowState: File(p.join(root.path, 'window.json')),
    );
    services.platform.desktop?.shutdown = services.close;
    await services.platform.enableRadioTray(services._backgroundAudio);
    await services.downloadScheduler.initialize();
    services.settings.addListener(services._applySettings);
    services._applySettings();
  }

  void _applySettings() {
    store.maxBytes = settings.value.cacheMiB * 1024 * 1024;
    final cache = _books?.coverCache;
    if (cache != null) {
      unawaited(
        cache
            .setMaxMiB(settings.value.bookCoverCacheMiB)
            .onError(
              (Object error, StackTrace stack) =>
                  debugPrint('书籍封面缓存设置失败: $error'),
            ),
      );
    }
  }

  Future<CatalogItem> detail(
    String sourceId,
    String remoteId, {
    CancellationToken? cancellation,
  }) => withLinkedCancellation(mediaModuleAccess('/'), cancellation, (
    token,
  ) async {
    final source = await sources.find(sourceId);
    token.check();
    if (source == null) throw const FormatException('此来源已移除，请重新搜索作品');
    final watch = Stopwatch()..start();
    try {
      final item = await createVodProvider(
        source,
        network,
        policy: contentPolicy,
        cancellation: token,
      ).detail(remoteId);
      token.check();
      if (item.sourceId != sourceId || item.id != remoteId) {
        throw const FormatException('返回的影片或渠道与所选详情不一致');
      }
      await sources.health(
        sourceId,
        null,
        latencyMs: watch.elapsedMilliseconds,
      );
      await rememberContent(db, item);
      token.check();
      contentPolicy.requireItem(item);
      return item;
    } on RemoteFailure catch (failure) {
      token.check();
      await sources.health(sourceId, failure);
      rethrow;
    }
  });

  Future<void> close() => _closing ??= _close();

  Future<void> closeSafely() async {
    try {
      await close().timeout(const Duration(seconds: 10));
    } catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'application shutdown',
        ),
      );
    }
  }

  Future<void> _close() async {
    try {
      await closeResources([
        () async {
          for (final token in _mediaAccess.values.toList()) {
            token.cancel();
          }
          await _automaticRefresh;
        },
        () => _ownership?.channel.close(),
        () async {
          _sourcePolicyTimer?.cancel();
          await _sourcePolicyChanges?.cancel();
          await _sourcePolicyRefresh;
        },
        () async {
          await platform.radioTray?.dispose();
        },
        () => _backgroundAudio.dispose(),
        () async {
          await _readerSpeech?.stop();
          _readerSpeech?.dispose();
        },
        () => _speechClipOutput?.close(),
        () async {
          await _musicBrowser?.close();
        },
        () => _musicRecommendations?.close(),
        () => _audiobookPlayer?.close(),
        () => _bookDownloads?.close(),
        () => _bookSiteMonitor?.close(),
        () => _publications?.close(),
        () => _books?.close(),
        () => _modelTransport?.close(),
        () async {
          await _musicOpenApi?.close();
        },
        () async {
          await _musicPlayer?.close();
        },
        () async {
          await _musicDownloads?.close();
        },
        () async {
          await _musicLibrary?.close();
        },
        () async {
          await _radioPlayer?.close();
        },
        () => radio.close(),
        ..._closeHooks,
        () => _closeHooks.clear(),
        () => _activityRevision.dispose(),
        () => awesomeZhuiju.close(),
        () => subscriptions.close(),
        () => builtinLive.close(),
        () => liveProbe.close(),
        () => downloadScheduler.close(),
        () => sourceMonitor.close(),
        () => settings.removeListener(_applySettings),
        () => contentFilter.close(),
        () => offline.close(),
        () => gateway.close(),
        () => posters.close(),
        () => synopses.close(),
        () => http.close(),
        () => _requestScheduler.close(),
        () => lanAccess.close(),
        () => platform.dispose(),
        () => contentPolicy.dispose(),
        () => settings.close(),
        () => installationAccess.close(),
        () => _externalSharingPolicy?.close(),
        () => supervision.close(),
      ], closeStorage: db.close);
      await _ownership?.close();
      _ownership = null;
    } catch (_) {
      final ownership = _ownership;
      if (ownership != null) _failedOwners.add(ownership);
      rethrow;
    }
  }
}
