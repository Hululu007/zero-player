import 'package:flutter/material.dart';

import '../../../app/app_destinations.dart';
import '../../../app/app_services.dart';
import '../../../app/widgets.dart';

final class AppHomePreference extends StatelessWidget {
  const AppHomePreference({super.key, required this.services});
  final AppServices services;

  @override
  Widget build(BuildContext context) {
    final selected = services.settings.value.appHome;
    final label = appDestinations
        .where((entry) => entry.$1 == selected)
        .firstOrNull
        ?.$2;
    final available = services.availableDestination(selected);
    return ListTile(
      leading: const Icon(Icons.home_outlined),
      title: const Text('启动首页'),
      subtitle: Text(
        available
            ? '${label ?? '发现'} · 下次普通启动生效；返回最终回到发现'
            : '${label ?? '发现'} · 当前不可用，启动时进入发现',
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => _choose(context, selected),
    );
  }

  Future<void> _choose(BuildContext context, String selected) async {
    final result = await showDialog<String>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: const Text('启动首页'),
        children: [
          for (final (path, label, icon, _) in appDestinations)
            if (services.availableDestination(path))
              SimpleDialogOption(
                onPressed: () => Navigator.pop(dialog, path),
                child: Row(
                  children: [
                    Icon(icon),
                    const SizedBox(width: 16),
                    Expanded(child: Text(label)),
                    if (path == selected) const Icon(Icons.check),
                  ],
                ),
              ),
        ],
      ),
    );
    if (result == null || !context.mounted) return;
    await perform(
      context,
      () => services.settings.update({'appHome': result}),
      success: '启动首页已保存，下次普通启动生效',
    );
  }
}
