import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_qjs_next/flutter_qjs.dart';

final _hanTables = <bool, Future<String>>{};
Future<String> legadoHanTable(bool traditional) => _hanTables.putIfAbsent(
  traditional,
  () => rootBundle.loadString(
    traditional
        ? 'assets/catalogs/books/legado-s2t.txt'
        : 'assets/catalogs/books/chinese-search-fold.txt',
  ),
);

// Only the two constant application bridges are compiled. Keep this local to
// the worker isolate. Each row still gets a fresh runtime and native handler.
// Never deserialize a byte buffer supplied by a source or read from storage.
final _bridges = <String, Uint8List>{};

bool _install(QuickJsRuntime2 runtime, String bridge) {
  final code = _bridges.putIfAbsent(
    bridge,
    () => runtime.compile(bridge, 'legado-bridge.js'),
  );
  return !runtime.evaluateBytecode(code).isError;
}

({Object? value, List<Object?> bindings, bool failed}) evaluateLegadoScript(
  String setup,
  String script,
  String Function(Object?) handle, {
  String? bridge,
}) {
  final runtime = _newRuntime();
  try {
    runtime.onMessage('legado', handle);
    final initial = runtime.evaluate(setup);
    if (initial.isError || bridge != null && !_install(runtime, bridge)) {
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

QuickJsRuntime2 _newRuntime() {
  try {
    return QuickJsRuntime2(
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
}

String? evaluateLegadoPage(
  String setup,
  List<({int id, String code})> scripts,
  String extract,
  int delay,
  String Function(Object?) handle,
  bool Function() failed,
) {
  final runtime = _newRuntime();
  final elapsed = Stopwatch()..start();
  var jobs = 0;
  void check() {
    if (failed()) throw const FormatException('页面数据不可用');
    if (elapsed.elapsedMilliseconds > 1200 || jobs > 256) {
      throw const FormatException('动态页面执行超过限制');
    }
  }

  void drain() {
    while (runtime.hasPendingJobs) {
      jobs++;
      check();
      if (runtime.executePendingJob() <= 0) break;
    }
    check();
  }

  try {
    runtime.onMessage('legado', handle);
    if (runtime.evaluate(setup).isError) {
      throw const FormatException('动态页面初始化失败');
    }
    for (final step in scripts) {
      check();
      if (runtime.evaluate('__zpPage.enter(${step.id})').isError) {
        throw const FormatException('无法定位页面脚本');
      }
      final ran = runtime.evaluate('${step.code}\n;void 0');
      // A missing optional library may break an analytics script. Keep
      // executing independent scripts, but never ignore a resource limit.
      if (ran.isError &&
          !RegExp('^(Reference|Type|Syntax)Error').hasMatch(ran.stringResult)) {
        throw const FormatException('动态页面脚本执行失败');
      }
      drain();
    }
    if (runtime.evaluate('__zpPage.finish()').isError) {
      throw const FormatException('动态页面事件处理失败');
    }
    drain();
    for (var i = 0; i < 128; i++) {
      if (runtime.evaluateJson('__zpPage.advance($delay)') != true) break;
      drain();
    }
    if (extract.isEmpty) return null;
    final value = runtime.evaluateJson(extract);
    check();
    if (value is! String || value.trim().isEmpty) {
      throw const FormatException('动态页面提取结果为空');
    }
    return value;
  } on FormatException {
    rethrow;
  } on Object {
    throw const FormatException('动态页面脚本无法执行');
  } finally {
    runtime.dispose();
  }
}
