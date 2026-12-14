import 'package:flutter/material.dart';

import 'reading_navigation.dart';

/// Less frequent destinations remain reachable in the full navigation menu.
final class MobileBottomNavigation extends StatelessWidget {
  const MobileBottomNavigation({
    super.key,
    required this.location,
    required this.primaryOptions,
    required this.onNavigate,
    required this.onMore,
    required this.readingOptions,
  });
  final String location;
  final ValueChanged<String> onNavigate;
  final VoidCallback onMore;
  final List<(String, String, IconData)> primaryOptions;
  final List<(String, String, IconData)> readingOptions;

  Future<void> _openReading(BuildContext context) async {
    final route = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: EdgeInsets.zero,
          children: [
            for (final (path, label, icon) in readingOptions)
              ListTile(
                leading: Icon(icon),
                title: Text(label),
                selected: location == path,
                trailing: location == path ? const Icon(Icons.check) : null,
                onTap: () => Navigator.of(sheet).pop(path),
              ),
          ],
        ),
      ),
    );
    if (route != null && context.mounted) onNavigate(route);
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final sidePadding = MediaQuery.paddingOf(context).horizontal;
    final narrow = width - sidePadding < 360;
    final visible = [
      for (final option in primaryOptions)
        if (!narrow || option.$1 != '/music') option,
    ];
    final hasReading = readingOptions.isNotEmpty;
    final readingIndex = visible.length;
    final moreIndex = readingIndex + (hasReading ? 1 : 0);
    final selected = hasReading && isReadingDestination(location)
        ? readingIndex
        : visible.indexWhere((option) => option.$1 == location);
    return NavigationBar(
      key: const ValueKey('mobile-bottom-navigation'),
      height: 60,
      selectedIndex: selected < 0 ? moreIndex : selected,
      labelBehavior: NavigationDestinationLabelBehavior.onlyShowSelected,
      onDestinationSelected: (index) {
        if (hasReading && index == readingIndex) {
          _openReading(context);
        } else if (index == moreIndex) {
          onMore();
        } else {
          onNavigate(visible[index].$1);
        }
      },
      destinations: [
        for (final (_, label, icon) in visible)
          NavigationDestination(icon: Icon(icon), label: label),
        if (hasReading)
          const NavigationDestination(icon: Icon(readingIcon), label: '阅读'),
        const NavigationDestination(icon: Icon(Icons.menu), label: '更多'),
      ],
    );
  }
}
