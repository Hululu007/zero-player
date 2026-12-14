import 'dart:async';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../../app/app_services.dart';
import '../../../app/list_keyboard_navigation.dart';
import '../../../app/module_search.dart';
import '../../../app/media_module_dialog.dart';
import '../../../core/network/cancellation_token.dart';
import '../../../app/widgets.dart';
import '../application/radio_controller.dart';
import '../data/radio_repository.dart';
import 'radio_player_controls.dart';
import 'radio_subscriptions_dialog.dart';
import 'radio_toolbar.dart';
import 'radio_mini_player.dart';
import '../domain/radio_category.dart';
import '../../live/presentation/live_probe_dialog.dart';
import '../../live/domain/channel_search.dart';
import '../../supervision/presentation/sensitive_action.dart';
import '../../live/domain/live_channel.dart';
import '../../live/domain/live_health.dart';

final class RadioPage extends StatefulWidget {
  const RadioPage({super.key, required this.services});
  final AppServices services;
  @override
  State<RadioPage> createState() => _RadioPageState();
}

final class _RadioPageState extends State<RadioPage> {
  late final _moduleAccess = widget.services.mediaModuleAccess('/radio');
  late final RadioController _controller = widget.services.radioPlayer;
  final _query = TextEditingController();
  final _searchFocus = FocusNode();
  final _scroll = ScrollController();
  CancellationToken? _request;
  RadioCatalog? _catalog;
  bool _loading = false;
  String? _error;
  String _group = '';
  bool _favoritesOnly = false;
  String _health = '全部状态';
  RadioCategory? _category;
  bool _playerExpanded = true;
  late final void Function() _removeCloseHook;

  @override
  void initState() {
    super.initState();
    _removeCloseHook = widget.services.addCloseHook(() async {
      _request?.cancel();
    });
    widget.services.contentPolicy.addListener(_policyChanged);
    unawaited(_load());
  }

  void _policyChanged() {
    if (mounted) {
      setState(() {
        _catalog = null;
        _group = '';
      });
      unawaited(_load());
    }
  }

