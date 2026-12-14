import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../../supervision/application/supervision_controller.dart';
import '../../supervision/presentation/sensitive_action.dart';
import '../application/model_service_catalog.dart';
import '../application/model_service_probe.dart';
import '../data/model_scene_bindings.dart';
import '../data/model_service_store.dart';
import 'model_scene_bindings_page.dart';

part 'model_service_probe_dialog.dart';

final class ModelServicesPage extends StatefulWidget {
  const ModelServicesPage({
    super.key,
    required this.store,
    required this.supervision,
    this.catalog = const ModelServiceCatalog(),
    this.probe = const ModelServiceProbe(),
  });
  final ModelServiceStore store;
  final SupervisionController supervision;
  final ModelServiceCatalog catalog;
  final ModelServiceProbe probe;

  @override
  State<ModelServicesPage> createState() => _ModelServicesPageState();
}

final class _ModelServicesPageState extends State<ModelServicesPage> {
  late Future<List<(ModelService, bool)>> _services = _load();
  bool _busy = false;

  Future<List<(ModelService, bool)>> _load() async => [
    for (final service in await widget.store.list())
      (service, await widget.store.hasSecret(service)),
  ];

  Future<void> _change(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final applied = await runSensitive(
        context,
        widget.supervision,
        SensitiveOperation.settings,
        action,
      );
      if (applied && mounted) {
        final future = _load();
        setState(() {
          _services = future;
        });
      }
    } on FormatException catch (error) {
      _notice(error.message);
    } on Exception {
      _notice('无法保存模型配置，请检查设备的凭据保护服务');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _notice(String message) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _edit([ModelService? service]) async {
    final input = await showDialog<_ModelServiceInput>(
      context: context,
      builder: (_) => _ModelServiceDialog(
        service,
        widget.store,
        widget.supervision,
        widget.catalog,
        widget.probe,
      ),
    );
    if (input == null || !mounted) return;
    await _change(
      () => widget.store.save(
        label: input.label,
        protocol: input.protocol,
        endpoint: input.endpoint,
        model: input.model,
        secret: input.secret,
        region: input.region,
        previous: service,
      ),
    );
  }

  Future<void> _remove(ModelService service) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('移除模型服务？'),
        content: Text('将删除「${service.label}」及其本机密钥。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await _change(() => widget.store.remove(service));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('模型服务')),
    body: SafeArea(
      child: FutureBuilder<List<(ModelService, bool)>>(
        future: _services,
        builder: (context, snapshot) {
          if (snapshot.hasError) return const Center(child: Text('模型配置无法读取'));
          final entries = snapshot.data;
          if (entries == null) {
            return const Center(child: CircularProgressIndicator());
          }
          return ListView(
            padding: const EdgeInsets.all(20),
            children: [
              if (entries.isEmpty) const ListTile(title: Text('尚未配置模型服务')),
              for (final (entry, bound) in entries)
                ListTile(
                  title: Text(entry.label),
                  subtitle: Text(
                    [
                      if (entry.region case final region?)
                        '${entry.protocol.label} · ${region.isEmpty ? '全局' : region}'
                      else
                        '${entry.protocol.label} · ${entry.model}',
                      entry.endpoint.origin,
                      if (!bound) '待绑定本机密钥',
                    ].join('\n'),
                  ),
                  onTap: _busy ? null : () => _edit(entry),
                  trailing: IconButton(
                    onPressed: _busy ? null : () => _remove(entry),
                    icon: const Icon(Icons.delete_outline),
                    tooltip: '移除配置',
                  ),
                ),
              ListTile(
                leading: const Icon(Icons.add),
                title: const Text('添加模型服务'),
                onTap: _busy ? null : _edit,
              ),
              ListTile(
                leading: const Icon(Icons.tune),
                title: const Text('按用途选择模型'),
                trailing: const Icon(Icons.chevron_right),
                onTap: _busy
                    ? null
                    : () => Navigator.of(context).push<void>(
                        MaterialPageRoute(
                          builder: (_) => ModelSceneBindingsPage(
                            bindings: ModelSceneBindings(widget.store),
                            supervision: widget.supervision,
                          ),
                        ),
                      ),
              ),
            ],
          );
        },
      ),
    ),
  );
}

typedef _ModelServiceInput = ({
  String label,
  ModelServiceProtocol protocol,
  Uri endpoint,
  String model,
  String secret,
  String? region,
});

final class _ModelServiceDialog extends StatefulWidget {
  const _ModelServiceDialog(
    this.service,
    this.store,
    this.supervision,
    this.catalog,
    this.probe,
  );
  final ModelService? service;
  final ModelServiceStore store;
  final SupervisionController supervision;
  final ModelServiceCatalog catalog;
  final ModelServiceProbe probe;
  @override
  State<_ModelServiceDialog> createState() => _ModelServiceDialogState();
}

final class _ModelServiceDialogState extends State<_ModelServiceDialog>
    with WidgetsBindingObserver {
  late final _label = TextEditingController(text: widget.service?.label);
  late final _endpoint = TextEditingController(
    text: widget.service?.endpoint.toString(),
  );
  late final _model = TextEditingController(text: widget.service?.model);
  late final _region = TextEditingController(text: widget.service?.region);
  final _secret = TextEditingController();
  late ModelServiceProtocol _protocol =
      widget.service?.protocol ?? ModelServiceProtocol.openAiCompatible;
  final _form = GlobalKey<FormState>();
  CancellationToken? _catalogRequest;
  List<String> _models = const [];
  String? _catalogMessage;
  CancellationToken? _probeRequest;
  ({ModelProbeCapability capability, ModelProbeResult result})? _probeReport;
  String? _probeMessage;
  bool get _translator => _protocol == ModelServiceProtocol.azureTranslator;
  bool get _networkBusy => _catalogRequest != null || _probeRequest != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) return;
    if (_catalogRequest != null) _clearCatalog();
    if (_probeRequest != null) _clearProbe();
  }

  void _selectProtocol(ModelServiceProtocol? protocol) {
    if (protocol == null) return;
    _clearCatalog();
    _clearProbe();
    setState(() {
      _protocol = protocol;
      if (_translator && _endpoint.text.trim().isEmpty) {
        _endpoint.text = 'https://api.cognitive.microsofttranslator.com';
      }
    });
  }

  void _save() {
    if (_form.currentState?.validate() != true) return;
    Navigator.pop(context, (
      label: _label.text,
      protocol: _protocol,
      endpoint: Uri.parse(_endpoint.text.trim()),
      model: _model.text,
      secret: _secret.text,
      region: _translator ? _region.text : null,
    ));
  }

  void _clearCatalog() {
    _catalogRequest?.cancel();
    if (_catalogRequest == null && _models.isEmpty && _catalogMessage == null) {
      return;
    }
    setState(() {
      _catalogRequest = null;
      _models = const [];
      _catalogMessage = null;
    });
  }

  void _clearProbe() {
    _probeRequest?.cancel();
    if (_probeRequest == null &&
        _probeReport == null &&
        _probeMessage == null) {
      return;
    }
    setState(() {
      _probeRequest = null;
      _probeReport = null;
      _probeMessage = null;
    });
  }

  bool _currentRequest(CancellationToken token) =>
      mounted &&
      !token.isCancelled &&
      (identical(_catalogRequest, token) || identical(_probeRequest, token));

  Future<T?> _withCredential<T>(
    CancellationToken token,
    String typedKey,
    Future<T> Function(Uint8List, void Function(), Future<void> Function()?)
    request,
  ) async {
    final existing = widget.service;
    final supervision = widget.supervision;
    if (typedKey.isEmpty && existing == null) {
      throw const FormatException('请先填写 API 密钥');
    }
    T? result;
    await runSensitive(
      context,
      supervision,
      SensitiveOperation.settings,
      () async {
        final revision = supervision.authorizationRevision;
        void cancelOnRevocation() {
          if (supervision.authorizationRevision == revision ||
              !_currentRequest(token)) {
            return;
          }
          if (identical(_catalogRequest, token)) {
            _clearCatalog();
          } else {
            _clearProbe();
          }
        }

        void require() {
          if (!_currentRequest(token) ||
              supervision.authorizationRevision != revision) {
            throw const RequestCancelled();
          }
          widget.store.authorize();
        }

        Future<void> verifySavedCredential() async {
          require();
          if (!(await widget.store.list()).contains(existing)) {
            throw const FormatException('已保存的服务或密钥发生变化，请重新打开配置');
          }
          require();
        }

        require();
        final saved = typedKey.isEmpty;
        supervision.addListener(cancelOnRevocation);
        Uint8List? key;
        try {
          key = saved
              ? await widget.store.readSecret(existing!)
              : Uint8List.fromList(utf8.encode(typedKey));
          require();
          result = await request(
            key,
            require,
            saved ? verifySavedCredential : null,
          );
          if (saved) await verifySavedCredential();
          require();
        } finally {
          if (key != null) key.fillRange(0, key.length, 0);
          supervision.removeListener(cancelOnRevocation);
        }
      },
    );
    return result;
  }

  Future<void> _loadCatalog() async {
    if (_networkBusy) return;
    final token = CancellationToken();
    final address = _endpoint.text.trim();
    final typedSecret = _secret.text;
    final protocol = _protocol;
    setState(() {
      _catalogRequest = token;
      _models = const [];
      _catalogMessage = null;
    });
    try {
      final endpoint = Uri.tryParse(address);
      if (endpoint == null) throw const FormatException('请输入 HTTPS 服务地址');
      ModelServiceCatalog.endpointFor(endpoint, protocol: protocol);
      final models = await _withCredential(
        token,
        typedSecret,
        (key, require, verify) => widget.catalog.load(
          endpoint,
          key,
          token,
          require: require,
          protocol: protocol,
          verifyCredential: verify,
        ),
      );
      if (_currentRequest(token) && models != null) {
        setState(() => _models = models);
      }
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (mounted && !token.isCancelled) {
        setState(() => _catalogMessage = error.message);
      }
    } on Exception {
      if (mounted && !token.isCancelled) {
        setState(() => _catalogMessage = '暂时无法获取模型列表');
      }
    } finally {
      if (mounted && identical(_catalogRequest, token)) {
        setState(() => _catalogRequest = null);
      }
    }
  }

  Future<void> _testCapability(ModelProbeCapability capability) async {
    if (_networkBusy) return;
    final token = CancellationToken();
    final typedKey = _secret.text;
    setState(() {
      _probeRequest = token;
      _probeReport = null;
      _probeMessage = null;
    });
    try {
      final address = Uri.tryParse(_endpoint.text.trim());
      if (address == null) throw const FormatException('请输入 HTTPS 服务地址');
      if (widget.service == null && typedKey.isEmpty) {
        throw const FormatException('请先填写 API 密钥');
      }
      final sample = ModelProbeRequest(
        capability: capability,
        protocol: _protocol,
        address: address,
        model: _model.text,
        region: _translator ? _region.text : null,
      );
      final confirmed = await _confirmModelProbe(context, sample);
      if (!_currentRequest(token) || !confirmed) return;
      final result = await _withCredential(
        token,
        typedKey,
        (key, require, verify) => widget.probe.run(
          sample,
          key,
          token,
          require: require,
          verifyCredential: verify,
        ),
      );
      if (result != null && _currentRequest(token)) {
        setState(() => _probeReport = (capability: capability, result: result));
      }
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (_currentRequest(token)) setState(() => _probeMessage = error.message);
    } on Exception {
      if (_currentRequest(token)) {
        setState(() => _probeMessage = '暂时无法完成模型样本测试');
      }
    } finally {
      if (mounted && identical(_probeRequest, token)) {
        setState(() => _probeRequest = null);
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _catalogRequest?.cancel();
    _probeRequest?.cancel();
    _secret.clear();
    for (final controller in [_label, _endpoint, _model, _region, _secret]) {
      controller.dispose();
    }
    super.dispose();
  }

  Widget _field(
    TextEditingController controller,
    String label,
    int maximum, {
    bool readOnly = false,
    bool hidden = false,
    bool optional = false,
    String? hint,
  }) => TextFormField(
    controller: controller,
    decoration: InputDecoration(
      labelText: label,
      hintText: hint,
      counterText: '',
    ),
    maxLength: maximum,
    readOnly: readOnly,
    obscureText: hidden,
    autocorrect: false,
    enableSuggestions: !hidden,
    onChanged: (_) {
      if (controller == _endpoint ||
          controller == _secret ||
          controller == _region) {
        _clearCatalog();
        _clearProbe();
      } else if (controller == _model) {
        _clearProbe();
      }
    },
    validator: (raw) {
      final value = raw?.trim() ?? '';
      if ((optional || hidden && widget.service != null) && value.isEmpty) {
        return null;
      }
      if (value.isEmpty) return '请填写此项';
      if (identical(controller, _endpoint)) {
        final uri = Uri.tryParse(value);
        if (uri == null || uri.scheme != 'https' || !uri.hasAuthority) {
          return '请输入 HTTPS 地址';
        }
      }
      return null;
    },
  );

  @override
  Widget build(BuildContext context) {
    final existing = widget.service != null;
    final azureSpeech = _protocol == ModelServiceProtocol.azureSpeech;
    return AlertDialog(
      title: Text(existing ? '编辑模型服务' : '添加模型服务'),
      scrollable: true,
      content: SizedBox(
        width: 480,
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _field(_label, '服务名称', 80),
              DropdownButtonFormField<ModelServiceProtocol>(
                initialValue: _protocol,
                isExpanded: true,
                decoration: const InputDecoration(labelText: '服务协议'),
                items: [
                  for (final protocol in ModelServiceProtocol.values)
                    DropdownMenuItem(
                      value: protocol,
                      child: Text(
                        protocol.label,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: existing ? null : _selectProtocol,
              ),
              _field(
                _endpoint,
                'HTTPS 服务地址',
                1000,
                readOnly: existing,
                hint: switch (_protocol) {
                  ModelServiceProtocol.messages =>
                    'https://api.anthropic.com/v1',
                  ModelServiceProtocol.gemini =>
                    'https://generativelanguage.googleapis.com/v1beta',
                  ModelServiceProtocol.azureSpeech =>
                    'https://<区域>.tts.speech.microsoft.com/cognitiveservices/v1',
                  _ => null,
                },
              ),
              if (_translator)
                _field(
                  _region,
                  '资源区域（全局可留空）',
                  64,
                  optional: true,
                  readOnly: existing,
                )
              else
                _field(
                  _model,
                  azureSpeech ? '默认标准音色 ID' : '模型名称',
                  160,
                  hint: azureSpeech ? 'zh-CN-XiaoxiaoNeural' : null,
                ),
              _field(
                _secret,
                existing ? '新 API 密钥（可选）' : 'API 密钥',
                4096,
                hidden: true,
              ),
              if (ModelServiceCatalog.supports(_protocol))
                ..._modelCatalogControls(),
              ..._probeControls(),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _networkBusy ? null : _save,
          child: const Text('保存到本机'),
        ),
      ],
    );
  }

  List<Widget> _modelCatalogControls() => [
    Align(
      alignment: Alignment.centerLeft,
      child: OutlinedButton.icon(
        onPressed: _networkBusy ? null : _loadCatalog,
        icon: const Icon(Icons.refresh),
        label: Text(_catalogRequest == null ? '获取模型列表' : '正在获取模型列表'),
      ),
    ),
    if (_catalogMessage case final message?)
      Align(alignment: Alignment.centerLeft, child: Text(message)),
    if (_models.isNotEmpty)
      DropdownButton<String>(
        isExpanded: true,
        value: _models.contains(_model.text) ? _model.text : null,
        hint: Text('从 ${_models.length} 个返回的模型中选择'),
        items: [
          for (final model in _models)
            DropdownMenuItem(
              value: model,
              child: Text(model, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: _networkBusy
            ? null
            : (model) {
                if (model == null) return;
                _clearProbe();
                setState(() => _model.text = model);
              },
      ),
  ];

  List<Widget> _probeControls() => [
    Align(
      alignment: Alignment.centerLeft,
      child: Wrap(
        spacing: 8,
        children: [
          for (final capability in ModelProbeCapability.values)
            if (capability.supports(_protocol))
              OutlinedButton.icon(
                onPressed: _networkBusy
                    ? null
                    : () => _testCapability(capability),
                icon: const Icon(Icons.fact_check_outlined),
                label: Text('测试${capability.label}'),
              ),
        ],
      ),
    ),
    if (_probeRequest != null)
      const Align(alignment: Alignment.centerLeft, child: Text('等待样本测试完成')),
    if (_probeMessage case final message?)
      Align(alignment: Alignment.centerLeft, child: Text(message)),
    if (_probeReport case (:final capability, :final result))
      _modelProbeReport(capability, result),
  ];
}
