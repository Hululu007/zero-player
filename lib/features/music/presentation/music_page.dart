import 'dart:async';
import 'dart:math';
import '../data/music_library.dart';
import 'package:flutter/material.dart';
import '../../../app/app_services.dart';
import '../../../app/module_search.dart';
import '../application/music_browser.dart';
import '../application/music_controller.dart';
import '../domain/music_track.dart';
import '../domain/music_match.dart';
import '../data/public_music_sources.dart';
import '../data/music_style_catalog.dart';
import 'music_player.dart';
import 'music_actions.dart';
import 'music_library_panel.dart';
import 'music_discovery.dart';
import 'music_source_selector.dart';
import 'music_style_playlists.dart';
import '../../../app/poster_image.dart';

final class MusicPage extends StatefulWidget {
  const MusicPage({super.key, required this.services});
  final AppServices services;
  @override
  State<MusicPage> createState() => _MusicPageState();
}

final class _MusicPageState extends State<MusicPage> {
  late final MusicBrowser browser = widget.services.musicBrowser;
  late final MusicController player = widget.services.musicPlayer;
  late final _query = TextEditingController(text: browser.query);
  final _searchFocus = FocusNode();
  final _scroll = ScrollController();
  ScrollPosition? _activeScroll;
  bool _showBackToTop = false;
  String? _scrollView;
  late String _view;
  (String, String?) _playlistEntry = ('neteasePlaylist', null);
  MusicStylePlaylist? _pendingPlaylist;
  String _searchKind = '综合';
  bool _phoneSearchExpanded = false;
  (String?, bool) _selection = (null, false);

