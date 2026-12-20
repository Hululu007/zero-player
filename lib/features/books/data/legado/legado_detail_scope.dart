import 'dart:convert';

import '../../domain/legado_source.dart';
import 'legado_rule_tokens.dart';
import 'legado_script.dart' show legadoScopeLimit;
import 'legado_script_budget.dart';

/// The same detail document, resumed once at BookInfo.tocUrl. Unlike a Book
/// this object is never serialized, stored in a script cache or sent to disk.
final class LegadoDetailScope {
  const LegadoDetailScope._(
    this._select,
    this._value,
    this._temporary,
    this.bytes,
  );

  static const pageLimit = 2 * 1024 * 1024;
  final bool _select;
  final Object? _value;
  final Map<String, String> _temporary;
  final int bytes;

  static LegadoDetailScope? capture(
    Map<String, String> rules,
    Object? root,
    Object? row,
    Map<String, String> variables,
    Map<String, String> saved,
  ) {
    if (variables.length > 64) return null;
    final init = rules['infoInit'] ?? '';
    final select = (rules['toc'] ?? '').isNotEmpty && init.isNotEmpty;
    final dynamicInit =
        select &&
        (legadoFieldMarker.hasMatch(init) ||
            legadoPut.hasMatch(init) ||
            init.contains('{{') ||
            init.toLowerCase().contains('@get:'));
    // Re-select static DOM/JSON scopes from the original document. Keep
    // script results as typed values so arrays and strings stay distinct.
    final value = dynamicInit && !identical(root, row) ? row : null;
    final temporary = <String, String>{};
    for (final entry in variables.entries) {
      if (saved.containsKey(entry.key)) continue;
      // Only the per-value length limit can justify a temporary binding.
      // Never retain a name or value rejected by the normal privacy filter.
      if (entry.value.length <= 4096 ||
          entry.value.contains('\x00') ||
          !legadoVariables({entry.key: ''}).containsKey(entry.key)) {
        return null;
      }
      temporary[entry.key] = entry.value;
    }
    final budget = LegadoScriptBudget(legadoScopeLimit);
    try {
      if (value != null) budget.chargeJson(value);
      if (temporary.isNotEmpty) budget.chargeJson(temporary);
    } on FormatException {
      return null;
    } on JsonUnsupportedObjectError {
      // DOM nodes and regex matches belong to their original evaluator.
      return null;
    }
    return LegadoDetailScope._(
      select && !dynamicInit,
      value,
      temporary,
      legadoScopeLimit - budget.remaining,
    );
  }

  Object? resume(
    Object? root,
    Map<String, String> variables,
    Object? Function() select,
  ) {
    variables.addAll(_temporary);
    return _select ? select() : _value ?? root;
  }
}
