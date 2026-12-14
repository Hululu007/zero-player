import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'app_destinations.dart';
import 'app_services.dart';
import 'installation_invitation.dart';

/// The application landing page uses local metadata only.
final class AppDiscoverPage extends StatelessWidget {
  const AppDiscoverPage({
    super.key,
    required this.services,
    this.unavailablePath,
  });
  final AppServices services;
  final String? unavailablePath;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: services.settings,
    builder: (context, _) => _destinations(context),
  );

  Widget _destinations(BuildContext context) {
    final visible = appDestinations.where(
      (entry) =>
          entry.$1 != '/discover' && services.availableDestination(entry.$1),
    );
    return ListView(
      key: const PageStorageKey('app-discover'),
      padding: const EdgeInsets.all(20),
      children: [
        Text('从这里开始', style: Theme.of(context).textTheme.headlineMedium),
        const SizedBox(height: 8),
        const Text('阅读、聆听或观看，进入你自己的使用场景。'),
        const SizedBox(height: 16),
        InstallationInvitation(services: services),
        if (unavailablePath case final path? when !services.moduleEnabled(path))
          for (final (entry, label, _, _) in appDestinations)
            if (entry == path)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.info_outline),
                  title: Text('$label已停用'),
                  subtitle: const Text('可在设置的「启动与模块」中重新启用。'),
                  onTap: () => context.go('/settings'),
                ),
              ),
        for (final (path, label, icon, description) in visible)
          Card(
            child: ListTile(
              leading: Icon(icon),
              title: Text(label),
              subtitle: Text(description),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.go(path, extra: AppNavigationOrigin.root),
            ),
          ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: () => context.go('/settings'),
          icon: const Icon(Icons.settings_outlined),
          label: Text(visible.isEmpty ? '管理模块' : '设置与启动首页'),
        ),
      ],
    );
  }
}
