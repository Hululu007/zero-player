import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_qjs_next/flutter_qjs.dart';

Future<String>? _hanTable;
Future<String> legadoHanTable() => _hanTable ??= rootBundle.loadString(
  'assets/catalogs/books/chinese-search-fold.txt',
);

({Object? value, List<Object?> bindings, bool failed}) evaluateLegadoScript(
  String setup,
  String script,
  String Function(Object?) handle,
) {
  late final QuickJsRuntime2 runtime;
  try {
    runtime = QuickJsRuntime2(
      timeout: 160,
      memoryLimit: 24 * 1024 * 1024,
      stackSize: 256 * 1024,
      autoExecutePendingJobs: false,
      webApis: const JsWebApis.none(),
    );
  } on Object {
    // A missing runtime may invalidate a required rule. Optional fields
    // should still allow the rest of the record to be used.
    throw const FormatException('无法启动书源脚本运行时');
  }
  try {
    runtime.onMessage('legado', handle);
    final initial = runtime.evaluate(setup);
    if (initial.isError) {
      return (value: null, bindings: const [], failed: true);
    }
    Object? value;
    var failed = false;
    try {
      value = runtime.evaluateJson(script);
    } on Object {
      failed = true;
    }
    final bindings = runtime.evaluateJson('__zpLegadoBindings()');
    return (
      bindings: bindings is List ? bindings : const [],
      value: value,
      failed: failed,
    );
  } on Object {
    return (value: null, bindings: const [], failed: true);
  } finally {
    runtime.dispose();
  }
}
