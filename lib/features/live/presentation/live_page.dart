import '../../settings/domain/task_pool.dart';
import '../../sources/presentation/catalog_import.dart';
import '../../sources/presentation/awesome_zhuiju_dialog.dart';
import '../../supervision/presentation/sensitive_action.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../../app/app_services.dart';
import '../../../app/module_search.dart';
import '../../../app/media_module_dialog.dart';
import '../../../app/widgets.dart';
import '../../../core/platform/file_transfer.dart';
import '../../../core/persistence/metadata_domain.dart';
import '../../catalog/domain/catalog_item.dart';
import '../../playback/application/playback_controller.dart';
import '../data/m3u_parser.dart';
import '../domain/live_channel.dart';
import 'live_probe_dialog.dart';
import 'tonkiang_dialog.dart';
import 'live_browser.dart';
import 'live_subscriptions_dialog.dart';
import '../domain/live_health.dart';
import 'live_channel_filters.dart';
import 'live_schedule_dialog.dart';

final class LivePage extends StatefulWidget {
  const LivePage({super.key, required this.services});
  final AppServices services;
  @override
  State<LivePage> createState() => _LivePageState();
}

final class _LivePageState extends State<LivePage> {
  late final _moduleAccess = widget.services.mediaModuleAccess('/live');
  late Future<List<LiveChannel>> future;
  late final StreamSubscription<void> changes;
  String query = '';
  String group = '央视';
  String? _selectedId;
  LiveChannelFilter _filter = const LiveChannelFilter();
  Timer? _reloadTimer;
  final _scroll = ScrollController();
  final _searchText = TextEditingController();
  final _searchFocus = FocusNode();
  @override
  void initState() {
    super.initState();
    _moduleAccess;
    _load();
    widget.services.contentPolicy.addListener(_policyChanged);
    unawaited(
      widget.services.settings.runAutomatic(
        (s) => s.liveEnabled && s.liveAutoRefresh,
        (token) => widget.services.builtinLive.refresh(
          onlyMissing: true,
          cancellation: token,
        ),
      ),
    );
    changes = widget.services.db
        .changesFor(
          {'live_channels', 'live_lists', 'app_meta', 'channel_preferences'},
          metadataDomains: {MetadataDomain.live},
        )
        .listen((_) {
          _reloadTimer ??= Timer(const Duration(milliseconds: 250), () {
            _reloadTimer = null;
            if (mounted) setState(_load);
          });
        });
  }

  void _policyChanged() {
    if (mounted) setState(_load);
  }

  void _load() {
    future = widget.services.live.channels();
  }