  @override
  void initState() {
    super.initState();
    _selection = (player.selected?.key, player.playing);
    player.addListener(_updateSelection);
    _view = browser.query.isEmpty ? 'discover' : 'search';
    browser.addListener(_prepareSearchResults);
    widget.services.settings.addListener(_prepareSearchResults);
    _prepareSearchResults();
    unawaited(browser.load());
    unawaited(widget.services.musicLibrary.load());
    unawaited(widget.services.musicDownloads.load());
    if (browser.query.isEmpty &&
        widget.services.musicRecommendations.items.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(widget.services.musicRecommendations.initialize());
        }
      });
    }
  }

  void _search(String query, {int page = 1}) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _view = 'search';
      _phoneSearchExpanded = false;
    });
    _query.text = query;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    unawaited(browser.search(query, page: page));
  }

  void _focusSearch() {
    if (_view == 'discover') {
      if (MediaQuery.sizeOf(context).width < 620 && !_phoneSearchExpanded) {
        setState(() => _phoneSearchExpanded = true);
      }
    } else if (_view != 'search') {
      setState(() => _view = 'search');
    }
    focusModuleSearchField(_searchFocus, position: _activeScroll);
  }

  @override
  void dispose() {
    player.removeListener(_updateSelection);
    browser.removeListener(_prepareSearchResults);
    widget.services.settings.removeListener(_prepareSearchResults);
    _query.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _updateSelection() {
    final selection = (player.selected?.key, player.playing);
    if (_selection != selection) setState(() => _selection = selection);
  }

  void _prepareSearchResults() {
    if (browser.result.tracks.isEmpty) return;
    player.prepareResults(
      groupMusicTracks(
        browser.result.tracks.where(widget.services.music.allowed),
        enabled: widget.services.settings.value.musicAggregate,
      ),
    );
  }

  bool _trackScroll(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical || notification.depth != 0) {
      return false;
    }
    final scrollContext = notification.context;
    final position = scrollContext == null
        ? null
        : Scrollable.maybeOf(scrollContext)?.position;
    if (position == null) return false;
    final show = notification.metrics.pixels > 320;
    if (_activeScroll != position || _showBackToTop != show) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !position.hasPixels) return;
        setState(() {
          _activeScroll = position;
          _showBackToTop = show;
        });
      });
    }
    return false;
  }

  void _backToTop() {
    final position = _activeScroll;
    if (position == null || !position.hasPixels) return;
    unawaited(
      position.animateTo(
        0,
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  List<List<MusicTrack>> _groups(Iterable<MusicTrack> tracks) {
    if (_searchKind == '歌手' || _searchKind == '歌名') {
      final words = browser.query.toLowerCase().split(RegExp(r'\s+'));
      tracks = tracks.where((track) {
        final text = _searchKind == '歌手' ? track.artist : track.title;
        return words.every(text.toLowerCase().contains);
      });
    }
    return groupMusicTracks(
      tracks,
      enabled: widget.services.settings.value.musicAggregate,
    );
  }

  Future<void> _playResults(List<List<MusicTrack>> groups, int index) {
    player.prepareResults([groups[index], ...groups.skip(index + 1).take(2)]);
    return player.select(
      groups.map((group) => group.first).toList(),
      index,
      variants: {
        for (final group in groups)
          if (group.length > 1) group.first.key: group.skip(1).toList(),
      },
    );
  }

  @override
  Widget build(BuildContext context) => ModuleSearchTarget(
    path: '/music',
    onSearch: _focusSearch,
    child: _body(),
  );

  Widget _body() => ListenableBuilder(
    listenable: Listenable.merge([
      browser,
      widget.services.musicDownloads,
      widget.services.contentPolicy,
      widget.services.settings,
    ]),
    builder: (context, _) {
      if (_scrollView != _view) {
        _scrollView = _view;
        _activeScroll = null;
        _showBackToTop = false;
      }
      final downloads = widget.services.musicDownloads;
      final local = downloads.searchLocal(browser.query);
      final merged = {for (final track in local) track.key: track};
      for (final track in browser.result.tracks.where(
        widget.services.music.allowed,
      )) {
        merged.putIfAbsent(track.key, () => track);
      }
      final groups = _groups(merged.values);
      return PopScope(
        canPop: _view == 'discover' && !_phoneSearchExpanded,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) {
            FocusManager.instance.primaryFocus?.unfocus();
            setState(() {
              _phoneSearchExpanded = false;
              _pendingPlaylist = null;
              _view = 'discover';
            });
          }
        },
        child: Column(
          children: [
            if (_view != 'discover')
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => setState(() {
                    _phoneSearchExpanded = false;
                    _pendingPlaylist = null;
                    _view = 'discover';
                  }),
                  icon: const Icon(Icons.arrow_back),
                  label: const Text('音乐首页'),
                ),
              ),
            _tabs(),
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: NotificationListener<ScrollNotification>(
                      onNotification: _trackScroll,
                      child: _browseBody(context, groups),
                    ),
                  ),
                  if (_showBackToTop)
                    Positioned(
                      right: 16,
                      bottom: 16,
                      child: FloatingActionButton.small(
                        heroTag: 'music-back-to-top',
                        tooltip: '返回页首',
                        onPressed: _backToTop,
                        child: const Icon(Icons.vertical_align_top),
                      ),
                    ),
                ],
              ),
            ),
            MusicPlayer(controller: player),
          ],
        ),
      );
    },
  );

  Widget _browseBody(BuildContext context, List<List<MusicTrack>> groups) =>
      _view == 'discover'
      ? MusicDiscovery(
          services: widget.services,
          onSearch: _search,
          controls: _searchControls(groups),
          onPlaylists: (provider, section) => setState(() {
            _playlistEntry = (provider, section);
            _pendingPlaylist = null;
            _view = 'styles';
          }),
          onOpenPlaylist: (list) => setState(() {
            _playlistEntry = (list.provider, null);
            _pendingPlaylist = list;
            _view = 'styles';
          }),
        )
      : _view == 'styles'
      ? MusicStylePlaylists(
          services: widget.services,
          initialProvider: _playlistEntry.$1,
          initialSection: _playlistEntry.$2,
          initialPlaylist: _pendingPlaylist,
        )
      : _view != 'search'
      ? MusicLibraryPanel(services: widget.services, view: _view)
      : ListView.builder(
          key: const PageStorageKey('music-results'),
          controller: _scroll,
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          itemCount: groups.length + 2,
          itemBuilder: (context, index) {
            if (index == 0) return _header(context, groups);
            if (index == groups.length + 1) {
              return _footer(groups.isEmpty);
            }
            return _track(groups, index - 1);
          },
        );

  Widget _tabs() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        spacing: 8,
        children: [
          for (final item in const [
            ('discover', '发现音乐'),
            ('search', '搜索'),
            ('styles', '在线歌单'),
            ('playlists', '我的歌单'),
            ('history', '播放历史'),
            ('downloads', '离线音乐'),
          ])
            ChoiceChip(
              label: Text(item.$2),
              selected: _view == item.$1,
              onSelected: (_) {
                FocusManager.instance.primaryFocus?.unfocus();
                setState(() {
                  _playlistEntry = ('neteasePlaylist', null);
                  _pendingPlaylist = null;
                  _view = item.$1;
                  if (item.$1 == 'discover') _phoneSearchExpanded = false;
                });
                if (item.$1 == 'discover' &&
                    widget.services.musicRecommendations.items.isEmpty) {
                  unawaited(widget.services.musicRecommendations.initialize());
                }
              },
            ),
        ],
      ),
    ),
  );

  Widget _header(BuildContext context, List<List<MusicTrack>> groups) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('在线音乐', style: Theme.of(context).textTheme.headlineMedium),
      const SizedBox(height: 12),
      _searchControls(groups),
      Text('推荐搜索', style: Theme.of(context).textTheme.titleSmall),
      const SizedBox(height: 6),
      Wrap(
        spacing: 8,
        children: [
          for (final query in [
            '周杰伦',
            '陈奕迅',
            'Taylor Swift',
            'Adele',
            '钢琴',
            '爵士',
          ])
            ActionChip(label: Text(query), onPressed: () => _search(query)),
        ],
      ),
      const SizedBox(height: 12),
      Text(
        '搜索结果可逐首播放，或选择一首后按列表连续播放。',
        style: Theme.of(context).textTheme.bodySmall,
      ),
      const SizedBox(height: 12),
      if (browser.loading) const LinearProgressIndicator(),
      if (browser.sourceNotice case final notice?)
        Padding(padding: const EdgeInsets.only(top: 8), child: Text(notice)),
      if (browser.error case final message?) Text(message),
      if (browser.loading || browser.stopped)
        TextButton.icon(
          onPressed: browser.loading
              ? browser.stopSearch
              : browser.resumeSearch,
          icon: Icon(
            browser.loading ? Icons.stop_circle_outlined : Icons.play_arrow,
          ),
          label: Text(browser.loading ? '停止搜索' : '继续搜索'),
        )
      else if (browser.retryableSources.isNotEmpty)
        TextButton.icon(
          onPressed: browser.retryFailed,
          icon: const Icon(Icons.refresh),
          label: const Text('重试失败渠道'),
        )
      else if (browser.error != null && browser.completedSources == 0)
        TextButton(
          onPressed: () => _search(browser.query, page: browser.page),
          child: const Text('重试'),
        ),
      if (!browser.loading && browser.error == null)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text(
            browser.query.isEmpty
                ? '输入歌名或歌手，开始搜索音乐。'
                : '“${browser.query}” · 第 ${browser.page} 页 · ${groups.length} 首${browser.stopped ? ' · 已停止搜索' : ''}',
          ),
        ),
    ],
  );

  Widget _searchControls(List<List<MusicTrack>> groups) {
    final compact = MediaQuery.sizeOf(context).width < 620;
    final collapsible = compact && _view == 'discover';
    if (collapsible && !_phoneSearchExpanded) {
      return Align(
        alignment: Alignment.centerLeft,
        child: IconButton.filledTonal(
          tooltip: '展开音乐搜索',
          onPressed: () => setState(() => _phoneSearchExpanded = true),
          icon: const Icon(Icons.search),
        ),
      );
    }
    final controls = Column(
      children: [
        Wrap(
          spacing: 8,
          children: [
            for (final kind in ['综合', '歌名', '歌手', '主题'])
              ChoiceChip(
                label: Text(kind),
                selected: _searchKind == kind,
                onSelected: (_) => setState(() => _searchKind = kind),
              ),
            if (_searchKind == '主题')
              for (final theme in ['爵士', '钢琴', '助眠', '运动', '电影原声'])
                ActionChip(label: Text(theme), onPressed: () => _search(theme)),
            if (groups.isNotEmpty)
              ActionChip(
                avatar: const Icon(Icons.shuffle),
                label: const Text('随机播放结果'),
                onPressed: () => musicAction(context, () async {
                  await player.setMode(MusicPlayMode.shuffle);
                  await _playResults(groups, Random().nextInt(groups.length));
                }),
              ),
          ],
        ),
        MusicSourceSelector(
          services: widget.services,
          value: browser.provider,
          onChanged: browser.selectProvider,
          compact: compact,
        ),
        const SizedBox(height: 12),
        TextField(
          key: const ValueKey('music-search'),
          controller: _query,
          focusNode: _searchFocus,
          maxLength: 100,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            labelText: switch (_searchKind) {
              '主题' => '搜索主题，如：爵士、钢琴、助眠',
              '歌名' || '歌手' => '搜索$_searchKind',
              _ => '搜索歌名或歌手',
            },
            counterText: '',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: IconButton(
              tooltip: '搜索音乐',
              onPressed: () => _search(_query.text),
              icon: const Icon(Icons.arrow_forward),
            ),
          ),
          onSubmitted: _search,
        ),
        const SizedBox(height: 12),
      ],
    );
    if (!collapsible) return controls;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: IconButton(
            tooltip: '收起音乐搜索',
            onPressed: () {
              FocusManager.instance.primaryFocus?.unfocus();
              setState(() => _phoneSearchExpanded = false);
            },
            icon: const Icon(Icons.expand_less),
          ),
        ),
        controls,
      ],
    );
  }

  Widget _track(List<List<MusicTrack>> groups, int index) {
    final group = groups[index];
    final track = group.first;
    final selected = _selection.$1 == track.key;
    return Card(
      key: ValueKey(track.key),
      child: ListTile(
        key: ValueKey('music-${track.id}'),
        selected: selected,
        leading: track.cover.isNotEmpty
            ? ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  width: 52,
                  height: 52,
                  child: PosterImage(
                    url: track.cover,
                    placeholderIcon: Icons.album_outlined,
                  ),
                ),
              )
            : Icon(
                selected && _selection.$2
                    ? Icons.equalizer
                    : Icons.music_note_outlined,
              ),
        title: Text(track.title, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          '${track.artist} · ${widget.services.musicDownloads.completed(track) != null
              ? '已下载 · 本地播放'
              : group.length > 1
              ? '${group.length} 个版本 · 自动选源'
              : musicSources[track.provider] ?? track.provider}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.services.musicDownloads.completed(track) != null)
              const Tooltip(
                message: '已下载 · 优先本地播放',
                child: Icon(Icons.offline_pin_outlined, size: 20),
              ),
            Text(musicTime(track.duration)),
            MusicTrackMenu(
              services: widget.services,
              track: track,
              alternatives: group.skip(1).toList(),
            ),
          ],
        ),
        onTap: () => _playResults(groups, index),
      ),
    );
  }

  Widget _footer(bool empty) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 16),
    child: Column(
      children: [
        if (!browser.loading &&
            browser.error == null &&
            browser.query.isNotEmpty &&
            !browser.stopped &&
            empty)
          if (_searchKind == '歌手' || _searchKind == '歌名') ...[
            Text('这一页没有匹配的$_searchKind'),
            TextButton(
              onPressed: () => setState(() => _searchKind = '综合'),
              child: const Text('显示全部搜索结果'),
            ),
          ] else
            const Text('没有找到可显示的歌曲，试试其他歌名或歌手。'),
        if (!browser.loading &&
            browser.error == null &&
            browser.query.isNotEmpty)
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 16,
            children: [
              OutlinedButton.icon(
                onPressed: browser.page > 1
                    ? () => _search(browser.query, page: browser.page - 1)
                    : null,
                icon: const Icon(Icons.chevron_left),
                label: const Text('上一页'),
              ),
              OutlinedButton.icon(
                onPressed: browser.result.hasNext
                    ? () => _search(browser.query, page: browser.page + 1)
                    : null,
                icon: const Icon(Icons.chevron_right),
                label: const Text('下一页'),
              ),
            ],
          ),
      ],
    ),
  );
}
