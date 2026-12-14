part of 'external_sharing_permissions_page.dart';

final class _ConfiguredModelApprovalForm extends StatefulWidget {
  const _ConfiguredModelApprovalForm(this.profiles);
  final List<ModelService> profiles;

  @override
  State<_ConfiguredModelApprovalForm> createState() =>
      _ConfiguredModelApprovalState();
}

final class _ConfiguredModelApprovalState
    extends State<_ConfiguredModelApprovalForm> {
  ModelService? _config;
  ModelScene? _scene;

  @override
  Widget build(BuildContext context) {
    final config = _config;
    final scene = _scene;
    return AlertDialog(
      title: const Text('批准已配置的模型'),
      scrollable: true,
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DropdownButtonFormField<ModelService>(
              initialValue: config,
              isExpanded: true,
              decoration: const InputDecoration(labelText: '模型配置'),
              items: [
                for (final service in widget.profiles)
                  DropdownMenuItem(
                    value: service,
                    child: Text(service.label, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (service) => setState(() {
                _config = service;
                _scene = null;
              }),
            ),
            if (config != null) ...[
              Text(config.endpoint.toString()),
              DropdownButtonFormField<ModelScene>(
                key: ValueKey(config.id),
                initialValue: scene,
                isExpanded: true,
                decoration: const InputDecoration(labelText: '外发用途'),
                items: [
                  for (final candidate in ModelScene.values.where(
                    (item) => item.supports(config.protocol),
                  ))
                    DropdownMenuItem(
                      value: candidate,
                      child: Text(candidate.label),
                    ),
                ],
                onChanged: (selected) => setState(() => _scene = selected),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: config == null || scene == null
              ? null
              : () => Navigator.pop(context, (config, scene)),
          child: const Text('确认批准'),
        ),
      ],
    );
  }
}
