import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../../settings/data/model_scene_bindings.dart';
import '../../supervision/application/external_sharing_policy.dart';
import '../../supervision/presentation/sensitive_action.dart';
import '../application/book_model_authorization.dart';

Future<BookModelPreflight?> showBookModelPreflight(
  BuildContext context, {
  required BookModelAuthorization authorization,
  required String chapter,
  required int? selectionLength,
  required Listenable changes,
  required bool Function() allowed,
  required bool Function(BookModelPreflight) canPrepare,
  ModelScene initialScene = ModelScene.translation,
  bool fixedScene = false,
  List<ModelScene> scenes = ModelScene.values,
  String selectionLabel = '选区原文',
}) => showDialog<BookModelPreflight>(
  context: context,
  builder: (_) => _BookModelPreflightDialog(
    authorization: authorization,
    chapter: chapter,
    selectionLength: selectionLength,
    changes: changes,
    allowed: allowed,
    canPrepare: canPrepare,
    initialScene: initialScene,
    fixedScene: fixedScene,
    scenes: scenes,
    selectionLabel: selectionLabel,
  ),
);

final class _BookModelPreflightDialog extends StatefulWidget {
  const _BookModelPreflightDialog({
    required this.authorization,
    required this.chapter,
    required this.selectionLength,
    required this.changes,
    required this.allowed,
    required this.canPrepare,
    required this.initialScene,
    required this.fixedScene,
    required this.scenes,
    required this.selectionLabel,
  });

  final BookModelAuthorization authorization;
  final String chapter;
  final int? selectionLength;
  final Listenable changes;
  final bool Function() allowed;
  final bool Function(BookModelPreflight) canPrepare;
  final ModelScene initialScene;
  final bool fixedScene;
  final List<ModelScene> scenes;
  final String selectionLabel;

  @override
  State<_BookModelPreflightDialog> createState() => _BookModelPreflightState();
}

final class _BookModelPreflightState extends State<_BookModelPreflightDialog> {
  late ModelScene _scene = widget.initialScene;
  late Future<BookModelPreflight?> _plan = _inspect(_scene);
  late final _changes = Listenable.merge([
    widget.changes,
    widget.authorization.policy,
  ]);
  bool _busy = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    _changes.addListener(_refresh);
  }

  Future<BookModelPreflight?> _inspect(ModelScene scene) async {
    try {
      return await widget.authorization.inspect(scene);
    } on Exception {
      return null;
    }
  }

  void _refresh() {
    if (!mounted) return;
    if (!widget.allowed()) {
      final route = ModalRoute.of(context);
      setState(() {});
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route != null && route.isActive) {
          route.navigator?.removeRoute(route);
        }
      });
      return;
    }
    setState(() {
      _plan = _inspect(_scene);
    });
  }

  void _choose(ModelScene? scene) {
    if (scene == null || scene == _scene) return;
    setState(() {
      _scene = scene;
      _message = null;
      _plan = _inspect(scene);
    });
  }

  Future<void> _confirm(
    BookModelPreflight plan, {
    required bool supervised,
  }) async {
    if (_busy || !widget.allowed()) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      if (supervised) {
        await runSensitive(
          context,
          widget.authorization.policy.supervision,
          SensitiveOperation.supervision,
          () => widget.authorization.confirm(plan, supervised: true),
          explanation: '验证后仅批准所选的 HTTPS 来源、配置和用途。',
        );
      } else {
        await widget.authorization.confirm(plan, supervised: false);
      }
      _refresh();
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (mounted && widget.allowed()) {
        _refresh();
        setState(() => _message = error.message);
      }
    } on Exception {
      if (mounted && widget.allowed()) setState(() => _message = '无法保存外发授权');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _changes.removeListener(_refresh);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.allowed()) return const SizedBox.shrink();
    return FutureBuilder<BookModelPreflight?>(
      future: _plan,
      builder: (context, snapshot) {
        final waiting = snapshot.connectionState != ConnectionState.done;
        final plan = waiting ? null : snapshot.data;
        return AlertDialog(
          constraints: _scene == ModelScene.rewrite
              ? const BoxConstraints(maxWidth: 820)
              : null,
          insetPadding: _scene == ModelScene.rewrite
              ? const EdgeInsets.symmetric(horizontal: 12, vertical: 16)
              : null,
          title: const Text('模型授权检查'),
          scrollable: true,
          content: SizedBox(
            width: _scene == ModelScene.rewrite ? 760 : 480,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(widget.chapter),
                Text(
                  widget.selectionLength == null
                      ? widget.selectionLabel
                      : '${widget.selectionLabel} ${widget.selectionLength} 个 UTF-16 单元',
                ),
                if (widget.fixedScene)
                  Text(_scene.label)
                else
                  DropdownButtonFormField<ModelScene>(
                    initialValue: _scene,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: '检查用途'),
                    items: [
                      for (final scene in widget.scenes)
                        DropdownMenuItem(
                          value: scene,
                          child: Text(scene.label),
                        ),
                    ],
                    onChanged: _busy ? null : _choose,
                  ),
                if (waiting)
                  const LinearProgressIndicator()
                else if (plan == null)
                  const Text('当前选区的模型授权无法检查')
                else
                  ..._details(plan),
                if (_message case final message?) Text(message),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
            if (!_busy && !waiting)
              TextButton(onPressed: _refresh, child: const Text('刷新检查')),
            if (!_busy && plan != null)
              if (plan.permission ==
                  ExternalSharingDecision.supervisionApprovalRequired)
                FilledButton(
                  onPressed: () => _confirm(plan, supervised: true),
                  child: const Text('设置监管批准'),
                )
              else if (plan.permission ==
                  ExternalSharingDecision.consentRequired)
                FilledButton(
                  onPressed: () => _confirm(plan, supervised: false),
                  child: const Text('同意此用途'),
                )
              else if (widget.canPrepare(plan))
                FilledButton(
                  onPressed: () => Navigator.pop(context, plan),
                  child: const Text('准备模型请求'),
                ),
          ],
        );
      },
    );
  }

  List<Widget> _details(BookModelPreflight plan) {
    final binding = plan.binding;
    final service = binding?.service;
    return [
      const SizedBox(height: 12),
      if (service != null) ...[
        Text(service.label),
        Text(
          [
            service.protocol.label,
            if (service.model.isNotEmpty) service.model,
          ].join(' · '),
        ),
        const Text('HTTPS 目的地'),
        SelectableText(service.endpoint.toString()),
        if (plan.scene == ModelScene.onlineTranslation) ...[
          if (service.region case final region? when region.isNotEmpty)
            Text('资源区域 · $region'),
          const Text('微软说明标准文本翻译不会持久保存提交的正文。自定义地址的数据处理规则由其运营方决定。'),
        ],
      ],
      Text(switch (plan.permission) {
        ExternalSharingDecision.allowed => '读者同意和适用的监管批准已满足',
        ExternalSharingDecision.policyUnavailable => '外发授权暂不可用',
        ExternalSharingDecision.contentBlocked => '当前正文受读取规则限制',
        ExternalSharingDecision.privateBookLocked => '私密书架已锁定',
        ExternalSharingDecision.privateBookLocalOnly => '私密书仅本机处理',
        ExternalSharingDecision.consentRequired => '此服务和用途需要读者同意',
        ExternalSharingDecision.supervisionApprovalRequired => '此服务和用途需要监管批准',
        null => binding?.status.label ?? '模型用途尚未配置',
      }),
      if (plan.target != null) const Text('真实请求前还需核对实际载荷及用量。'),
    ];
  }
}
