import '../core/platform/foreground_workload.dart';
import '../features/playback/presentation/local_video_page.dart';
import 'local_open_startup.dart';
import 'dart:async';
import 'dart:io';
import 'status_notifications.dart';
import '../features/supervision/presentation/supervision_page.dart';
import 'dart:ui' show AppExitResponse;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../features/catalog/presentation/detail_page.dart';
import '../features/discovery/presentation/discovery_page.dart';
import '../features/discovery/presentation/release_calendar_page.dart';
import '../features/live/presentation/live_page.dart';
import '../features/radio/presentation/radio_page.dart';
import '../features/music/presentation/music_page.dart';
import '../features/books/domain/book.dart';
import '../features/books/presentation/books_page.dart';
import '../features/publications/presentation/cloud_resources_page.dart';
import '../features/publications/presentation/publications_page.dart';
import '../features/playback/application/playback_controller.dart';
import '../features/playback/presentation/player_page.dart';
import '../features/search/presentation/search_page.dart';
import '../features/settings/presentation/settings_page.dart';
import '../features/sources/presentation/sources_page.dart';
import 'app_services.dart';
import '../features/books/presentation/reader_speech_mini_player.dart';
import 'shell.dart';
import 'app_theme.dart';
import 'application_fullscreen.dart';
import 'list_keyboard_navigation.dart';
import 'app_back_dispatcher.dart';
import 'app_layout.dart';
import 'media_library_hub.dart';
import 'reading_navigation.dart';
import 'app_destinations.dart';
import 'app_discover_page.dart';

final class ProductApp extends ConsumerStatefulWidget {
  const ProductApp({super.key});
  @override
  ConsumerState<ProductApp> createState() => _ProductAppState();
}

