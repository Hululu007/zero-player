import '../../settings/domain/task_pool.dart';
import '../../supervision/presentation/sensitive_action.dart';
import '../../../app/widgets.dart';
import 'package:flutter/material.dart';
import '../../../app/app_services.dart';
import '../../../core/network/cancellation_token.dart';
import '../../../app/probe_cleanup_actions.dart';
import '../application/live_probe_batch.dart';

import '../domain/live_channel.dart';

final class LiveProbeDialog extends StatefulWidget {
  const LiveProbeDialog({
    super.key,
    required this.services,
    required this.channels,
    this.enableResponding = false,
    this.radio = false,
    this.moduleAccess,
  });
  final AppServices services;
  final List<LiveChannel> channels;
  final bool enableResponding;
  final bool radio;
  final CancellationToken? moduleAccess;
  @override
  State<LiveProbeDialog> createState() => _LiveProbeDialogState();
}

final class _LiveProbeDialogState extends State<LiveProbeDialog> {
  late int concurrency = widget.services.settings.value.limit(
    widget.radio ? TaskPool.radioManual : TaskPool.liveManual,
  );
  late final batch = LiveProbeBatch(
    widget.channels,
    access: widget.moduleAccess,
    check: (channel, token) => widget.services.liveProbe.check(
      channel,
      token,
      enableResponding: widget.enableResponding,
    ),
  );
  bool _changing = false;
  final _disabled = <String>{};

  Future<void> _run(ProbeScope scope) => perform(
    context,
    () => runSensitive(
      context,
      widget.services.supervision,
      SensitiveOperation.channels,
      () => batch.run(scope, concurrency),
      needed: widget.enableResponding,
    ),
  );

  Future<void> _change(List<String> ids, {bool remove = false}) async {
    if (_changing ||
        batch.running ||
        widget.moduleAccess?.isCancelled == true) {
      return;
    }
    setState(() => _changing = true);
    try {
      if (remove) {
        await widget.services.liveHealth.setRemoved(ids, true);
        batch.removed(ids);
      } else {
        await widget.services.liveHealth.setEnabled(ids, false);
        _disabled.addAll(ids);
      }
    } finally {
      if (mounted) setState(() => _changing = false);
    }
  }

  @override
  void dispose() {
    batch.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      ListenableBuilder(listenable: batch, builder: (context, _) => _dialog());

  Widget _dialog() {
    final running = batch.running;
    final retry = !batch.canResume && batch.problems > 0;
    final noun = widget.radio ? '电台' : '频道';
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      title: Text(widget.enableResponding ? '检测并启用停用$noun' : '$noun测活'),
      content: SizedBox(
        width: 600,
        height: 400,
        child: ListView.builder(
          itemCount: batch.channels.length + 1,
          itemBuilder: (_, index) {
            if (index == 0) return _summary();
            final channel = batch.channels[index - 1];
            return ListTile(
              title: Text(
                channel.listName.isEmpty
                    ? channel.name
                    : '${channel.name} · ${channel.listName}',
              ),
              subtitle: Text(batch.status(channel.id)),
            );
          },
        ),
      ),
      actions: [
        if (!running && batch.total > 0) ...[
          if (batch.canResume || retry)
            TextButton(
              onPressed: _changing ? null : () => _run(ProbeScope.all),
              child: const Text('全部重测'),
            ),
          FilledButton(
            onPressed: _changing
                ? null
                : () => _run(
                    batch.canResume
                        ? ProbeScope.remaining
                        : retry
                        ? ProbeScope.problems
                        : ProbeScope.all,
                  ),
            child: Text(
              batch.canResume
                  ? '继续检测 (${batch.total - batch.completed})'
                  : retry
                  ? '重试异常 (${batch.problems})'
                  : batch.completed == 0
                  ? '开始检测'
                  : '重新检测',
            ),
          ),
        ],
        TextButton(
          onPressed: batch.stopping || _changing
              ? null
              : running
              ? batch.stop
              : () => Navigator.pop(context),
          child: Text(
            batch.stopping
                ? '正在停止…'
                : running
                ? '停止检测'
                : '关闭',
          ),
        ),
      ],
    );
  }

  Widget _summary() {
    final uncertain = batch.running
        ? const <String>{}
        : batch.inconclusive.difference(_disabled);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (batch.running)
          LinearProgressIndicator(value: batch.completed / batch.total),
        Text(
          '已完成 ${batch.completed}/${batch.total} · 响应 ${batch.responding}'
          ' · 不可用 ${batch.unavailableCount} · 未确定 ${batch.inconclusiveCount}'
          '${batch.failed == 0 ? '' : ' · 出错 ${batch.failed}'}',
        ),
        if (!batch.running && batch.canResume)
          const Text('已停止。可在关闭前继续检测，已完成的来源会跳过。'),
        DropdownButton<int>(
          value: concurrency,
          items: [
            for (final count in ({1, 4, 8, 16, concurrency}.toList()..sort()))
              DropdownMenuItem(value: count, child: Text('$count 路并发')),
          ],
          onChanged: batch.running
              ? null
              : (value) => setState(() => concurrency = value!),
        ),
        const Text(
          '同源最多 2 路连接。逐一尝试备用线路，每路最多 128 KiB / 8 秒网络时间，有媒体响应即停止。超时记为未确定。',
        ),
        Text(
          widget.enableResponding
              ? '仅有媒体响应的来源会自动启用。已移除的来源不参与检测。'
              : '明确不可用的来源将停用。需要预检的来源在复检通过后恢复，手动停用的来源请在「已停用」中检测并启用。',
        ),
        if (!batch.running && uncertain.isNotEmpty)
          TextButton(
            onPressed: _changing
                ? null
                : () => perform(context, () => _change(uncertain.toList())),
            child: Text('一键停用未确定 (${uncertain.length})'),
          ),
        if (!batch.running && batch.unavailable.isNotEmpty)
          ProbeCleanupActions(
            ids: batch.unavailable,
            noun: widget.radio ? '电台来源' : '频道来源',
            onDisable: (ids) => _change(ids),
            onRemove: (ids) => _change(ids, remove: true),
          ),
      ],
    );
  }
}
