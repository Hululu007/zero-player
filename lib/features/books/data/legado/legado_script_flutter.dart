import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_qjs_next/flutter_qjs.dart';

import 'legado_web_bridge.dart';

final _hanTables = <bool, Future<String>>{};
Future<String> legadoHanTable(bool traditional) => _hanTables.putIfAbsent(
  traditional,
  () => rootBundle.loadString(
    traditional
        ? 'assets/catalogs/books/legado-s2t.txt'
        : 'assets/catalogs/books/chinese-search-fold.txt',
  ),
);

// Only the constant application bridges are compiled. Keep this local to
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

QuickJsRuntime2 _newRuntime({bool page = false}) {
  try {
    return QuickJsRuntime2(
      timeout: 160,
      memoryLimit: 24 * 1024 * 1024,
      // A timer callback constructing a Request enters the URL parser
      // several JS frames deeper than an ordinary rule.
      stackSize: (page ? 512 : 256) * 1024,
      autoExecutePendingJobs: false,
      // Data types only. Host fetch is never installed. Resource access
      // goes through the same reviewed document client on each replay.
      webApis: page
          ? const JsWebApis(
              modules: {
                JsWebModule.encoding,
                JsWebModule.blob,
                JsWebModule.http,
              },
            )
          : const JsWebApis.none(),
    );
  } on Object {
    // A missing runtime may invalidate a required rule. Optional fields
    // should still allow the rest of the record to be used.
    throw const FormatException('无法启动书源脚本运行时');
  }
}

String? evaluateLegadoPage(
  String setup,
  Iterable<({int id, String code, bool external})> Function() scripts,
  String extract,
  int delay,
  bool watchResources,
  String Function(Object?) handle,
  bool Function() failed, {
  String? ruleSetup,
  bool Function()? ready,
}) {
  final runtime = _newRuntime(page: true);
  final logging = FlutterQjsLogger.enabled;
  FlutterQjsLogger.enabled = false;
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
    if (runtime.evaluate(setup).isError ||
        !_install(runtime, legadoPageBridge)) {
      throw const FormatException('动态页面初始化失败');
    }
    void execute() {
      for (final step in scripts()) {
        check();
        if (runtime.evaluate('__zpPage.enter(${step.id})').isError) {
          throw const FormatException('无法定位页面脚本');
        }
        final ran = runtime.evaluate('${step.code}\n;void 0');
        // A missing optional library may break an analytics script. Keep
        // executing independent scripts, but never ignore a resource limit.
        if (ran.isError &&
            !RegExp(
              '^(Reference|Type|Syntax)Error',
            ).hasMatch(ran.stringResult)) {
          throw const FormatException('动态页面脚本执行失败');
        }
        if (runtime.evaluate('__zpPage.leave()').isError) {
          throw const FormatException('页面脚本未能结束');
        }
        drain();
        if (step.external) {
          final success = step.code.isNotEmpty && !ran.isError;
          if (runtime
              .evaluate('__zpPage.loaded(${step.id},$success)')
              .isError) {
            throw const FormatException('无法处理页面脚本加载事件');
          }
          drain();
        }
      }
    }

    execute();
    for (final phase in ['finish', 'complete']) {
      if (runtime.evaluate('__zpPage.$phase()').isError) {
        throw const FormatException('动态页面事件处理失败');
      }
      drain();
      execute();
    }
    if (ruleSetup != null && runtime.evaluate(ruleSetup).isError) {
      throw const FormatException('网页规则初始化失败');
    }
    // A repeating interval shares one task budget across extraction retries.
    var tasks = 0;
    bool tick(int limit) {
      check();
      if (runtime.evaluateJson('__zpPage.advance($limit,${tasks < 128})') !=
          true) {
        return false;
      }
      if (tasks >= 128) throw const FormatException('动态页面定时任务超过限制');
      tasks++;
      drain();
      execute();
      return true;
    }

    void advance(int limit) {
      while (tick(limit)) {}
      check();
    }

    advance(delay);
    if (watchResources) {
      // BackstageWebView loads this script once to start a request. A
      // resource event, not the script's return value, completes the page.
      if (extract.isNotEmpty) {
        final ran = runtime.evaluate('$extract\n;void 0');
        drain();
        execute();
        if (ran.isError) throw const FormatException('章节资源触发脚本执行失败');
      }
      advance(delay + 10000);
      return null;
    }
    if (extract.isEmpty) {
      // For an ordinary webView the browser load event can precede the
      // site's actual book list or text. Pump only existing virtual tasks,
      // stopping at the first usable selection. No real-time polling.
      if (ready != null) {
        while (tasks < 128 && !ready() && tick(10000)) {}
        check();
      }
      return null;
    }
    // Legado polls an expression that initially returns null while the page
    // loads. Advance virtual time only. All retries share the same budgets.
    var at = delay;
    for (var retry = 0; retry <= 31; retry++) {
      final value = runtime.evaluateJson(extract);
      drain();
      execute();
      if (value != null) {
        final text = value is String ? value : jsonEncode(value);
        if (ruleSetup == null && text.trim().isEmpty) break;
        return text;
      }
      if (retry < 31) {
        at += (retry + 1).clamp(1, 5) * 200;
        advance(at);
      }
    }
    throw const FormatException('动态页面提取结果为空');
  } on FormatException {
    rethrow;
  } on Object {
    throw const FormatException('动态页面脚本无法执行');
  } finally {
    FlutterQjsLogger.enabled = logging;
    runtime.dispose();
  }
}
