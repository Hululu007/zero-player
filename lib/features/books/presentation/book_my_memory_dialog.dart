import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../../supervision/application/external_sharing_policy.dart';
import '../../supervision/presentation/sensitive_action.dart';
import '../application/book_my_memory_request.dart';
import '../application/book_my_memory_translation.dart';

Future<bool> showBookMyMemoryDialog(
  BuildContext context,
  BookMyMemoryTranslation translation,
  CancellationToken reader,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) => _MyMemoryDialog(translation, reader),
    ) ==
    true;

final class _MyMemoryDialog extends StatefulWidget {
  const _MyMemoryDialog(this.translation, this.reader);

  final BookMyMemoryTranslation translation;
  final CancellationToken reader;

  @override
  State<_MyMemoryDialog> createState() => _MyMemoryDialogState();
}

final class _MyMemoryDialogState extends State<_MyMemoryDialog> {
  final _lifetime = CancellationToken();
  final _source = TextEditingController();
  final _target = TextEditingController(text: 'zh-CN');
  late final VoidCallback _unlink;
  late final Listenable _access;
  late Future<BookMyMemoryPlan> _plan;
  bool _busy = false;
  String? _notice, _result;

  BookMyMemoryTranslation get _translation => widget.translation;
  bool get _current => !_lifetime.isCancelled && _translation.current();

  @override
  void initState() {
    super.initState();
    _access = Listenable.merge([
      _translation.accessChanges,
      _translation.policy,
    ]);
    _access.addListener(_changed);
    _unlink = widget.reader.listen(() {
      _lifetime.cancel();
      _changed();
    });
    _plan = _translation.inspect(_lifetime);
  }

  @override
  void dispose() {
    _access.removeListener(_changed);
    _unlink();
    _lifetime.cancel();
    _source.dispose();
    _target.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() {
      _result = null;
      if (_current) _plan = _translation.inspect(_lifetime);
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy || !_current) return;
    setState(() {
      _busy = true;
      _notice = null;
      _result = null;
    });
    try {
      await action();
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (mounted && _current) setState(() => _notice = error.message);
    } on Exception {
      if (mounted && _current) setState(() => _notice = '暂时无法完成选区翻译');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          if (_current) _plan = _translation.inspect(_lifetime);
        });
      }
    }
  }

  Future<void> _confirm(BookMyMemoryPlan plan, {required bool supervised}) =>
      _run(() async {
        Future<void> confirm() =>
            _translation.confirm(plan, _lifetime, supervised: supervised);
        if (supervised) {
          await runSensitive(
            context,
            _translation.policy.supervision,
            SensitiveOperation.supervision,
            confirm,
            explanation: '验证后批准将短选区发给 MyMemory 翻译。',
          );
        } else {
          await confirm();
        }
      });

  Future<void> _send(BookMyMemoryPlan plan) => _run(() async {
    final request = BookMyMemoryRequest(
      text: _translation.selection.quote,
      source: _source.text,
      target: _target.text,
    );
    final result = await _translation.translate(request, plan, _lifetime);
    if (mounted && _current && plan.revision == _translation.policy.revision) {
      setState(() => _result = result);
    }
  });

  void _languageChanged(String _) {
    if (_result != null || _notice != null) {
      setState(() {
        _result = null;
        _notice = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<BookMyMemoryPlan>(
    future: _plan,
    builder: (context, state) {
      final plan = state.connectionState == ConnectionState.done
          ? state.data
          : null;
      final action = _current && !_busy && plan != null
          ? _nextAction(plan)
          : null;
      return AlertDialog(
        title: const Text('短选区翻译'),
        scrollable: true,
        content: SizedBox(
          width: 480,
          child: _current
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('MyMemory 免密翻译'),
                    Text(BookMyMemoryRequest.destination.toString()),
                    const Text('服务可能长期保存提交的选区，也可能由合作方处理翻译请求。'),
                    const SizedBox(height: 12),
                    SelectableText(_translation.selection.quote),
                    TextField(
                      controller: _source,
                      enabled: !_busy,
                      onChanged: _languageChanged,
                      decoration: const InputDecoration(
                        labelText: '原文语言代码',
                        hintText: 'en',
                      ),
                    ),
                    TextField(
                      controller: _target,
                      enabled: !_busy,
                      onChanged: _languageChanged,
                      decoration: const InputDecoration(
                        labelText: '目标语言代码',
                        hintText: 'zh-CN',
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (plan != null) ...[
                      Text(
                        '本机已用 ${plan.usage.characters} / ${plan.usage.budget.characters} 字符（UTC 日额度）',
                      ),
                      Text(_permissionLabel(plan.permission)),
                    ],
                    if (_busy || state.connectionState != ConnectionState.done)
                      const LinearProgressIndicator(),
                    if (state.hasError) const Text('暂时无法核对请求授权和额度'),
                    if (_notice case final notice?) Text(notice),
                    if (_result case final result?) ...[
                      const SizedBox(height: 12),
                      const Text('译文'),
                      SelectableText(result),
                    ],
                  ],
                )
              : const Text('当前选区已失效，请回到阅读器重新选择。'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
          if (_current && !_busy)
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('选择其他在线服务'),
            ),
          ?action,
        ],
      );
    },
  );

  Widget? _nextAction(BookMyMemoryPlan plan) => switch (plan.permission) {
    ExternalSharingDecision.supervisionApprovalRequired => FilledButton(
      onPressed: () => _confirm(plan, supervised: true),
      child: const Text('设置监管批准'),
    ),
    ExternalSharingDecision.consentRequired => FilledButton(
      onPressed: () => _confirm(plan, supervised: false),
      child: const Text('同意此用途'),
    ),
    ExternalSharingDecision.allowed => FilledButton(
      onPressed: () => _send(plan),
      child: const Text('确认发送选区'),
    ),
    _ => null,
  };

  String _permissionLabel(ExternalSharingDecision decision) =>
      switch (decision) {
        ExternalSharingDecision.allowed => '此服务和用途已授权',
        ExternalSharingDecision.supervisionApprovalRequired => '需要监管批准',
        ExternalSharingDecision.consentRequired => '需要读者同意',
        ExternalSharingDecision.policyUnavailable => '外发授权暂不可用',
        ExternalSharingDecision.privateBookLocked => '私密书架已锁定',
        ExternalSharingDecision.privateBookLocalOnly => '私密书仅本机处理',
        ExternalSharingDecision.contentBlocked => '当前正文受读取规则限制',
      };
}
