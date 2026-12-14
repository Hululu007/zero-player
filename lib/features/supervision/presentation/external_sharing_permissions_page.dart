import 'package:flutter/material.dart';

import '../../../app/list_keyboard_navigation.dart';
import '../../../app/widgets.dart';
import '../../../core/network/header_policy.dart';
import '../../settings/application/configured_model_target.dart';
import '../../settings/data/model_scene_bindings.dart';
import '../../settings/data/model_service_store.dart';
import '../application/external_sharing_policy.dart';
import '../application/supervision_controller.dart';
import 'sensitive_action.dart';

part 'configured_model_approval_form.dart';

typedef _VisibleGrants = ({
  List<ExternalSharingTarget> targets,
  List<ModelService> models,
});

Future<void> showExternalSharingPermissions(
  BuildContext context,
  ExternalSharingPolicy policy, {
  ModelServiceStore? modelServices,
}) => _openPermissionsPage(context, policy, modelServices: modelServices);

Future<void> _openPermissionsPage(
  BuildContext context,
  ExternalSharingPolicy policy, {
  SensitiveSession? session,
  ModelServiceStore? modelServices,
}) => Navigator.of(context, rootNavigator: true).push<void>(
  MaterialPageRoute<void>(
    builder: (_) => _PermissionsPage(
      policy: policy,
      session: session,
      modelServices: modelServices,
    ),
  ),
);

final class _PermissionsPage extends StatefulWidget {
  const _PermissionsPage({
    required this.policy,
    this.session,
    this.modelServices,
  });

  final ExternalSharingPolicy policy;
  final SensitiveSession? session;
  final ModelServiceStore? modelServices;

  @override
  State<_PermissionsPage> createState() => _PermissionsPageState();
}

final class _PermissionsPageState extends State<_PermissionsPage> {
  late Future<_VisibleGrants?> _entries;
  bool _busy = false;
  ExternalSharingPolicy get _policy => widget.policy;
  bool get _admin => widget.session != null;

  @override
  void initState() {
    super.initState();
    _entries = _readEntries();
    _policy.addListener(_refresh);
  }

  @override
  void dispose() {
    _policy.removeListener(_refresh);
    super.dispose();
  }

  Future<_VisibleGrants?> _readEntries() async {
    try {
      await _policy.load();
      final session = widget.session;
      final targets = session == null
          ? _policy.consents
          : await session.run(() async => _policy.supervisedApprovals());
      return (targets: targets, models: await _readModels());
    } catch (_) {
      return null;
    }
  }

  Future<List<ModelService>> _readModels() async {
    try {
      return await widget.modelServices?.list() ?? const [];
    } on FormatException {
      return const [];
    }
  }

