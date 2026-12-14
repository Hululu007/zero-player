import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../../supervision/application/supervision_controller.dart';
import '../../supervision/presentation/sensitive_action.dart';
import '../data/model_scene_bindings.dart';
import '../data/model_service_store.dart';

typedef _SceneChoice = ({
  ModelBindingMode mode,
  ModelService? service,
  ModelReasoningEffort reasoning,
});

final class ModelSceneBindingsPage extends StatefulWidget {
  const ModelSceneBindingsPage({
    super.key,
    required this.bindings,
    required this.supervision,
    this.allowed,
    this.accessChanges,
  });

  final ModelSceneBindings bindings;
  final SupervisionController supervision;
  final bool Function()? allowed;
  final Listenable? accessChanges;

  @override
  State<ModelSceneBindingsPage> createState() => _ModelSceneBindingsState();
}

final class _ModelSceneBindingsState extends State<ModelSceneBindingsPage> {
  late Future<ModelBindingOverview> _overview = widget.bindings.overview(
    _check,
  );
  bool _busy = false;
  bool get _allowed => widget.allowed?.call() ?? true;

  @override
  void initState() {
    super.initState();
    widget.accessChanges?.addListener(_accessChanged);
  }

  void _accessChanged() {
    if (!mounted || _allowed) return;
    _closeAfterFrame(context);
    setState(() {});
  }

  @override
  void dispose() {
    widget.accessChanges?.removeListener(_accessChanged);
    super.dispose();
  }

  void _check() {
    if (!mounted || !_allowed) throw const RequestCancelled();
  }

  Future<void> _edit(ModelScene scene, ModelBindingOverview overview) async {
    final choice = await showDialog<_SceneChoice>(
      context: context,
      builder: (dialog) {
        final changes = widget.accessChanges;
        if (changes == null) return _choices(dialog, scene, overview);
        return ListenableBuilder(
          listenable: changes,
          builder: (context, _) {
            if (_allowed) return _choices(context, scene, overview);
            _closeAfterFrame(context);
            return const SizedBox.shrink();
          },
        );
      },
    );
    if (choice != null) await _saveChoice(scene, overview, choice);
  }

  Future<void> _editReasoning(
    ModelScene scene,
    ModelBindingOverview overview,
    ModelBindingResolution binding,
  ) async {
    final service = binding.service;
    if (service == null) return;
    final effort = await showDialog<ModelReasoningEffort>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: Text('${scene.label} · 推理强度'),
        children: [
          for (final value in ModelReasoningEffort.values)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialog, value),
              child: Text(value.label),
            ),
        ],
      ),
    );
    if (effort == null) return;
    await _saveChoice(scene, overview, (
      mode: ModelBindingMode.service,
      service: service,
      reasoning: effort,
    ));
  }

  Future<void> _saveChoice(
    ModelScene scene,
    ModelBindingOverview overview,
    _SceneChoice choice,
  ) async {
    if (!mounted || !_allowed || _busy) return;
    setState(() => _busy = true);
    try {
      final saved = await runSensitive(
        context,
        widget.supervision,
        SensitiveOperation.settings,
        () => widget.bindings.assign(
          scene: scene,
          previous: overview.own,
          mode: choice.mode,
          service: choice.service,
          reasoning: choice.reasoning,
          check: _check,
        ),
      );
      if (saved && mounted && _allowed) {
        setState(() {
          _overview = widget.bindings.overview(_check);
        });
      }
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      _notice(error.message);
    } on Exception {
      _notice('无法保存模型用途设置');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _notice(String text) {
    if (!mounted || !_allowed) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Widget _choices(
    BuildContext dialog,
    ModelScene scene,
    ModelBindingOverview data,
  ) {
    final own = data.own.choice(scene);
    final available = data.profiles.where(
      (item) => scene.supports(item.$1.protocol),
    );
    return AlertDialog(
      title: Text(scene.label),
      scrollable: true,
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (data.own.bookScoped)
              ListTile(
                title: const Text('沿用默认设置'),
                selected: own.mode == ModelBindingMode.inherit,
                onTap: () => Navigator.pop(dialog, (
                  mode: ModelBindingMode.inherit,
                  service: null,
                  reasoning: ModelReasoningEffort.automatic,
                )),
              ),
            ListTile(
              title: const Text('仅本机处理'),
              selected: own.mode == ModelBindingMode.local,
              onTap: () => Navigator.pop(dialog, (
                mode: ModelBindingMode.local,
                service: null,
                reasoning: ModelReasoningEffort.automatic,
              )),
            ),
            for (final (service, bound) in available)
              ListTile(
                title: Text(service.label),
                subtitle: Text(_profileSummary(service, bound: bound)),
                selected:
                    own.id == service.id &&
                    data.scenes[scene]?.status != ModelBindingStatus.changed,
                onTap: () => Navigator.pop(dialog, (
                  mode: ModelBindingMode.service,
                  service: service,
                  reasoning: own.id == service.id
                      ? own.reasoning
                      : ModelReasoningEffort.automatic,
                )),
              ),
            if (available.isEmpty) const ListTile(title: Text('尚无适用于此用途的配置')),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialog),
          child: const Text('取消'),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_allowed) return const Scaffold();
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.bindings.bookScoped ? '本书模型用途' : '按用途选择模型'),
      ),
      body: SafeArea(
        child: FutureBuilder<ModelBindingOverview>(
          future: _overview,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            final overview = snapshot.data;
            if (overview == null) {
              return const Center(child: Text('模型用途设置无法读取'));
            }
            return ListView(
              padding: const EdgeInsets.all(20),
              children: [
                for (final entry in overview.scenes.entries)
                  ListTile(
                    title: Text(entry.key.label),
                    subtitle: Text(_bindingSummary(entry.key, entry.value)),
                    trailing: _canSetReasoning(entry.key, entry.value)
                        ? IconButton(
                            tooltip: '${entry.key.label}的推理强度',
                            onPressed: _busy
                                ? null
                                : () => _editReasoning(
                                    entry.key,
                                    overview,
                                    entry.value,
                                  ),
                            icon: const Icon(Icons.psychology_outlined),
                          )
                        : const Icon(Icons.chevron_right),
                    onTap: _busy ? null : () => _edit(entry.key, overview),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

bool _canSetReasoning(ModelScene scene, ModelBindingResolution binding) =>
    switch (binding.service) {
      final service?
          when binding.status == ModelBindingStatus.configured ||
              binding.status == ModelBindingStatus.keyMissing =>
        scene.supportsReasoning(service.protocol),
      _ => false,
    };

String _profileSummary(ModelService service, {required bool bound}) => [
  service.protocol.label,
  if (service.model.isNotEmpty) service.model,
  service.endpoint.origin,
  if (!bound) '待绑定本机密钥',
].join(' · ');

String _bindingSummary(ModelScene scene, ModelBindingResolution binding) => [
  if (binding.inherited) '沿用默认',
  if (binding.service case final service?) ...[
    service.label,
    if (service.model.isNotEmpty) service.model,
  ],
  if (_canSetReasoning(scene, binding))
    '推理强度 ${binding.choice.reasoning.label}',
  binding.status.label,
].join(' · ');

void _closeAfterFrame(BuildContext context) {
  final route = ModalRoute.of(context);
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (route != null && route.isActive) route.navigator?.removeRoute(route);
  });
}
