import 'package:flutter/material.dart';
import '../../../app/list_keyboard_navigation.dart';
import '../../../app/widgets.dart';
import 'live_channel_tile.dart';
import 'live_channel_filters.dart';
import 'live_channel_details.dart';
import '../domain/live_channel.dart';
import '../domain/channel_order.dart';
import '../domain/sports_channels.dart';

/// Adaptive television guide: groups, channels and a focused-channel panel.
final class LiveBrowser extends StatelessWidget {
  const LiveBrowser({
    super.key,
    required this.channels,
    required this.group,
    required this.query,
    required this.controller,
    required this.onGroup,
    required this.onSelect,
    required this.onPlay,
    required this.onFavorite,
    required this.onToggle,
    required this.onDisableSource,
    required this.onEpg,
    required this.onProbe,
    this.selectedId,
    this.filter = const LiveChannelFilter(),
  });
  final List<LiveChannel> channels;
  final String group, query;
  final String? selectedId;
  final LiveChannelFilter filter;
  final ScrollController controller;
  final ValueChanged<String> onGroup, onSelect;
  final ValueChanged<LiveChannel> onPlay, onFavorite, onToggle, onEpg, onProbe;
  final Future<bool> Function(List<LiveChannel>) onDisableSource;

  @override
  Widget build(BuildContext context) {
    final shown = filter.apply(channels, group, query).toList();
    if (group == '最近') {
      shown.sort(
        (a, b) => (b.watchedAt?.millisecondsSinceEpoch ?? 0).compareTo(
          a.watchedAt?.millisecondsSinceEpoch ?? 0,
        ),
      );
    }
    final selected =
        shown.where((c) => c.id == selectedId).firstOrNull ?? shown.firstOrNull;
    final extra = channels.map(channelGroup).toSet()
      ..removeAll({
        '央视',
        '卫视',
        sportsChannelGroup,
        '收藏',
        '最近',
        '全部',
        '待处理',
        '有媒体响应',
        '未确定',
        '已停用',
        '已移除',
      });
    final groups = [
      '央视',
      '卫视',
      sportsChannelGroup,
      '收藏',
      '最近',
      '全部',
      '有媒体响应',
      '未确定',
      '待处理',
      '已停用',
      '已移除',
      ...(extra.toList()..sort()),
    ];
    return LayoutBuilder(
      builder: (context, bounds) {
        final wide = bounds.maxWidth >= 1000 && bounds.maxHeight >= 450;
        final horizontal = bounds.maxWidth < 700 || bounds.maxHeight < 450;
        return Column(
          children: [
            if (horizontal) _horizontalGroups(groups),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!horizontal) _verticalGroups(context, groups),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          child: Text(
                            '$group · ${shown.length} 个频道 · 单击选中，双击 / Enter 播放',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                        if (!wide && selected != null)
                          _compactPreview(context, selected),
                        Expanded(child: _channels(context, shown, selected)),
                      ],
                    ),
                  ),
                  if (wide && selected != null)
                    SizedBox(width: 320, child: _preview(context, selected)),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _horizontalGroups(List<String> groups) => SizedBox(
    height: 56,
    child: ListView(
      primary: false,
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      children: [
        for (final name in groups)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ChoiceChip(
              label: Text(name),
              selected: group == name,
              onSelected: (_) => onGroup(name),
            ),
          ),
      ],
    ),
  );

  Widget _verticalGroups(BuildContext context, List<String> groups) => SizedBox(
    width: 150,
    child: ListView(
      primary: false,
      padding: const EdgeInsets.all(8),
      children: [
        for (final name in groups)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: ListTile(
              selected: group == name,
              selectedTileColor: Theme.of(context).colorScheme.primaryContainer,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              title: Text(name),
              onTap: () => onGroup(name),
            ),
          ),
      ],
    ),
  );

