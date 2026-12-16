import 'package:flutter_qjs_next/flutter_qjs.dart';

({Object? value, List<Object?> requests, List<Object?> bindings, bool failed})
evaluateLegadoScript(String setup, String script) {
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
    final initial = runtime.evaluate(setup);
    if (initial.isError) {
      return (
        value: null,
        requests: const [],
        bindings: const [],
        failed: true,
      );
    }
    Object? value;
    var failed = false;
    try {
      value = runtime.evaluateJson(script);
    } on Object {
      failed = true;
    }
    final requests = runtime.evaluateJson('__zpLegadoRequests()');
    final bindings = runtime.evaluateJson('__zpLegadoBindings()');
    return (
      bindings: bindings is List ? bindings : const [],
      value: value,
      requests: requests is List ? requests : const [],
      failed: failed,
    );
  } on Object {
    return (value: null, requests: const [], bindings: const [], failed: true);
  } finally {
    runtime.dispose();
  }
}
