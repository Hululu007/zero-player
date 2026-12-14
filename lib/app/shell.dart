import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:go_router/go_router.dart';
import 'app_services.dart';
import 'application_fullscreen.dart';
import 'app_layout.dart';
import 'mobile_bottom_navigation.dart';
import 'reading_navigation.dart';
import 'app_destinations.dart';
import 'module_sources.dart';
import 'module_search.dart';
import '../features/books/presentation/book_download_management_page.dart';
import '../features/books/presentation/book_page_route.dart';
import '../features/radio/presentation/radio_mini_player.dart';
import '../features/music/presentation/music_player.dart';
import '../features/books/presentation/audiobook_player_page.dart';
import '../features/settings/presentation/settings_page.dart';

const _destinations = [
  ('/discover', '发现', Icons.explore_outlined),
  ('/', '影院', Icons.movie_outlined),
  ('/live', '直播', Icons.live_tv),
  ('/radio', '广播', Icons.radio_outlined),
  ('/music', '音乐', Icons.library_music_outlined),
  ...readingDestinations,
  ('/history', '记录', Icons.history),
  ('/downloads', '下载', Icons.download_outlined),
  ('/cloud-resources', '网盘资源下载', Icons.cloud_download_outlined),
  ('/local', '本地', Icons.video_file_outlined),
  ('/settings', '设置', Icons.settings_outlined),
];

final class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    required this.services,
    required this.location,
    required this.child,
    required this.scaffoldKey,
    this.onKeyboardBack,
    this.onKeyboardEscape,
  });
  final AppServices services;
  final String location;
  final Widget child;
  final GlobalKey<ScaffoldState> scaffoldKey;
  final VoidCallback? onKeyboardBack;
  final VoidCallback? onKeyboardEscape;
  @override
  State<AppShell> createState() => _AppShellState();
}

final class _AppShellState extends State<AppShell> {
  GlobalKey<ScaffoldState> get _scaffold => widget.scaffoldKey;
  final _focus = FocusNode();
  final _search = ModuleSearchDispatcher();
  Timer? _hoverTimer;
  bool _hoverOpened = false;
  bool _barVisible = true;
  int get _index => _destinations
      .indexWhere((d) => d.$1 == widget.location)
      .clamp(0, _destinations.length - 1);
  @override
  void initState() {
    super.initState();
    widget.services.platform.appFullscreen.addListener(_fullscreenChanged);
  }

  void _fullscreenChanged() {
    _hoverTimer?.cancel();
    _hoverOpened = false;
    setState(() => _barVisible = true);
    _scaffold.currentState?.closeDrawer();
  }

  @override
  void dispose() {
    _hoverTimer?.cancel();
    _focus.dispose();
    widget.services.platform.appFullscreen.removeListener(_fullscreenChanged);
    super.dispose();
  }

  void _open({bool hover = false}) {
    setState(() => _barVisible = true);
    _hoverOpened = hover;
    _scaffold.currentState?.openDrawer();
  }

  void _navigate(String path) {
    _scaffold.currentState?.closeDrawer();
    if (!widget.services.moduleEnabled(path) ||
        (isReadingDestination(path) &&
            !widget.services.availableDestination(path))) {
      return;
    }
    context.go(path, extra: AppNavigationOrigin.root);
  }

  void _focusSearch() {
    _scaffold.currentState?.closeDrawer();
    if (!widget.services.moduleEnabled(widget.location)) return;
    if (_search.focusSearch(widget.location)) return;
    if (widget.location == '/' || widget.location == '/discover') {
      context.push('/search');
    }
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: widget.services.platform.appFullscreen,
    builder: (context, full, _) => ListenableBuilder(
      listenable: widget.services.settings,
      builder: (context, _) {
        final wide = !usesCompactNavigation(context, widget.services.platform);
        return _appFrame(full: full, wide: wide);
      },
    ),
  );