  Future<void> _load({bool refresh = false}) async {
    if (_moduleAccess.isCancelled) return;
    _request?.cancel();
    final token = _request = CancellationToken();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await widget.services.radio.load(
        refresh: refresh,
        cancellation: token,
      );
      if (!mounted || token.isCancelled) return;
      setState(() {
        _catalog = result;
        _error = result.notice;
        if (!_groups(result).contains(_group)) {
          _group = '';
        }
      });
      if (!refresh && result.needsRefresh) {
        await widget.services.settings.runAutomatic(
          (s) => s.radioEnabled && s.radioAutoRefresh,
          (access) async {
            final updated = await withLinkedCancellation(
              token,
              access,
              (request) => widget.services.radio.load(
                refreshDue: true,
                cancellation: request,
              ),
            );
            if (!mounted || token.isCancelled || access.isCancelled) return;
            setState(() {
              _catalog = updated;
              _error = updated.notice;
              if (!_groups(updated).contains(_group)) _group = '';
            });
          },
        );
      }
    } catch (_) {
      if (mounted && !token.isCancelled) {
        setState(() => _error = '广播列表获取失败，请检查网络后刷新重试。');
      }
    } finally {
      if (mounted && !token.isCancelled) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    widget.services.contentPolicy.removeListener(_policyChanged);
    _removeCloseHook();
    _request?.cancel();
    _query.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ModuleSearchTarget(
    path: '/radio',
    onSearch: () => focusModuleSearchField(
      _searchFocus,
      position: _scroll.hasClients ? _scroll.position : null,
    ),
    child: _body(),
  );

  Widget _body() => LayoutBuilder(
    builder: (context, constraints) {
      final stations = _filteredStations();
      return Column(
        children: [
          Expanded(
            child: ListKeyboardNavigation(
              controller: _scroll,
              child: CustomScrollView(
                controller: _scroll,
                slivers: [
                  SliverToBoxAdapter(child: _toolbar(stations.length)),
                  if (_loading)
                    const SliverToBoxAdapter(child: LinearProgressIndicator()),
                  if (_error case final error?)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 8,
                        ),
                        child: Text(error),
                      ),
                    ),
                  _stations(stations),
                ],
              ),
            ),
          ),
          _player(compact: constraints.maxHeight < 500),
        ],
      );
    },
  );

  Set<String> _groups(RadioCatalog? catalog) => {
    for (final station in catalog?.stations ?? const <LiveChannel>[])
      if (_category == null || radioCategory(station) == _category)
        for (final entry in station.entries)
          if (entry.group.isNotEmpty) entry.group,
  };

  void _reset({bool keepQuery = false}) {
    setState(() {
      _category = null;
      _group = '';
      _favoritesOnly = false;
      _health = '全部状态';
      if (!keepQuery) _query.clear();
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  bool get _hasFilters =>
      _category != null ||
      _group.isNotEmpty ||
      _favoritesOnly ||
      _health != '全部状态';

  Widget _toolbar(int count) => RadioToolbar(
    query: _query,
    searchFocus: _searchFocus,
    groups: _groups(_catalog),
    count: _catalog == null ? null : count,
    onReset: _hasFilters || _query.text.isNotEmpty ? _reset : null,
    group: _group,
    favoritesOnly: _favoritesOnly,
    loading: _loading,
    updatedAt: _catalog?.updatedAt,
    onGroup: (value) => setState(() => _group = value),
    onFavorites: (value) => setState(() => _favoritesOnly = value),
    onSearch: () => setState(() {}),
    onSubscriptions: _subscriptions,
    onProbe: count == 0 || _health == '已移除'
        ? null
        : () => _probe(_filteredStations(), restore: _health == '已停用'),
    health: _health,
    onHealth: (value) => setState(() => _health = value),
    onInfo: _sourceInfo,
    onRefresh: () => _load(refresh: true),
    category: _category,
    onCategory: (value) => setState(() {
      _category = value;
      _group = '';
      if (_scroll.hasClients) _scroll.jumpTo(0);
    }),
    onCollapse: () {
      if (context.canPop()) {
        context.pop();
      } else {
        context.go('/');
      }
    },
  );

  Widget _player({bool compact = false}) => ListenableBuilder(
    listenable: _controller,
    builder: (context, _) => !_controller.active
        ? const SizedBox.shrink()
        : _playerExpanded && !compact
        ? RadioPlayerControls(
            controller: _controller,
            onCollapse: _controller.active
                ? () => setState(() => _playerExpanded = false)
                : null,
          )
        : RadioMiniPlayer(
            controller: _controller,
            onExpand: () => setState(() => _playerExpanded = true),
          ),
  );

  List<LiveChannel> _filteredStations() {
    final search = ChannelSearch(_query.text);
    final stations = (_catalog?.stations ?? [])
        .where(
          (station) =>
              widget.services.contentPolicy.channelAllowed(
                station,
                radio: true,
              ) &&
              (!_favoritesOnly || station.favorite) &&
              _matchesHealth(station.health) &&
              (_category == null || radioCategory(station) == _category) &&
              (_group.isEmpty ||
                  station.entries.any((e) => e.group == _group)) &&
              (search.isEmpty ||
                  search.matches(
                    station,
                    tags: [radioCategory(station).label],
                  )),
        )
        .toList();
    return stations;
  }

  bool _matchesHealth(LiveHealth health) {
    if (health.removed) return _health == '已移除';
    return switch (_health) {
      '全部状态' => true,
      '已停用' => !health.enabled,
      '有媒体响应' =>
        health.enabled && health.availability == LiveAvailability.responding,
      '未检测' => health.availability == LiveAvailability.unknown,
      '待处理' =>
        health.availability == LiveAvailability.inconclusive ||
            health.availability == LiveAvailability.unavailable,
      _ => false,
    };
  }

  Future<void> _restore(LiveChannel station) => perform(context, () async {
    final restored = await runSensitive(
      context,
      widget.services.supervision,
      SensitiveOperation.channels,
      () => widget.services.liveHealth.setRemoved(station.preferenceIds, false),
    );
    if (!restored || !mounted || _moduleAccess.isCancelled) return;
    await _load();
    if (!mounted || _moduleAccess.isCancelled) return;
    final ids = station.preferenceIds.toSet();
    final entries = _catalog?.stations
        .expand((s) => s.entries)
        .where((e) => ids.contains(e.id) && !e.health.removed)
        .toList();
    if (entries != null && entries.isNotEmpty) {
      await _probe(entries, restore: true);
    }
  });

  Future<void> _probe(
    List<LiveChannel> stations, {
    bool restore = false,
  }) async {
    if (stations.isEmpty) return;
    await showMediaModuleDialog<void>(
      context: context,
      access: _moduleAccess,
      builder: (_) => LiveProbeDialog(
        services: widget.services,
        channels: stations,
        radio: true,
        enableResponding: restore,
        moduleAccess: _moduleAccess,
      ),
    );
    if (mounted && !_moduleAccess.isCancelled) await _load();
  }

  Widget _stations(List<LiveChannel> stations) {
    if (stations.isEmpty) {
      return SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            children: [
              Text(
                _loading
                    ? '正在加载电台…'
                    : _catalog == null
                    ? '点击刷新获取内置广播列表'
                    : '没有匹配的电台',
              ),
              if (!_loading &&
                  _catalog != null &&
                  _hasFilters &&
                  _query.text.trim().isNotEmpty)
                TextButton(
                  onPressed: () => _reset(keepQuery: true),
                  child: const Text('在全部电台中搜索'),
                ),
            ],
          ),
        ),
      );
    }
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) => SliverList.builder(
        itemCount: stations.length,
        itemBuilder: (context, index) {
          final station = stations[index];
          final selected = _controller.selected?.id == station.id;
          return ListTile(
            key: ValueKey('radio:${station.id}'),
            selected: selected,
            leading: Icon(
              selected && _controller.playing
                  ? Icons.graphic_eq
                  : radioCategory(station) == RadioCategory.television
                  ? Icons.tv_outlined
                  : Icons.radio_outlined,
            ),
            title: Text(
              station.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              [
                radioCategory(station).label,
                if (station.group.isNotEmpty) station.group,
                station.health.label,
              ].join(' · '),
            ),
            trailing: _stationActions(station),
            onTap: () {
              if (station.health.removed) {
                message(context, '请先恢复并检测此电台');
                return;
              }
              if (!station.health.enabled) {
                message(context, '此电台已停用，请检测并恢复后播放');
                return;
              }
              setState(() => _playerExpanded = true);
              unawaited(_controller.select(station));
            },
          );
        },
      ),
    );
  }

  Widget _stationActions(LiveChannel station) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      IconButton(
        tooltip: station.health.removed
            ? '恢复并检测电台'
            : station.health.enabled
            ? '检测此电台'
            : '检测并启用此电台',
        icon: Icon(
          station.health.removed ? Icons.restore : Icons.network_check,
        ),
        onPressed: _loading
            ? null
            : () => station.health.removed
                  ? _restore(station)
                  : _probe([station], restore: !station.health.enabled),
      ),
      IconButton(
        tooltip: station.favorite ? '取消收藏电台' : '收藏电台',
        icon: Icon(station.favorite ? Icons.star : Icons.star_outline),
        onPressed: () => perform(context, () async {
          await widget.services.radio.favorite(station, !station.favorite);
          final catalog = _catalog;
          if (catalog == null) return;
          final updated = await widget.services.radio.withFavorites(
            catalog.stations,
          );
          if (mounted && identical(catalog, _catalog)) {
            setState(
              () => _catalog = RadioCatalog(
                updated,
                catalog.updatedAt,
                notice: catalog.notice,
                needsRefresh: catalog.needsRefresh,
              ),
            );
          }
        }),
      ),
    ],
  );

  Future<void> _subscriptions() async {
    await showMediaModuleDialog<void>(
      context: context,
      access: _moduleAccess,
      builder: (_) =>
          RadioSubscriptionsDialog(repository: widget.services.radio),
    );
    if (mounted && !_moduleAccess.isCancelled) await _load();
  }

  void _sourceInfo() => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('在线广播（实验）'),
      content: const SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '内置列表由 popocoding/awesome-m3u 提供。随应用附带成功快照，默认只读取本地列表，可手动刷新。在「网络与存储 → 自动刷新与检测」开启自动刷新后，打开广播时会更新超过 24 小时的列表，失败时保留旧列表。支持自定义 M3U / TXT 订阅和收藏。成功更新同时保存到本地数据库和应用数据目录 radio_snapshots。',
            ),
            SizedBox(height: 12),
            SelectableText(builtinRadioUrl),
            SizedBox(height: 12),
            Text('电台由第三方提供，可能因网络、地域或源站调整不可用。资源版权归相关权利人；版权问题请联系对应内容提供方或列表维护方。'),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    ),
  );
}