  void _refresh() {
    final entries = _readEntries();
    setState(() {
      _entries = entries;
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await perform(context, action);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openAdmin() => _run(() async {
    SensitiveSession? session;
    try {
      await runSensitive(
        context,
        _policy.supervision,
        SensitiveOperation.supervision,
        () async {
          session = _policy.supervision.createSession(
            SensitiveOperation.supervision,
          );
        },
        explanation: '验证后可以在此页面查看本机的监管批准。',
      );
      if (mounted && session?.valid == true) {
        await _openPermissionsPage(
          context,
          _policy,
          session: session,
          modelServices: widget.modelServices,
        );
      }
    } finally {
      session?.close();
    }
  });

  Future<void> _approveModel(List<ModelService> profiles) => _run(() async {
    final store = widget.modelServices;
    if (store == null || widget.session?.valid != true) return;
    final choice = await showDialog<(ModelService, ModelScene)>(
      context: context,
      builder: (dialog) => ListenableBuilder(
        listenable: _policy,
        builder: (context, _) => widget.session?.valid == true
            ? _ConfiguredModelApprovalForm(profiles)
            : AlertDialog(
                content: const Text('监管授权已失效，请返回后重新验证'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialog),
                    child: const Text('关闭'),
                  ),
                ],
              ),
      ),
    );
    if (choice == null || !mounted) return;
    final (service, scene) = choice;
    await _write(
      configuredModelTarget(service, scene),
      allowed: true,
      validateCurrent: () async {
        if (!(await store.list()).contains(service)) {
          throw const FormatException('模型配置已变化，请重新选择');
        }
      },
    );
  });

  Future<void> _addApproval() => _run(() async {
    final target = await showDialog<ExternalSharingTarget>(
      context: context,
      builder: (_) => const _ApprovalForm(),
    );
    if (target == null || !mounted) return;
    await _write(target, allowed: true);
  });

  Future<void> _revoke(ExternalSharingTarget target) => _run(() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => ListenableBuilder(
        listenable: _policy,
        builder: (_, _) {
          final expired = widget.session?.valid == false;
          return AlertDialog(
            title: Text(_admin ? '撤销监管批准' : '撤销读者同意'),
            scrollable: true,
            content: Text(
              expired
                  ? '监管授权已失效，请返回后重新验证。'
                  : '${target.serviceId}\n${target.origin}\n${_purposeLabel(target.purpose)}\n\n'
                        '撤销后，依赖此权限的请求需要重新获得授权。此前发送的数据按接收方条款处理。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: const Text('取消'),
              ),
              if (!expired)
                FilledButton(
                  onPressed: () => Navigator.pop(dialog, true),
                  child: const Text('撤销权限'),
                ),
            ],
          );
        },
      ),
    );
    if (confirmed == true && mounted) await _write(target, allowed: false);
  });

  Future<void> _write(
    ExternalSharingTarget target, {
    required bool allowed,
    Future<void> Function()? validateCurrent,
  }) async {
    final session = widget.session;
    if (session == null) {
      await _policy.setConsent(target, allowed);
      return;
    }
    void checkSession() {
      if (!mounted || !session.valid) {
        throw const FormatException('请返回后重新验证监管密码');
      }
    }

    checkSession();
    await runSensitive(
      context,
      _policy.supervision,
      SensitiveOperation.supervision,
      () async {
        checkSession();
        await _policy.setSupervisedApproval(
          target,
          allowed,
          validateCurrent: validateCurrent,
          checkCurrent: checkSession,
        );
      },
      explanation: '验证后仅修改所选服务、来源和用途的监管批准。',
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(_admin ? '监管批准' : 'AI 与外发权限')),
    body: SafeArea(
      child: PageListNavigation(
        child: FutureBuilder<_VisibleGrants?>(
          future: _entries,
          builder: (context, snapshot) => ListView(
            padding: const EdgeInsets.all(20),
            children: _options(snapshot),
          ),
        ),
      ),
    ),
  );

  List<Widget> _options(AsyncSnapshot<_VisibleGrants?> snapshot) {
    if (widget.session?.valid == false) {
      return const [ListTile(title: Text('监管授权已失效，请返回后重新验证'))];
    }
    if (snapshot.connectionState != ConnectionState.done) {
      return const [LinearProgressIndicator()];
    }
    final data = snapshot.data;
    if (data == null) {
      return const [ListTile(title: Text('本机外发授权暂不可用，外发已阻止'))];
    }
    final (targets: entries, :models) = data;
    final guard = _policy.supervision;
    return [
      ListTile(
        title: Text(_admin ? '获准的服务和用途' : '读者同意'),
        subtitle: Text(
          _admin
              ? '监管启用时，外发须同时满足监管批准和读者同意。'
              : '外发前按服务、HTTPS 来源和用途确认。本机保存同意记录。私密书只使用本机能力。'
                    '${guard.enabled ? '监管已开启，外发还须获监管批准。' : ''}',
        ),
      ),
      if (entries.isEmpty) ListTile(title: Text(_admin ? '尚无监管批准' : '尚无读者同意')),
      for (final target in entries)
        ListTile(
          title: Text(
            models
                    .where(
                      (service) =>
                          service.id == target.serviceId &&
                          HeaderPolicy.origin(service.endpoint) ==
                              target.origin,
                    )
                    .firstOrNull
                    ?.label ??
                target.serviceId,
          ),
          subtitle: Text('${target.origin}\n${_purposeLabel(target.purpose)}'),
          isThreeLine: true,
          trailing: IconButton(
            tooltip: _admin ? '撤销监管批准' : '撤销读者同意',
            icon: const Icon(Icons.remove_circle_outline),
            onPressed: _busy ? null : () => _revoke(target),
          ),
        ),
      if (_admin && models.isNotEmpty)
        ListTile(
          leading: const Icon(Icons.tune),
          title: const Text('批准已配置的模型'),
          onTap: _busy ? null : () => _approveModel(models),
        ),
      if (_admin)
        ListTile(
          leading: const Icon(Icons.add),
          title: const Text('添加监管批准'),
          onTap: _busy ? null : _addApproval,
        )
      else
        ListTile(
          leading: const Icon(Icons.lock_outlined),
          title: const Text('监管批准'),
          subtitle: Text(guard.configured ? '使用监管密码查看和管理' : '设置监管密码后可管理'),
          trailing: const Icon(Icons.chevron_right),
          onTap: _busy || !guard.configured ? null : _openAdmin,
        ),
    ];
  }
}