final class _ProductAppState extends ConsumerState<ProductApp>
    with WidgetsBindingObserver {
  late final AppServices services;
  late final GoRouter router;
  late final AppBackDispatcher backDispatcher;
  final _moduleRouting = ValueNotifier(0);
  ({
    bool local,
    (bool, bool, bool) books,
    bool publications,
    bool cloud,
    (bool, bool, bool, bool) media,
  })?
  _modulePreferences;
  bool? _publicationAutomaticImport, _subscriptionAutoRefresh;
  final _shellScaffold = GlobalKey<ScaffoldState>();
  final _appMessenger = GlobalKey<ScaffoldMessengerState>();
  StreamSubscription<String>? _localOpens;
  int _openSequence = 0;
  String _publicationParent = '/discover';
  String _cloudParent = '/discover';
  String _lastShellLocation = '/discover';
  StatusNotifications? _status;
  VoidCallback? _removeStatusHook;
  @override
  void initState() {
    super.initState();
    services = ref.read(servicesProvider);
    PaintingBinding.instance.imageCache
      ..maximumSize = 120
      ..maximumSizeBytes = 64 * 1024 * 1024;
    WidgetsBinding.instance.addObserver(this);
    router = _createRouter();
    _localOpens = services.localOpenRequests.listen((path) {
      unawaited(_activateLocal(path));
    });
    backDispatcher = AppBackDispatcher(
      router: router,
      platform: services.platform,
      shutdown: services.closeSafely,
      closeDrawer: _closeDrawer,
      leaveFullscreen: () async {
        if (services.platform.android ||
            !services.platform.appFullscreen.value) {
          return false;
        }
        await services.platform.setAppFullscreen(false);
        return true;
      },
      returnToRoot: () {
        router.go(
          router.state.uri.path == '/cloud-resources'
              ? _cloudParent
              : '/discover',
        );
      },
    );
    services.sourceMonitor.start();
    services.settings.addListener(_syncModuleSettings);
    _syncModuleSettings();
    if (Platform.isAndroid) {
      _status = StatusNotifications(services);
      _removeStatusHook = services.addCloseHook(() async => _status?.close());
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (services.settings.value.startFullscreen) {
        unawaited(_startFullscreen());
      }
      if (Platform.isAndroid) unawaited(_showInterruptedBookExport());
    });
  }

  Future<void> _showInterruptedBookExport() async {
    final messenger = _appMessenger.currentState;
    if (messenger == null) return;
    final interrupted = await services.platform.takeInterruptedBookExport();
    if (!mounted || !messenger.mounted || !interrupted) return;
    messenger.showSnackBar(
      const SnackBar(
        content: Text('上次另存意外中断，目标文件可能不完整，请检查后重新另存'),
        duration: Duration(seconds: 8),
      ),
    );
  }

  void _syncModuleSettings() {
    final preferences = services.settings.value;
    final next = (
      local: preferences.localVideoEnabled,
      books: (
        preferences.networkNovelsEnabled,
        preferences.networkComicsEnabled,
        preferences.networkAudiobooksEnabled,
      ),
      publications: preferences.publicationsEnabled,
      cloud: preferences.cloudResourcesEnabled,
      media: (
        preferences.cinemaEnabled,
        preferences.liveEnabled,
        preferences.radioEnabled,
        preferences.musicEnabled,
      ),
    );
    final previous = _modulePreferences;
    _modulePreferences = next;
    if (previous?.books != next.books) {
      _trackModuleSettings(services.syncBookModules(), 'reading');
    }
    if (previous?.media != next.media ||
        _subscriptionAutoRefresh != preferences.subscriptionAutoRefresh) {
      _subscriptionAutoRefresh = preferences.subscriptionAutoRefresh;
      _trackModuleSettings(services.syncMediaModules(), 'media');
    }
    if (previous?.publications != next.publications ||
        _publicationAutomaticImport != preferences.publicationAutomaticImport) {
      _publicationAutomaticImport = preferences.publicationAutomaticImport;
      _trackModuleSettings(services.syncPublicationModule(), 'publication');
    }
    if (previous != null && next != previous) _refreshModuleRoute();
  }

  void _refreshModuleRoute() {
    if (router.routerDelegate.currentConfiguration.isNotEmpty) {
      final state = router.state;
      if (state.uri.path == '/player') {
        // A refresh reconstructs pushed routes from restorable state.
        // Playback requests can own in-memory media handles.
        if (state.extra is! PlaybackRequest) {
          router.go('/discover');
        } else if (_moduleRedirect(state) case final destination?) {
          router.go(destination);
        }
        return;
      }
    }
    _moduleRouting.value++;
  }

  void _trackModuleSettings(Future<void> pending, String area) => unawaited(
    pending.catchError((Object error, StackTrace stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: '$area module lifecycle',
        ),
      );
    }),
  );

  bool _closeDrawer() {
    final scaffold = _shellScaffold.currentState;
    if (scaffold == null ||
        !scaffold.isDrawerOpen ||
        ModalRoute.of(scaffold.context)?.isCurrent != true) {
      return false;
    }
    scaffold.closeDrawer();
    return true;
  }

  Future<void> _desktopBack() async {
    await backDispatcher.invokeCallback(Future.value(false));
  }

  Future<void> _desktopEscape() async {
    await backDispatcher.invokeEscape();
  }

  bool _exiting = false;
  Future<void> _activateLocal(String path) async {
    final sequence = ++_openSequence;
    if (!mounted || _exiting) return;
    try {
      // Hidden applications cannot produce a frame until the native window wakes.
      await services.platform.revealWindow();
      if (!mounted || _exiting || sequence != _openSequence) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _exiting || sequence != _openSequence) return;
        router.go(
          Uri(
            path: '/local',
            queryParameters: {'path': path, 'open': '$sequence'},
          ).toString(),
        );
      });
      WidgetsBinding.instance.scheduleFrame();
    } catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'file activation',
        ),
      );
    }
  }

  GoRoute _bookRoute(String path, BookKind kind) => GoRoute(
    path: path,
    builder: (context, _) => BooksPage(
      services: services,
      kind: kind,
      onOpenModule: (target) => context.go(bookReadingPath(target)),
    ),
  );

  String _initialLocation() {
    final path = LocalOpenStartup.path;
    LocalOpenStartup.path = null;
    if (path != null) {
      return Uri(path: '/local', queryParameters: {'path': path}).toString();
    }
    final home = services.settings.value.appHome;
    return services.availableDestination(home) ? home : '/discover';
  }

  GoRouter _createRouter() => GoRouter(
    initialLocation: _initialLocation(),
    refreshListenable: _moduleRouting,
    redirect: (_, state) => _moduleRedirect(state),
    routes: [
      StatefulShellRoute.indexedStack(
        builder: (context, state, child) {
          final location = state.uri.toString();
          final rootEntry = state.extra == AppNavigationOrigin.root;
          if (rootEntry && state.uri.path == '/cloud-resources') {
            _cloudParent = '/discover';
          } else if (state.uri.path == '/cloud-resources' &&
              Uri.parse(_lastShellLocation).path != '/cloud-resources' &&
              !(Uri.parse(_lastShellLocation).path == publicationReadingPath &&
                  Uri.parse(_publicationParent).path == '/cloud-resources')) {
            _cloudParent = _lastShellLocation;
          }
          _lastShellLocation = location;
          if (rootEntry && state.uri.path == publicationReadingPath) {
            _publicationParent = '/discover';
          } else if (state.uri.path != publicationReadingPath) {
            _publicationParent = location;
          }
          return AppShell(
            scaffoldKey: _shellScaffold,
            services: services,
            location: state.uri.path,
            onKeyboardBack: services.platform.android ? null : _desktopBack,
            onKeyboardEscape: services.platform.android ? null : _desktopEscape,
            child: child,
          );
        },
        branches: [
          for (final route in <RouteBase>[
            GoRoute(
              path: '/discover',
              builder: (_, state) => AppDiscoverPage(
                services: services,
                unavailablePath: state.uri.queryParameters['unavailable'],
              ),
            ),
            GoRoute(
              path: '/',
              builder: (_, state) => _enabledMedia(
                '/',
                () => ListenableBuilder(
                  listenable: router.routerDelegate,
                  builder: (context, _) => DiscoveryPage(
                    services: services,
                    visible:
                        router.routerDelegate.state.uri.path == '/' &&
                        (ModalRoute.isCurrentOf(context) ?? true),
                  ),
                ),
              ),
            ),
            GoRoute(
              path: '/search',
              builder: (_, state) => _enabledMedia(
                '/',
                () => PageListNavigation(
                  child: SearchPage(
                    key: ValueKey('search:${state.uri}'),
                    services: services,
                    initial: state.uri.queryParameters['q'] ?? '',
                    preferredSourceId:
                        state.uri.queryParameters['source'] ??
                        services.searchSourceId,
                  ),
                ),
              ),
            ),
            GoRoute(
              path: '/live',
              builder: (_, _) =>
                  _enabledMedia('/live', () => LivePage(services: services)),
            ),
            GoRoute(
              path: '/radio',
              builder: (_, _) =>
                  _enabledMedia('/radio', () => RadioPage(services: services)),
            ),
            GoRoute(
              path: '/music',
              builder: (_, _) =>
                  _enabledMedia('/music', () => MusicPage(services: services)),
            ),
            _bookRoute('/reading', BookKind.text),
            _bookRoute('/audiobooks', BookKind.audio),
            _bookRoute('/comics', BookKind.comic),
            _publicationRoute(),
            GoRoute(
              path: '/calendar',
              builder: (_, _) => _enabledMedia(
                '/',
                () => ReleaseCalendarPage(services: services),
              ),
            ),
            GoRoute(
              path: '/history',
              builder: (_, state) => PageListNavigation(
                child: MediaLibraryHub(services: services, downloads: false),
              ),
            ),
            GoRoute(
              path: '/local',
              builder: (_, state) => LocalVideoPage(
                key: ValueKey(state.uri.toString()),
                services: services,
                path: state.uri.queryParameters['path'],
                id: state.uri.queryParameters['id'],
              ),
            ),
            GoRoute(
              path: '/downloads',
              builder: (_, state) => PageListNavigation(
                child: MediaLibraryHub(services: services, downloads: true),
              ),
            ),
            _cloudResourcesRoute(),
            GoRoute(
              path: '/settings',
              builder: (_, state) =>
                  PageListNavigation(child: SettingsPage(services: services)),
            ),
          ])
            StatefulShellBranch(routes: [route]),
        ],
      ),
      ..._standaloneRoutes(),
    ],
  );

  String? _moduleRedirect(GoRouterState state) {
    final request = state.extra;
    final modulePath = switch (state.uri.path) {
      '/player' when request is PlaybackRequest => switch (request.kind) {
        PlaybackMediaKind.local => '/local',
        PlaybackMediaKind.live => '/live',
        _ => '/',
      },
      '/sources' || '/detail' || '/search' || '/calendar' => '/',
      final path when path.startsWith('/detail/') => '/',
      final path => path,
    };
    return services.moduleEnabled(modulePath)
        ? null
        : Uri(
            path: '/discover',
            queryParameters: {'unavailable': modulePath},
          ).toString();
  }

  Widget _enabledMedia(String path, Widget Function() page) =>
      ListenableBuilder(
        listenable: services.settings,
        builder: (_, _) => services.moduleEnabled(path)
            ? KeyedSubtree(
                key: ObjectKey(services.mediaModuleAccess(path)),
                child: page(),
              )
            : const SizedBox.shrink(),
      );

  GoRoute _cloudResourcesRoute() => GoRoute(
    path: '/cloud-resources',
    builder: (_, _) => ListenableBuilder(
      listenable: services.settings,
      builder: (_, _) {
        if (!services.moduleEnabled('/cloud-resources')) {
          return const SizedBox.shrink();
        }
        final module = services.publications;
        final available = services.availableDestination(publicationReadingPath);
        return ValueListenableBuilder(
          valueListenable: module.cloudAccess,
          builder: (_, access, _) => CloudResourcesPage(
            key: ObjectKey(access),
            module: module,
            wrapList: (child) => PageListNavigation(child: child),
            onOpenLibrary: available
                ? () => router.go('$publicationReadingPath?tab=library')
                : null,
            onOpenTasks: available
                ? () => router.go('$publicationReadingPath?tab=tasks')
                : null,
          ),
        );
      },
    ),
  );

  GoRoute _publicationRoute() => GoRoute(
    path: publicationReadingPath,
    builder: (_, _) => services.platform.television
        ? const Center(child: Text('电视端暂不提供出版图书，请在手机或电脑上使用。'))
        : ListenableBuilder(
            listenable: Listenable.merge([
              router.routerDelegate,
              services.settings,
            ]),
            builder: (_, _) => !services.moduleEnabled(publicationReadingPath)
                ? const SizedBox.shrink()
                : PublicationsPage(
                    module: services.publications,
                    books: services.books,
                    platform: services.platform,
                    visible:
                        router.routerDelegate.state.uri.path ==
                        publicationReadingPath,
                    entry: switch (router
                        .routerDelegate
                        .state
                        .uri
                        .queryParameters['tab']) {
                      'library' => PublicationPageEntry.library,
                      'tasks' => PublicationPageEntry.tasks,
                      'sources' => PublicationPageEntry.sources,
                      _ => null,
                    },
                    onBack: () => router.go(_publicationParent),
                  ),
          ),
  );

  List<RouteBase> _standaloneRoutes() => [
    GoRoute(
      path: '/supervision',
      builder: (_, state) => SupervisionPage(services: services),
    ),
    GoRoute(
      path: '/sources',
      builder: (_, state) =>
          PageListNavigation(child: SourcesPage(services: services)),
    ),
    GoRoute(
      path: '/detail/:source/:id',
      builder: (_, state) => DetailPage(
        services: services,
        sourceId: state.pathParameters['source']!,
        remoteId: state.pathParameters['id']!,
      ),
    ),
    GoRoute(
      path: '/player',
      redirect: (_, state) => state.extra is PlaybackRequest ? null : '/',
      builder: (_, state) => switch (state.extra) {
        final PlaybackRequest request when _moduleRedirect(state) == null =>
          PlayerPage(services: services, request: request),
        _ => const SizedBox.shrink(),
      },
    ),
  ];

  Future<void> _startFullscreen() async {
    try {
      await services.platform.setAppFullscreen(true);
    } catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'application fullscreen',
          context: ErrorDescription('while entering startup fullscreen'),
        ),
      );
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _status?.invalidate();
    ForegroundWorkload.instance.setForeground(
      state == AppLifecycleState.resumed,
    );
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      services.lockOpenBookVault();
    }
    if (state == AppLifecycleState.detached) {
      _exiting = true;
      unawaited(services.closeSafely());
      return;
    }
    if (state == AppLifecycleState.inactive) return;
    unawaited(
      services.downloadScheduler.setForeground(
        state == AppLifecycleState.resumed,
      ),
    );
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async {
    _exiting = true;
    final response = await services.platform.requestAppExit(
      services.closeSafely,
    );
    if (response == AppExitResponse.cancel) _exiting = false;
    return response;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    services.settings.removeListener(_syncModuleSettings);
    unawaited(_localOpens?.cancel());
    _removeStatusHook?.call();
    _status?.close();
    router.dispose();
    _moduleRouting.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: services.settings,
    builder: (context, _) {
      final tv =
          services.platform.television ||
          (services.settings.value.mode == 'television' &&
              !usesCompactNavigation(context, services.platform));
      return MaterialApp.router(
        title: 'Zero Player',
        scaffoldMessengerKey: _appMessenger,
        debugShowCheckedModeBanner: false,
        routerDelegate: router.routerDelegate,
        routeInformationParser: router.routeInformationParser,
        routeInformationProvider: router.routeInformationProvider,
        backButtonDispatcher: backDispatcher,
        onNavigationNotification: (notification) {
          // Root exit requires confirmation even when nested navigators cannot pop.
          unawaited(
            SystemNavigator.setFrameworkHandlesBack(
              services.platform.android || notification.canHandlePop,
            ),
          );
          return true;
        },
        theme: buildAppTheme(
          Brightness.light,
          tv,
          services.settings.value.theme,
          font: services.settings.value.font,
        ),
        darkTheme: buildAppTheme(
          Brightness.dark,
          tv,
          services.settings.value.theme,
          font: services.settings.value.font,
        ),
        builder: (context, child) => CallbackShortcuts(
          bindings: {
            if (!services.platform.android) ...{
              const SingleActivator(LogicalKeyboardKey.escape): _desktopEscape,
              const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true):
                  _desktopBack,
            },
          },
          child: ApplicationFullscreen(
            platform: services.platform,
            onEscape: services.platform.android ? null : _desktopEscape,
            child: ReaderSpeechFrame(
              activity: services.activityServices,
              findPlayer: () => services.readerSpeechIfCreated,
              child: child!,
            ),
          ),
        ),
        themeMode: switch (services.settings.value.theme) {
          'light' => ThemeMode.light,
          'system' => ThemeMode.system,
          _ => ThemeMode.dark,
        },
      );
    },
  );
}
