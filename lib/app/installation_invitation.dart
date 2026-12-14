import 'package:flutter/material.dart';
import '../features/supervision/presentation/supervision_page.dart';
import 'app_services.dart';

/// Optional installation-local invitation. Dismissing it grants no permissions.
final class InstallationInvitation extends StatefulWidget {
  const InstallationInvitation({super.key, required this.services});

  final AppServices services;

  @override
  State<InstallationInvitation> createState() => _InstallationInvitationState();
}

final class _InstallationInvitationState extends State<InstallationInvitation> {
  bool _busy = false;
  String? _error;

  Future<void> _finish() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.services.installationAccess.finishIntroduction();
    } catch (_) {
      if (mounted) setState(() => _error = '邀请状态保存失败，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setup() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => SupervisionPage(services: widget.services),
        ),
      );
      if (mounted && widget.services.supervision.configured) {
        await widget.services.installationAccess.finishIntroduction();
      }
    } catch (_) {
      if (mounted) setState(() => _error = '监管设置未完成，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.services.installationAccess,
    builder: (context, _) {
      if (widget.services.installationAccess.introductionSeen) {
        return const SizedBox.shrink();
      }
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.shield_outlined),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      '是否设置监管模式？',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭监管邀请',
                    onPressed: _busy ? null : _finish,
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              const Text(
                '敏感内容过滤默认开启。监管可用独立密码保护敏感操作，并屏蔽指定频道和关键词。'
                '你可以继续使用，也可以从设置中随时开启监管。',
              ),
              const SizedBox(height: 8),
              const Text('关闭邀请不改变过滤规则；首次关闭成人过滤仍需验证。'),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              const SizedBox(height: 12),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: [
                  TextButton(
                    onPressed: _busy ? null : _finish,
                    child: const Text('稍后设置'),
                  ),
                  FilledButton.tonal(
                    onPressed: _busy ? null : _setup,
                    child: const Text('现在设置监管'),
                  ),
                ],
              ),
              if (_busy) const LinearProgressIndicator(),
            ],
          ),
        ),
      );
    },
  );
}
