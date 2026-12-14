import 'package:flutter/material.dart';
import '../domain/radio_category.dart';

final class RadioToolbar extends StatelessWidget {
  const RadioToolbar({
    super.key,
    required this.query,
    this.searchFocus,
    required this.groups,
    required this.group,
    required this.favoritesOnly,
    required this.loading,
    required this.onGroup,
    required this.onFavorites,
    required this.onSearch,
    required this.onSubscriptions,
    required this.onInfo,
    required this.onRefresh,
    required this.onCollapse,
    required this.onCategory,
    this.category,
    this.updatedAt,
    this.onProbe,
    this.onReset,
    this.count,
    this.health = '全部状态',
    this.onHealth,
  });
  final TextEditingController query;
  final FocusNode? searchFocus;
  final Iterable<String> groups;
  final String group;
  final bool favoritesOnly, loading;
  final DateTime? updatedAt;
  final ValueChanged<String> onGroup;
  final ValueChanged<bool> onFavorites;
  final RadioCategory? category;
  final ValueChanged<RadioCategory?> onCategory;
  final VoidCallback onCollapse;
  final VoidCallback onSearch, onSubscriptions, onInfo, onRefresh;
  final VoidCallback? onProbe, onReset;
  final int? count;
  final String health;
  final ValueChanged<String>? onHealth;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _heading(),
        const SizedBox(height: 12),
        _filters(),
        const SizedBox(height: 8),
        _search(),
        if (count != null)
          Wrap(
            spacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('共 $count 个电台'),
              if (onReset != null)
                TextButton(onPressed: onReset, child: const Text('重置筛选')),
            ],
          ),
      ],
    ),
  );

  Widget _heading() => LayoutBuilder(
    builder: (context, constraints) {
      final title = Row(
        children: [
          IconButton(
            tooltip: '收起广播页面',
            onPressed: onCollapse,
            icon: const Icon(Icons.keyboard_arrow_down),
          ),
          const Expanded(
            child: Text(
              '在线广播 · 实验阶段',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      );
      if (constraints.maxWidth < 560) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            title,
            Align(
              alignment: Alignment.centerRight,
              child: Wrap(children: _actions()),
            ),
          ],
        );
      }
      return Row(
        children: [
          Expanded(child: title),
          ..._actions(),
        ],
      );
    },
  );

  List<Widget> _actions() => [
    IconButton(
      tooltip: health == '已停用' ? '检测并启用有响应的电台' : '检测当前广播分组',
      onPressed: loading ? null : onProbe,
      icon: const Icon(Icons.network_check),
    ),
    IconButton(
      tooltip: '管理广播订阅',
      onPressed: onSubscriptions,
      icon: const Icon(Icons.playlist_add),
    ),
    IconButton(
      tooltip: '广播来源与说明',
      onPressed: onInfo,
      icon: const Icon(Icons.info_outline),
    ),
    IconButton(
      tooltip: '刷新广播列表',
      onPressed: loading ? null : onRefresh,
      icon: const Icon(Icons.refresh),
    ),
  ];

  Widget _filters() => Wrap(
    spacing: 8,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      ChoiceChip(
        label: const Text('全部（广播优先）'),
        selected: category == null,
        onSelected: (_) => onCategory(null),
      ),
      for (final type in RadioCategory.values)
        ChoiceChip(
          label: Text(type.label),
          selected: category == type,
          onSelected: (_) => onCategory(type),
        ),
      FilterChip(
        label: const Text('收藏电台'),
        selected: favoritesOnly,
        onSelected: onFavorites,
      ),
      if (onHealth != null)
        DropdownButton<String>(
          value: health,
          items: [
            for (final value in ['全部状态', '有媒体响应', '未检测', '待处理', '已停用', '已移除'])
              DropdownMenuItem(value: value, child: Text(value)),
          ],
          onChanged: (value) => onHealth!(value!),
        ),
      if (updatedAt != null)
        Text('本地快照：${updatedAt!.toLocal().toString().substring(0, 16)}'),
    ],
  );

  Widget _search() => Row(
    children: [
      Expanded(
        child: TextField(
          controller: query,
          focusNode: searchFocus,
          onChanged: (_) => onSearch(),
          decoration: InputDecoration(
            labelText: '搜索电台',
            hintText: '台名、频率、分组或来源，空格分词',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: IconButton(
              tooltip: '清空电台搜索',
              icon: const Icon(Icons.close),
              onPressed: () {
                query.clear();
                onSearch();
              },
            ),
          ),
        ),
      ),
      const SizedBox(width: 12),
      SizedBox(
        width: 110,
        child: DropdownButtonFormField<String>(
          key: ValueKey(group),
          initialValue: group,
          isExpanded: true,
          decoration: const InputDecoration(labelText: '分组'),
          items: [
            const DropdownMenuItem(value: '', child: Text('全部')),
            for (final name in groups)
              DropdownMenuItem(
                value: name,
                child: Text(name, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (value) => onGroup(value ?? ''),
        ),
      ),
    ],
  );
}