  Widget _channels(
    BuildContext context,
    List<LiveChannel> shown,
    LiveChannel? selected,
  ) {
    if (shown.isEmpty) {
      final searching = query.trim().isNotEmpty;
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(searching || filter.active ? '当前分组没有匹配的频道' : '当前分组暂无频道'),
              if (searching && group != '全部')
                TextButton(
                  onPressed: () => onGroup('全部'),
                  child: const Text('在全部频道中搜索'),
                ),
            ],
          ),
        ),
      );
    }
    return ListKeyboardNavigation(
      controller: controller,
      child: Scrollbar(
        controller: controller,
        child: ListView.builder(
          key: const ValueKey('live-channel-list'),
          controller: controller,
          padding: const EdgeInsets.all(8),
          itemCount: shown.length,
          itemBuilder: (_, index) =>
              _tile(context, shown[index], selected?.id == shown[index].id),
        ),
      ),
    );
  }

  Widget _tile(BuildContext context, LiveChannel channel, bool selected) =>
      LiveChannelTile(
        key: ValueKey(channel.id),
        channel: channel,
        selected: selected,
        onSelect: () => onSelect(channel.id),
        onPlay: () => onPlay(channel),
        onAction: (action) => switch (action) {
          LiveChannelAction.info => _info(context, channel),
          LiveChannelAction.favorite => onFavorite(channel),
          LiveChannelAction.probe => onProbe(channel),
          LiveChannelAction.epg => onEpg(channel),
          LiveChannelAction.toggle => _toggle(context, channel),
        },
      );

  Widget _compactPreview(BuildContext context, LiveChannel channel) {
    final title = Text(
      '已选 ${channel.name}',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final actions = <Widget>[
      IconButton(
        tooltip: '查看节目单',
        onPressed: () => onEpg(channel),
        icon: const Icon(Icons.event_note),
      ),
      IconButton(
        tooltip: '频道详情',
        onPressed: () => _info(context, channel),
        icon: const Icon(Icons.info_outline),
      ),
      IconButton(
        tooltip: channel.health.enabled ? '停用整个频道' : '检测此频道',
        onPressed: () => channel.health.enabled
            ? _toggle(context, channel)
            : onProbe(channel),
        icon: Icon(channel.health.enabled ? Icons.block : Icons.network_check),
      ),
      IconButton(
        tooltip: channel.favorite ? '取消收藏' : '收藏',
        onPressed: () => onFavorite(channel),
        icon: Icon(channel.favorite ? Icons.star : Icons.star_outline),
      ),
      IconButton.filled(
        tooltip: channel.health.enabled ? '播放选中频道' : '重新启用',
        onPressed: !channel.health.enabled
            ? () => _toggle(context, channel)
            : channel.urls.isNotEmpty
            ? () => onPlay(channel)
            : null,
        icon: Icon(channel.health.enabled ? Icons.play_arrow : Icons.restore),
      ),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: LayoutBuilder(
        builder: (context, bounds) => bounds.maxWidth >= 340
            ? Row(
                children: [
                  Expanded(child: title),
                  ...actions,
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  title,
                  Wrap(children: actions),
                ],
              ),
      ),
    );
  }

  Widget _preview(BuildContext context, LiveChannel channel) => Card(
    margin: const EdgeInsets.fromLTRB(8, 8, 16, 16),
    child: SingleChildScrollView(
      primary: false,
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.live_tv, size: 44),
          const SizedBox(height: 20),
          Text(channel.name, style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 8),
          Text(channel.listName, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 16),
          Text(channel.health.label),
          if (!channel.health.enabled) Text(channel.health.availabilityLabel),
          Text(channel.health.message),
          if (channel.health.checkedAt != null)
            Text(
              '检测时间：${channel.health.checkedAt!.toLocal().toString().split('.').first}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          Text('${channel.urls.length} 条播放线路'),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              FilledButton.icon(
                onPressed: channel.health.enabled && channel.urls.isNotEmpty
                    ? () => onPlay(channel)
                    : null,
                icon: const Icon(Icons.play_arrow),
                label: const Text('播放频道'),
              ),
              TextButton.icon(
                onPressed: () => _toggle(context, channel),
                icon: Icon(
                  channel.health.enabled ? Icons.block : Icons.restore,
                ),
                label: Text(channel.health.enabled ? '停用整个频道' : '重新启用'),
              ),
              TextButton.icon(
                onPressed: () => onFavorite(channel),
                icon: Icon(channel.favorite ? Icons.star : Icons.star_outline),
                label: Text(channel.favorite ? '取消收藏' : '收藏频道'),
              ),
              TextButton.icon(
                onPressed: () => onEpg(channel),
                icon: const Icon(Icons.event_note),
                label: const Text('查看节目单'),
              ),
              TextButton.icon(
                onPressed: () => onProbe(channel),
                icon: const Icon(Icons.network_check),
                label: const Text('检测线路'),
              ),
            ],
          ),
          const Divider(),
          LiveChannelDetails(
            channel: channel,
            onDisableSource: (entries) => _disableSource(context, entries),
          ),
        ],
      ),
    ),
  );

  Future<void> _toggle(BuildContext context, LiveChannel channel) async {
    if (channel.health.enabled) {
      final sourceCount = channel.entries.map((e) => e.listId).toSet().length;
      if (!await confirm(
            context,
            '停用整个频道「${channel.name}」',
            '将停用这个频道当前的全部 $sourceCount 个渠道，并从浏览和换台列表中隐藏。可在「已停用」分组恢复。',
            action: '停用整个频道',
          ) ||
          !context.mounted) {
        return;
      }
    }
    onToggle(channel);
  }

  Future<bool> _disableSource(
    BuildContext context,
    List<LiveChannel> entries,
  ) async {
    final entry = entries.first;
    if (!await confirm(
          context,
          '停用渠道「${entry.sourceLabel}」',
          '仅停用「${entry.name}」在该渠道下的线路。该频道的其他渠道可继续播放。',
          action: '停用此渠道',
        ) ||
        !context.mounted) {
      return false;
    }
    return onDisableSource(entries);
  }

  void _info(BuildContext context, LiveChannel channel) {
    onSelect(channel.id);
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(channel.name),
        content: SingleChildScrollView(
          child: LiveChannelDetails(
            channel: channel,
            onDisableSource: (entries) async {
              final disabled = await _disableSource(context, entries);
              if (disabled && context.mounted) Navigator.pop(context);
              return disabled;
            },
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
}
