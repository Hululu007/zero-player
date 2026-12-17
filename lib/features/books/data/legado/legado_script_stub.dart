Future<String> legadoHanTable(bool traditional) async => '';

({Object? value, List<Object?> bindings, bool failed}) evaluateLegadoScript(
  String setup,
  String script,
  String Function(Object?) handle, {
  String? bridge,
}) => throw const FormatException('Legado 脚本需要应用的 QuickJS 运行时');

String? evaluateLegadoPage(
  String setup,
  List<({int id, String code})> scripts,
  String extract,
  int delay,
  String Function(Object?) handle,
  bool Function() failed,
) => throw const FormatException('动态页面需要应用中的 QuickJS 引擎');
