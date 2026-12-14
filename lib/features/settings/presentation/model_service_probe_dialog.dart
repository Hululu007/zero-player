part of 'model_services_page.dart';

Future<bool> _confirmModelProbe(
  BuildContext context,
  ModelProbeRequest sample,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('测试${sample.capability.label}？'),
        scrollable: true,
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('使用当前 API 密钥发送一次内置样本，服务商可能计费。'),
              const SizedBox(height: 12),
              SelectableText('POST ${sample.endpoint}'),
              const SizedBox(height: 8),
              if (sample.model.isNotEmpty) Text('模型或音色  ${sample.model}'),
              if (sample.region case final region?)
                Text('资源区域  ${region.isEmpty ? '全局' : region}'),
              Text('样本  ${sample.sample}'),
              if (sample.completionTokens > 0)
                Text('生成上限  ${sample.completionTokens} token'),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('查看请求正文'),
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: SelectableText(sample.payload),
                  ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('发送样本'),
          ),
        ],
      ),
    ) ??
    false;

Widget _modelProbeReport(
  ModelProbeCapability capability,
  ModelProbeResult result,
) {
  final lines = [
    if (result.httpStatus case final status?)
      'HTTPS 已响应 · HTTP $status'
    else
      '未收到 HTTPS 响应',
    '认证 · ${_probeStateLabel(result.authentication)}',
    '模型或资源 · ${_probeStateLabel(result.model)}',
    '${capability.label} · ${_probeStateLabel(result.capability)}',
    result.detail,
    if (result.usage case final usage?)
      '服务报告用量  输入 ${usage.input} · 输出 ${usage.output} token',
    if (result.audioDuration case final duration?)
      '合成时长  ${(duration.inMilliseconds / 1000).toStringAsFixed(2)} 秒',
  ];
  return Semantics(
    liveRegion: true,
    child: Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: lines.map(Text.new).toList(),
        ),
      ),
    ),
  );
}

String _probeStateLabel(ModelProbeState state) => switch (state) {
  ModelProbeState.passed => '通过',
  ModelProbeState.failed => '未通过',
  ModelProbeState.unverified => '未确认',
};
