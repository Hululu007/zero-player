Future<String> legadoHanTable() async => '';

({Object? value, List<Object?> bindings, bool failed}) evaluateLegadoScript(
  String setup,
  String script,
  String Function(Object?) handle,
) => throw const FormatException('Legado 脚本需要应用的 QuickJS 运行时');