  Widget _appFrame({required bool full, required bool wide}) {
    return CallbackShortcuts(
      bindings: {
        if (widget.onKeyboardBack case final back?) ...{
          const SingleActivator(LogicalKeyboardKey.escape):
              widget.onKeyboardEscape ?? back,
          const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): back,
        },
        const SingleActivator(LogicalKeyboardKey.keyM, control: true): _open,
        const SingleActivator(LogicalKeyboardKey.contextMenu): _open,
        const SingleActivator(LogicalKeyboardKey.keyK, control: true):
            _focusSearch,
      },
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        child: Scaffold(
          key: _scaffold,
          drawer: _drawer(),
          drawerEnableOpenDragGesture: false,
          body: SafeArea(
            child: Column(
              children: [
                ClipRect(
                  child: AnimatedAlign(
                    alignment: Alignment.topCenter,
                    heightFactor: _barVisible ? 1 : 0,
                    duration: _animationDuration(context),
                    child: IgnorePointer(
                      ignoring: !_barVisible,
                      child: ExcludeSemantics(
                        excluding: !_barVisible,
                        child: ExcludeFocus(
                          excluding: !_barVisible,
                          child: _appBar(wide),
                        ),
                      ),
                    ),
                  ),
                ),
                _pageBody(wide),
                ListenableBuilder(
                  listenable: widget.services.activityServices,
                  builder: (context, _) {
                    final radio = widget.services.radioPlayerIfCreated;
                    final music = widget.services.musicPlayerIfCreated;
                    return Column(
                      children: [
                        if (widget.location != '/radio' &&
                            radio != null &&
                            widget.services.moduleEnabled('/radio'))
                          RadioMiniPlayer(controller: radio),
                        if (widget.location != '/music' &&
                            music != null &&
                            widget.services.moduleEnabled('/music'))
                          MusicPlayer(controller: music, compact: true),
                      ],
                    );
                  },
                ),
                AudiobookMiniPlayer(services: widget.services),
              ],
            ),
          ),
          bottomNavigationBar: _navigationBar(wide: wide),
        ),
      ),
    );
  }

  Duration _animationDuration(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context)
      ? Duration.zero
      : const Duration(milliseconds: 180);

  Widget? _navigationBar({required bool wide}) {
    if (wide || MediaQuery.viewInsetsOf(context).bottom > 0) return null;
    return MobileBottomNavigation(
      location: widget.location,
      primaryOptions: [
        for (final destination in _destinations)
          if (const {'/discover', '/', '/music'}.contains(destination.$1) &&
              widget.services.moduleEnabled(destination.$1))
            destination,
      ],
      readingOptions: _readingOptions,
      onNavigate: _navigate,
      onMore: _open,
    );
  }

  Widget _pageBody(bool wide) => Expanded(
    child: NotificationListener<ScrollUpdateNotification>(
      onNotification: _onScroll,
      child: Stack(
        children: [
          Positioned.fill(
            child: ModuleSearchScope(
              dispatcher: _search,
              child: FocusTraversalGroup(child: widget.child),
            ),
          ),
          if (wide && !_barVisible)
            Positioned(
              left: 12,
              top: 8,
              child: IconButton.filled(
                tooltip: '展开导航',
                onPressed: _open,
                icon: const Icon(Icons.menu),
              ),
            ),
          if (wide && !widget.services.platform.mobile)
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: 10,
              child: MouseRegion(
                onEnter: (_) {
                  _hoverTimer?.cancel();
                  _hoverTimer = Timer(
                    const Duration(milliseconds: 250),
                    () => _open(hover: true),
                  );
                },
                onExit: (_) => _hoverTimer?.cancel(),
                child: const SizedBox.expand(),
              ),
            ),
        ],
      ),
    ),
  );

  bool _onScroll(ScrollUpdateNotification notification) {
    if (notification.depth != 0 || notification.metrics.axis != Axis.vertical) {
      return false;
    }
    if (!usesCompactNavigation(context, widget.services.platform) &&
        isReadingDestination(widget.location)) {
      return false;
    }
    final delta = notification.scrollDelta ?? 0;
    final scrollingUp =
        delta < -2 &&
        (notification.dragDetails != null ||
            (notification.context != null &&
                Scrollable.maybeOf(
                      notification.context!,
                    )?.position.userScrollDirection ==
                    ScrollDirection.forward));
    // Lazy layout can correct pixels backwards at End/resize. That is not an
    // upward gesture and must not reopen the bar and change the extent again.
    final visible = notification.metrics.pixels <= 24 || scrollingUp
        ? true
        : delta > 2
        ? false
        : _barVisible;
    if (visible != _barVisible) setState(() => _barVisible = visible);
    return false;
  }

  @override
  void didUpdateWidget(covariant AppShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.location != widget.location) {
      _barVisible = true;
      final location = widget.location;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || widget.location != location) return;
        final focusedContext = FocusManager.instance.primaryFocus?.context;
        if (focusedContext == null ||
            !focusedContext.mounted ||
            !TickerMode.getValuesNotifier(focusedContext).value.enabled) {
          _focus.requestFocus();
        }
      });
      if (widget.location == '/') {
        final channel = widget.services.settings.value.homeChannel;
        widget.services.searchSourceId = channel.isEmpty ? null : channel;
      }
    }
  }

  PreferredSizeWidget _appBar(bool wide) => AppBar(
    primary: false,
    toolbarHeight: wide ? null : 48,
    leadingWidth: wide ? 108 : 56,
    leading: wide
        ? Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 0, 8),
            child: Tooltip(
              message: '展开导航 (Ctrl+M)',
              child: FilledButton.icon(
                onPressed: _open,
                icon: const Icon(Icons.menu, size: 20),
                label: const Text('菜单'),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
              ),
            ),
          )
        : IconButton.filled(
            style: IconButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.primary,
              foregroundColor: Theme.of(context).colorScheme.onPrimary,
            ),
            tooltip: '展开导航 (Ctrl+M)',
            onPressed: _open,
            icon: const Icon(Icons.menu),
          ),
    title: Text(
      wide
          ? 'ZERO PLAYER  /  ${_destinations[_index].$2}'
          : _destinations[_index].$2,
      style: wide ? null : Theme.of(context).textTheme.titleMedium,
    ),
    actions: [
      if (wide) AppFullscreenButton(platform: widget.services.platform),
      if (SettingsModule.forPath(widget.location) case final module?)
        IconButton(
          tooltip: '本模块设置',
          icon: const Icon(Icons.settings_outlined),
          onPressed: () => showModuleSettings(context, widget.services, module),
        ),
      if (widget.location == publicationReadingPath &&
          widget.services.availableDestination(publicationReadingPath)) ...[
        IconButton(
          tooltip: '下载任务',
          icon: const Icon(Icons.download_outlined),
          onPressed: () => context.go('$publicationReadingPath?tab=tasks'),
        ),
        IconButton(
          tooltip: '渠道管理',
          icon: const Icon(Icons.dns_outlined),
          onPressed: () => context.go('$publicationReadingPath?tab=sources'),
        ),
      ],
      if (isReadingDestination(widget.location) &&
          widget.location != publicationReadingPath)
        IconButton(
          tooltip: '下载任务',
          icon: const Icon(Icons.download_outlined),
          onPressed: () => Navigator.of(context, rootNavigator: true).push(
            BookPageRoute<void>(
              builder: (_) => BookDownloadManagementPage(
                services: widget.services,
                initialKind: bookReadingKind(widget.location),
              ),
            ),
          ),
        ),
      if (widget.location != publicationReadingPath &&
          widget.location != '/discover')
        IconButton(
          tooltip: '渠道管理',
          onPressed: () =>
              showModuleSources(context, widget.services, widget.location),
          icon: const Icon(Icons.dns_outlined),
        ),
    ],
  );

  Widget _drawer() => MouseRegion(
    onExit: (_) {
      if (_hoverOpened) _scaffold.currentState?.closeDrawer();
    },
    child: Drawer(
      width: 280,
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            ListTile(
              leading: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Image.asset(
                  'assets/brand/logo.jpg',
                  width: 44,
                  height: 44,
                ),
              ),
              title: const Text('ZERO PLAYER'),
              trailing: IconButton(
                tooltip: '收起导航',
                onPressed: () => _scaffold.currentState?.closeDrawer(),
                icon: const Icon(Icons.menu_open),
              ),
            ),
            const SizedBox(height: 24),
            for (final destination in _destinations)
              if (destination == readingDestinations.first &&
                  _readingOptions.isNotEmpty)
                _readingMenu()
              else if (!isReadingDestination(destination.$1) &&
                  widget.services.moduleEnabled(destination.$1))
                _navigationTile(destination),
          ],
        ),
      ),
    ),
  );

  List<(String, String, IconData)> get _readingOptions => [
    for (final destination in readingDestinations)
      if (widget.services.availableDestination(destination.$1)) destination,
  ];

  Widget _readingMenu() => ExpansionTile(
    key: const PageStorageKey('reading-navigation'),
    initiallyExpanded: isReadingDestination(widget.location),
    leading: const Icon(readingIcon),
    title: const Text('阅读'),
    expandedAlignment: Alignment.centerLeft,
    childrenPadding: const EdgeInsets.only(left: 24),
    children: [
      for (final destination in _readingOptions) _navigationTile(destination),
    ],
  );

  Widget _navigationTile((String, String, IconData) destination) {
    final (path, label, icon) = destination;
    final selected = widget.location == path;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: ListTile(
        autofocus: selected,
        selected: selected,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        selectedTileColor: Theme.of(context).colorScheme.primaryContainer,
        leading: Icon(icon),
        title: Text(label),
        minTileHeight: 52,
        onTap: () => _navigate(path),
      ),
    );
  }
}