  @override
  void dispose() {
    widget.services.contentPolicy.removeListener(_policyChanged);
    changes.cancel();
    _reloadTimer?.cancel();
    _scroll.dispose();
    _searchText.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ModuleSearchTarget(
    path: '/live',
    onSearch: _searchFocus.requestFocus,
    child: _body(),
  );

  void _changeResults(VoidCallback change) {
    setState(() {
      change();
      _selectedId = null;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Widget _body() => Column(
    children: [
      _toolbar(),
      Expanded(
        child: LoadView(
          future: future,
          retry: () => setState(_load),
          builder: (channels) => channels.isEmpty
              ? EmptyState(
                  '还没有可浏览的频道',
                  '请在订阅管理中启用或刷新列表，也可添加 M3U / TXT；首次下载会自动显示频道。',
                  action: FilledButton(
                    onPressed: () => _manage('lists'),
                    child: const Text('管理直播订阅'),
                  ),
                )
              : Column(
                  children: [
                    LiveChannelFilters(
                      channels: channels,
                      value: _filter,
                      onChanged: (value) =>
                          _changeResults(() => _filter = value),
                    ),
                    Expanded(
                      child: LiveBrowser(
                        channels: channels,
                        filter: _filter,
                        group: group,
                        query: query,
                        controller: _scroll,
                        selectedId: _selectedId,
                        onSelect: (id) => setState(() => _selectedId = id),
                        onGroup: (value) => _changeResults(() => group = value),
                        onPlay: _play,
                        onFavorite: (c) => perform(
                          context,
                          () => widget.services.live.favorite(c, !c.favorite),
                        ),
                        onToggle: _toggle,
                        onDisableSource: _disableSource,
                        onEpg: _epg,
                        onProbe: (c) {
                          if (c.health.removed) {
                            message(context, '请先重新启用已移除的频道');
                            return;
                          }
                          _showProbe([c]);
                        },
                      ),
                    ),
                  ],
                ),
        ),
      ),
    ],
  );

  Widget _toolbar() => Padding(
    padding: const EdgeInsets.all(16),
    child: Row(
      children: [
        Expanded(
          child: TextField(
            controller: _searchText,
            focusNode: _searchFocus,
            onChanged: (value) => _changeResults(() => query = value),
            decoration: InputDecoration(
              labelText: '搜索当前分组',
              hintText: '频道、来源、语言等，空格分词',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: IconButton(
                tooltip: '清空频道搜索',
                onPressed: () {
                  _searchText.clear();
                  _changeResults(() => query = '');
                },
                icon: const Icon(Icons.close),
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        IconButton.filled(
          tooltip: '检测当前分组',
          onPressed: _probe,
          icon: const Icon(Icons.network_check),
        ),
        PopupMenuButton<String>(
          tooltip: '直播管理',
          onSelected: _manage,
          itemBuilder: (_) => [
            const PopupMenuItem(value: 'add', child: Text('添加 M3U / TXT')),
            const PopupMenuItem(
              value: 'playlistFile',
              child: Text('导入 M3U / TXT 文件'),
            ),
            const PopupMenuItem(value: 'catalogFile', child: Text('导入直播订阅文件')),
            const PopupMenuItem(value: 'catalog', child: Text('导入直播单仓 / 多仓')),
            const PopupMenuItem(
              value: 'awesome',
              child: Text('awesome-zhuiju-free 手动同步'),
            ),
            const PopupMenuItem(value: 'lists', child: Text('管理订阅 / EPG')),
            const PopupMenuItem(value: 'probeAll', child: Text('检测所有频道')),
            const PopupMenuItem(value: 'recover', child: Text('一键检测并启用已停用频道')),
            const PopupMenuItem(
              value: 'disableUncertain',
              child: Text('一键停用未确定频道'),
            ),
            const PopupMenuItem(value: 'restore', child: Text('恢复 / 刷新内置直播')),
            const PopupMenuItem(value: 'search', child: Text('在线电视 IPTV 搜索')),
            const PopupMenuItem(value: 'export', child: Text('导出频道')),
          ],
        ),
      ],
    ),
  );

  void _manage(String action) {
    switch (action) {
      case 'add':
        _add();
      case 'playlistFile':
        perform(context, () async {
          final text = await FileTransfer.readText(maxBytes: 8 * 1024 * 1024);
          if (text == null || !mounted || _moduleAccess.isCancelled) return;
          if (!await confirm(context, '导入本地频道', '将保存列表并联网检测频道。请只导入你信任的文件。') ||
              !mounted) {
            return;
          }
          final saved = await runSensitive(
            context,
            widget.services.supervision,
            SensitiveOperation.channels,
            () => widget.services.live.importFile(
              text,
              cancellation: _moduleAccess,
            ),
          );
          if (saved && mounted) message(context, '已保存本地频道列表');
        });
      case 'catalogFile':
        importCatalog(context, widget.services, liveOnly: true, file: true);
      case 'catalog':
        importCatalog(context, widget.services, liveOnly: true);
      case 'awesome':
        showAwesomeZhuijuSync(context, widget.services);
      case 'lists':
        _lists();
      case 'probeAll':
        _probe(all: true);
      case 'recover':
        _probe(recover: true);
      case 'disableUncertain':
        perform(context, () async {
          final ids = (await widget.services.live.channels())
              .expand((c) => c.entries)
              .where(
                (c) =>
                    c.health.enabled &&
                    !c.health.removed &&
                    c.health.availability == LiveAvailability.inconclusive,
              )
              .map((c) => c.id);
          await widget.services.liveHealth.setEnabled(ids, false);
        }, success: '未确定频道已停用，可在已停用分组检测恢复');
      case 'search':
        showTonkiang(context, widget.services);
      case 'restore':
        perform(context, () async {
          final refreshed = await runSensitive(
            context,
            widget.services.supervision,
            SensitiveOperation.channels,
            () async {
              await widget.services.builtinLive.initialize(restore: true);
              await widget.services.builtinLive.refresh();
            },
          );
          if (refreshed && mounted) message(context, '刷新完成，失败详情见订阅管理');
        });
      case 'export':
        perform(
          context,
          () => runSensitive(
            context,
            widget.services.supervision,
            SensitiveOperation.export,
            () async {
              final channels = await widget.services.live.channels();
              await FileTransfer.saveText(
                'zero-player-live.m3u',
                exportM3u(
                  channels
                      .where((c) => c.health.enabled && !c.health.removed)
                      .toList(),
                ),
              );
            },
          ),
        );
    }
  }

  Future<bool> _disableSource(List<LiveChannel> entries) async {
    final entry = entries.first;
    final source = entry.sourceLabel;
    var disabled = false;
    await perform(context, () async {
      await widget.services.liveHealth.setEnabled(
        entries.map((e) => e.id),
        false,
      );
      disabled = true;
      if (mounted) message(context, '已停用「${entry.name}」的渠道「$source」');
    });
    return disabled;
  }

  Future<void> _toggle(LiveChannel channel) => perform(context, () async {
    final enable = !channel.health.enabled || channel.health.removed;
    if (enable && channel.health.verifiedOnly) {
      if (channel.health.removed) {
        await runSensitive(
          context,
          widget.services.supervision,
          SensitiveOperation.channels,
          () => widget.services.liveHealth.setRemoved(
            channel.preferenceIds,
            false,
          ),
        );
      }
      final ids = channel.preferenceIds.toSet();
      final fresh = (await widget.services.live.channels())
          .expand((c) => c.entries)
          .where((c) => ids.contains(c.id))
          .toList();
      if (mounted) await _showProbe(fresh, enableResponding: true);
      return;
    }
    await runSensitive(
      context,
      widget.services.supervision,
      SensitiveOperation.channels,
      () =>
          widget.services.liveHealth.setEnabled(channel.preferenceIds, enable),
      needed: enable,
    );
  });

  Future<void> _play(LiveChannel channel) => perform(context, () async {
    if (!channel.health.enabled ||
        channel.health.removed ||
        channel.urls.isEmpty) {
      return;
    }
    widget.services.contentPolicy.requireChannel(channel);
    await widget.services.live.watched(channel);
    final channels = (await widget.services.live.channels())
        .where(
          (c) => c.urls.isNotEmpty && c.health.enabled && !c.health.removed,
        )
        .toList();
    if (!mounted || !channels.any((c) => c.id == channel.id)) return;
    final item = CatalogItem(
      sourceId: 'live',
      id: channel.id,
      title: '直播',
      lines: [
        for (final current in channels)
          PlayLine(current.name, [
            for (final (i, url) in current.playbackUrls.indexed)
              Episode('线路 ${i + 1}', url, headers: current.headersFor(url)),
          ]),
      ],
    );
    context.push(
      '/player',
      extra: PlaybackRequest(
        item,
        live: true,
        line: channels.indexWhere((c) => c.id == channel.id),
      ),
    );
  });
  Future<void> _probe({
    bool all = false,
    bool recover = false,
  }) => perform(context, () async {
    final catalog = await widget.services.live.channels();
    final scope = all || recover
        ? catalog
        : _filter.apply(catalog, group, query);
    final channels = scope
        .where((c) => !c.health.removed && (!recover || !c.health.enabled))
        .expand((c) => c.entries)
        .toList();
    if (!mounted) return;
    if (channels.isEmpty) {
      message(context, '当前分组没有可检测频道');
      return;
    }
    final restore = recover || (!all && group == '已停用');
    if (!await confirm(
      context,
      restore
          ? '检测并启用有响应的频道'
          : all
          ? '检测所有频道'
          : '检测当前分组',
      '将探测 ${channels.length} 个频道来源，默认 ${widget.services.settings.value.limit(TaskPool.liveManual)} 路并发，逐一尝试备用线路，有媒体响应即停止。每路最多 128 KiB / 8 秒网络时间，可随时停止。',
    )) {
      return;
    }
    if (mounted) await _showProbe(channels, enableResponding: restore);
  });
  Future<void> _showProbe(
    List<LiveChannel> channels, {
    bool enableResponding = false,
  }) => showMediaModuleDialog<void>(
    context: context,
    access: _moduleAccess,
    builder: (_) => LiveProbeDialog(
      services: widget.services,
      channels: channels,
      enableResponding: enableResponding,
      moduleAccess: _moduleAccess,
    ),
  );
  Future<void> _add() => perform(context, () async {
    final values = await inputDialog(context, '添加直播订阅', [
      '名称',
      'M3U / TXT URL',
      'XMLTV / XMLTV.GZ URL（可留空）',
    ]);
    if (values == null || !mounted || _moduleAccess.isCancelled) return;
    final saved = await runSensitive(
      context,
      widget.services.supervision,
      SensitiveOperation.channels,
      () => widget.services.live.import(
        values[0],
        Uri.parse(values[1]),
        epg: values[2].isEmpty ? null : Uri.parse(values[2]),
        cancellation: _moduleAccess,
      ),
    );
    if (saved && mounted) message(context, '直播列表已保存');
  });
  Future<void> _epg(LiveChannel channel) => showMediaModuleDialog<void>(
    context: context,
    access: _moduleAccess,
    builder: (_) =>
        LiveScheduleDialog(repository: widget.services.live, channel: channel),
  );
  Future<void> _lists() => showMediaModuleDialog<void>(
    context: context,
    access: _moduleAccess,
    builder: (_) => LiveSubscriptionsDialog(services: widget.services),
  );
}
