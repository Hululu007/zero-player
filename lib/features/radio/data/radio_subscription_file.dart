import 'dart:convert';

import '../../../core/network/network_target_policy.dart';
import '../domain/radio_subscription.dart';

const _schema = 'zero-player/radio-subscriptions';
const radioFileLimit = 512 * 1024;

String encodeRadioSubscriptions(Iterable<RadioSubscription> entries) {
  final data = const JsonEncoder.withIndent('  ').convert({
    'schema': _schema,
    'version': 1,
    'subscriptions': [
      for (final s in entries)
        {
          'name': s.name,
          'url': s.url.removeFragment().toString(),
          'enabled': false,
        },
    ],
  });
  parseRadioSubscriptions(data);
  return data;
}

List<RadioSubscription> parseRadioSubscriptions(String input) {
  if (utf8.encode(input).length > radioFileLimit) {
    throw const FormatException('广播订阅文件超过 512 KiB');
  }
  final data = jsonDecode(input);
  if (data is! Map ||
      data['schema'] != _schema ||
      data['version'] != 1 ||
      data['subscriptions'] is! List) {
    throw const FormatException('请选择 Zero Player 广播订阅 JSON 文件');
  }
  final rows = data['subscriptions'] as List;
  if (rows.isEmpty || rows.length > 50) {
    throw const FormatException('文件中需有 1 至 50 个广播订阅');
  }
  final unique = <String, RadioSubscription>{};
  for (final row in rows) {
    if (row is! Map) throw const FormatException('广播订阅格式无效');
    final parsed = RadioSubscription.fromJson(row);
    final url = parsed.url.removeFragment();
    const NetworkTargetPolicy().validateAccess(url, originalOrigin: true);
    final item = RadioSubscription(
      name: parsed.name.trim(),
      url: url,
      enabled: false,
    );
    unique.putIfAbsent(item.id, () => item);
  }
  return unique.values.toList();
}