final class _ApprovalForm extends StatefulWidget {
  const _ApprovalForm();

  @override
  State<_ApprovalForm> createState() => _ApprovalFormState();
}

final class _ApprovalFormState extends State<_ApprovalForm> {
  String _origin = '', _service = '';
  ExternalSharingPurpose? _purpose;
  String? _error;

  void _submit() {
    final uri = Uri.tryParse(_origin.trim());
    final purpose = _purpose;
    if (uri == null ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.host.contains('*') ||
        (uri.path.isNotEmpty && uri.path != '/')) {
      setState(() => _error = '请填写 HTTPS 来源，只包含主机和可选端口');
      return;
    }
    if (purpose == null) {
      setState(() => _error = '请选择外发用途');
      return;
    }
    try {
      Navigator.pop(
        context,
        ExternalSharingTarget(
          endpoint: uri,
          serviceId: _service.trim(),
          purpose: purpose,
        ),
      );
    } on FormatException {
      setState(() => _error = '请检查 HTTPS 来源及服务 ID。服务 ID 仅接受字母、数字、点、下划线和连字符。');
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('添加监管批准'),
    scrollable: true,
    content: SizedBox(
      width: 480,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            decoration: const InputDecoration(labelText: 'HTTPS 来源'),
            keyboardType: TextInputType.url,
            autocorrect: false,
            enableSuggestions: false,
            maxLength: 300,
            onChanged: (value) => _origin = value,
          ),
          TextField(
            decoration: const InputDecoration(labelText: '服务 ID'),
            autocorrect: false,
            enableSuggestions: false,
            maxLength: 96,
            onChanged: (value) => _service = value,
          ),
          DropdownButtonFormField<ExternalSharingPurpose>(
            decoration: const InputDecoration(labelText: '外发用途'),
            isExpanded: true,
            items: [
              for (final purpose in ExternalSharingPurpose.values)
                DropdownMenuItem(
                  value: purpose,
                  child: Text(_purposeLabel(purpose)),
                ),
            ],
            onChanged: (value) => _purpose = value,
          ),
          if (_error case final error?)
            Text(
              error,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: _submit, child: const Text('确认批准')),
    ],
  );
}

String _purposeLabel(ExternalSharingPurpose purpose) => switch (purpose) {
  ExternalSharingPurpose.translation => '翻译',
  ExternalSharingPurpose.rewrite => '改写',
  ExternalSharingPurpose.memoryReview => '记忆提取与一致性复核',
  ExternalSharingPurpose.terminology => '术语提取',
  ExternalSharingPurpose.summary => '总结',
  ExternalSharingPurpose.questionAnswering => '阅读答疑',
  ExternalSharingPurpose.speech => '语音朗读',
};
