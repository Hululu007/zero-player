part of 'legado_rules.dart';

extension _FieldScripts on LegadoRules {
  Iterable<Object?> _withScript(
    String rule,
    RegExpMatch marker,
    Object? value,
    bool list,
    int depth,
    bool stringList,
    Object? row,
    bool single,
    bool singleObject,
  ) {
    final selector = rule.substring(0, marker.start).trim();
    Object? selected = value;
    if (selector.isNotEmpty) {
      final results = _evaluate(
        selector,
        value,
        row: row,
        list: list,
        stringList: stringList,
        single: single,
        singleObject: singleObject,
        depth: depth + 1,
      );
      // A formatted template or a regex on the entire source yields a
      // string. Ordinary selectors in getStringList yield a JavaScript array.
      if (stringList &&
          !selector.contains('{{') &&
          !selector.startsWith('##') &&
          !selector.startsWith('@@##')) {
        final budget = LegadoScriptBudget();
        selected = BookChapterPages.checkedNodes(
          results,
        ).map((v) => _scriptText(v, budget)).toList();
      } else if (list) {
        final rows = results.take(listLimit).toList();
        selected = singleObject && rows.length == 1 && rows.first is! dom.Node
            ? rows.first
            : rows;
      } else {
        final budget = LegadoScriptBudget();
        final output = StringBuffer();
        var first = true;
        final values = source.kind != BookKind.text
            ? results.take(5000)
            : single
            ? results.take(1)
            : BookChapterPages.checkedNodes(results);
        for (final item in values) {
          if (!first) {
            budget.chargeJson('\n');
            output.write('\n');
          }
          output.write(_scriptText(item, budget));
          first = false;
        }
        selected = output.toString();
      }
    }
    final end = marker[0]!.startsWith('<')
        ? RegExp(
            r'</js>',
            caseSensitive: false,
          ).firstMatch(rule.substring(marker.end))
        : null;
    if (marker[0]!.startsWith('<') && end == null) {
      throw const FormatException('Legado 脚本块未闭合');
    }
    final block = rule.substring(
      marker.end,
      end == null ? rule.length : marker.end + end.start,
    );
    final cut = source.kind == BookKind.text
        ? legadoScriptReplacement(block)
        : -1;
    final code = cut < 0 ? block : block.substring(0, cut);
    final web = marker[0]!.toLowerCase() == '@webjs:';
    var result = !web && cut >= 0 && code.trim().isEmpty
        ? selected
        : _embeddedScript(
            code,
            row,
            selected,
            depth,
            jsonRows: list && !stringList && _jsonRows(selector, value),
            web: web
                ? (expression, params) => _webRule(
                    expression,
                    row,
                    selected,
                    params,
                    list: list,
                    stringList: stringList,
                  )
                : null,
          );
    if (cut >= 0 && result != null) {
      final parts = splitLegadoRule(block.substring(cut), '##');
      final pattern = _replacementPart(
        parts[1],
        selected,
        row,
        depth,
        pattern: true,
      );
      if (pattern.isNotEmpty) {
        final replacement = parts.length > 2
            ? _replacementPart(parts[2], selected, row, depth)
            : '';
        String apply(Object? item) =>
            _replace(_asText(item), pattern, replacement, parts.length > 3);
        result = (stringList || list) && result is List
            ? result.take(list ? listLimit : _fieldLimit).map(apply).toList()
            : apply(result);
      }
    }
    final rest = end == null ? '' : rule.substring(marker.end + end.end).trim();
    if (rest.isNotEmpty) {
      return _evaluate(
        rest,
        result,
        singleObject: singleObject,
        row: row,
        list: list,
        stringList: stringList,
        single: single,
        depth: depth + 1,
      );
    }
    // getElement(init) keeps a JavaScript array as one value. Search and
    // chapter lists use getElements and still expand it into rows.
    return singleObject ? [result] : _values(result);
  }

  // BackstageWebView sets window.result to the JSON *string* held by
  // WebCacheManager after load. Never interpolate a field into page code.
  Object _webRule(
    String code,
    Object? row,
    Object? selected,
    List<Object?> params, {
    required bool list,
    required bool stringList,
  }) {
    final resources = webRuleResources;
    if (resources == null ||
        !source.hasLegadoWeb ||
        !source.legado!.usesWebJsRules ||
        uri.origin != source.endpoint.origin) {
      throw const FormatException('请在书源管理中确认网页规则');
    }
    // AnalyzeRule.setContent switches to each search/TOC row. Preserve
    // its own DOM, not the first matching element of the original page.
    // JSON values and captures stay text, including literal script tags.
    final page = _page(row)
        ? input
        : row is dom.Node || (row is List && row.firstOrNull is dom.Element)
        ? _rawText(row)
        : htmlEscape.convert(_rawText(row));
    if (code.trim().isEmpty || page.length > 2 * 1024 * 1024) {
      throw const FormatException('网页规则为空或页面超过限制');
    }
    Object? capture(Object? value) => value is RegExpMatch
        ? [for (var i = 0; i <= value.groupCount; i++) value[i] ?? '']
        : value;
    final budget = LegadoScriptBudget();
    final data = budget.convert(
      _page(selected)
          ? input
          : selected is List
          ? selected.map(capture).toList()
          : capture(selected),
    );
    budget.chargeJson(params);
    final String raw;
    try {
      raw = renderLegadoPage(
        uri,
        page,
        LegadoWebOptions(code, 0),
        resources,
        replay: replay,
        rule: (result: jsonEncode(data), fields: params),
      );
    } on LegadoNeedsDocument catch (pending) {
      throw LegadoNeedsDocument(pending.address, 'webRuleResource');
    }
    budget.chargeJson(raw);
    if (!list && !stringList) return raw;
    // Accept both an expression returning an array and JSON.stringify.
    final text = raw.trimLeft();
    if (text.startsWith('[') || (list && text.startsWith('{'))) {
      try {
        final decoded = jsonDecode(raw);
        if (list && decoded is Map) return decoded;
        if (decoded is List) {
          if (list) return decoded;
          if (decoded.every((v) => v is String || v is num || v is bool)) {
            return decoded.map((v) => v.toString()).toList();
          }
        }
      } on FormatException {
        // A scalar result can legitimately begin with a bracket.
      }
    }
    return stringList ? const LineSplitter().convert(raw) : const [];
  }
}
