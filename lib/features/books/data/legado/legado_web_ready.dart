import 'package:html/dom.dart' as dom;

import 'legado_css.dart';
import 'legado_jsoup_text.dart';
import 'legado_rule_tokens.dart';

/// A hint about the fields the next parser needs. Probes must be read-only:
/// no JS, variable assignment, additional requests or replacement expressions.
enum LegadoWebTarget { search, explore, details, catalog, chapter }

final _loading = RegExp(
  r'^(?:(?:章节|本章|正文|页面|文章)?(?:内容)?(?:正在加载中?|加载中|載入中|加載中|正在載入|正在加載)(?:[，,。.·…\s]*请稍[候等])?|loading)[。.·…!\s！]*$',
  caseSensitive: false,
);

bool legadoLoadingMessage(String value) =>
    value.length <= 80 && _loading.hasMatch(value.trim());

String? _selector(String? raw) {
  if (raw == null || raw.isEmpty || raw.length > 1024) return null;
  final rule = splitLegadoRule(raw, '##').first.trim().replaceFirst(
    RegExp(r'^(?:@css:|@@)', caseSensitive: false),
    '',
  );
  if (rule.isEmpty ||
      rule.startsWith('/') ||
      rule.startsWith(':') ||
      rule.startsWith('@') ||
      rule.startsWith(r'$') ||
      rule.contains('{{') ||
      const ['||', '&&', '%%'].any(
        (op) => rule.contains(op) && splitLegadoRule(rule, op).length > 1,
      ) ||
      legadoFieldMarker.hasMatch(rule) ||
      legadoPut.hasMatch(rule)) {
    return null;
  }
  // A present but empty container is not a loaded chapter. Check its
  // visible text without serializing or counting the script inside it.
  return rule.replaceFirst(
    RegExp(r'@(html|all)$', caseSensitive: false),
    '@text',
  );
}

bool _filled(dom.Node node, String selector, {bool link = false}) {
  for (final value in selectLegadoCss(
    node,
    selector,
    list: false,
    groupFields: false,
    limit: 64,
  )) {
    final text =
        (value is dom.Node ? legadoElementText(value) : value.toString())
            .trim();
    if (text.isEmpty || legadoLoadingMessage(text)) continue;
    if (link &&
        (text.startsWith('#') ||
            text.toLowerCase().startsWith('javascript:'))) {
      continue;
    }
    return true;
  }
  return false;
}

/// Use the same indexed Jsoup selectors as the real parser. Skip the hint
/// when the rule is not a simple selector. The full rule still runs once.
bool Function()? legadoWebReady(
  LegadoWebTarget? target,
  Map<String, String> rules,
  dom.Document doc,
) {
  if (target == null) return null;
  switch (target) {
    case LegadoWebTarget.search:
    case LegadoWebTarget.explore:
      final prefix =
          target == LegadoWebTarget.explore &&
              (rules['exploreList'] ?? '').isNotEmpty
          ? 'explore'
          : 'search';
      return _rows(
        doc,
        rules['${prefix}List'],
        rules['${prefix}Title'],
        rules['${prefix}Link'],
      );
    case LegadoWebTarget.details:
      if ((rules['infoInit'] ?? '').isNotEmpty) return null;
      final address = _selector(rules['toc']);
      if (address != null) {
        return _guarded(() => _filled(doc, address, link: true));
      }
      if ((rules['toc'] ?? '').isNotEmpty) return null;
      continue catalog;
    catalog:
    case LegadoWebTarget.catalog:
      return _rows(
        doc,
        rules['chapters'],
        rules['chapterTitle'],
        rules['chapterUrl'],
      );
    case LegadoWebTarget.chapter:
      return _chapter(doc, rules['content']);
  }
}

// Some chapter rules select a block, then clean its HTML in a script.
// Stop at the first script marker. Neither the script nor its arguments
// are part of a selector, even when they contain || or ##.
bool Function()? _chapter(dom.Document doc, String? rule) {
  if (rule == null || rule.isEmpty) return null;
  final end = legadoFieldMarker.firstMatch(rule)?.start ?? rule.length;
  if (end == 0 || end > 4096) return null;
  final base = splitLegadoRule(rule.substring(0, end), '##').first;
  final alternatives = splitLegadoRule(base, '||');
  if (alternatives.length > 12) return null;
  final fields = <String>[];
  for (final item in alternatives) {
    final field = _selector(item);
    if (field == null) return null;
    fields.add(field);
  }
  return _guarded(() => fields.any((field) => _filled(doc, field)));
}

bool Function()? _rows(
  dom.Document doc,
  String? rows,
  String? title,
  String? link,
) {
  final list = _selector(rows?.replaceFirst(RegExp(r'^[+-]'), ''));
  final name = _selector(title);
  final url = _selector(link);
  if (list == null || (name == null && url == null)) return null;
  return _guarded(() {
    for (final row in selectLegadoCss(
      doc,
      list,
      list: true,
      limit: 64,
    ).whereType<dom.Node>()) {
      if ((name == null || _filled(row, name)) &&
          (url == null || _filled(row, url, link: true))) {
        return true;
      }
    }
    return false;
  });
}

bool Function() _guarded(bool Function() probe) => () {
  try {
    return probe();
  } on FormatException {
    return true;
  }
};
