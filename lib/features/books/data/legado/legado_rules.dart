import 'dart:convert';

import 'package:html/dom.dart' as dom;
import 'package:json_path/json_path.dart';
import 'package:xpath_selector_html_parser/xpath_selector_html_parser.dart';

import '../../domain/book.dart';
import '../book_chapter_pages.dart';
import '../book_html.dart';
import 'legado_css.dart';
import 'legado_request.dart';
import 'legado_rule_tokens.dart';
import 'legado_script.dart';
import 'legado_script_budget.dart';

final class LegadoRules {
  LegadoRules(
    this.source,
    this.uri,
    this.input, {
    this.key = '',
    this.page = 1,
    this.book,
    this.chapter,
    this.documents = const {},
    this.listLimit = 5000,
    this.chapterContent = false,
  });

  final BookSource source;
  final Uri uri;
  final String input, key;
  final int page;
  final Book? book;
  final BookChapter? chapter;
  final Map<String, String> documents;
  final int listLimit;
  final bool chapterContent;
  int get _fieldLimit => chapterContent ? BookChapterPages.maxNodes + 1 : 5000;

  List<String> chapterLinks(String rule, Object? value) {
    final selected = _evaluate(rule, value, list: false, stringList: true);
    return BookChapterPages.checkedLinks(selected.map(_asText));
  }

  late final Object? root = _parse(input, keepNavigation: !chapterContent);
  final _variables = <String, String>{};
  static final _put = RegExp(r'@put:(\{[^{}]+\})', caseSensitive: false);
  static final _get = RegExp(r'@get:\{([^{}]+)\}', caseSensitive: false);
  static final _capture = RegExp(r'\$(\d{1,2})');

  // Variables belong to a single row. Page-level bindings remain visible
  // but a missing field must not inherit the previous book's value.
  Iterable<Object?> rows(List<Object?> items) sync* {
    final initial = Map.of(_variables);
    for (final item in items) {
      _variables
        ..clear()
        ..addAll(initial);
      yield item;
    }
    _variables
      ..clear()
      ..addAll(initial);
  }

  List<Object?> elements(String rule, Object? value) {
    return _evaluate(
      rule,
      value,
      list: true,
    ).where((item) => item != null).take(listLimit).toList();
  }

  List<Object?> rawValues(String rule, Object? value) => _evaluate(
    rule,
    value,
    list: false,
  ).where((item) => item != null).take(5000).toList();

  String field(
    String rule,
    Object? value, {
    bool long = false,
    bool single = false,
  }) {
    final selected = _evaluate(rule, value, list: false);
    final items = (long ? BookChapterPages.checkedNodes(selected) : selected)
        .map((item) => _asText(item, long: long))
        .where((item) => item.isNotEmpty);
    if (single) return items.firstOrNull ?? '';
    if (long) {
      final pages = BookChapterPages();
      for (final item in items) {
        pages.append(item);
      }
      return pages.text;
    }
    final buffer = StringBuffer();
    for (final item in items.take(4000)) {
      if (buffer.isNotEmpty) buffer.write('\n');
      final space = 4096 - buffer.length;
      if (space <= 0) break;
      buffer.write(item.length > space ? item.substring(0, space) : item);
    }
    return buffer.toString();
  }

  Object? script(String code, Object? value) {
    final literal = code.trim();
    if (source.legado!.library.isEmpty &&
        literal.length >= 2 &&
        ((literal.startsWith("'") && literal.endsWith("'")) ||
            (literal.startsWith('"') && literal.endsWith('"'))) &&
        !literal.substring(1, literal.length - 1).contains(literal[0]) &&
        !literal.contains(r'\')) {
      return literal.substring(1, literal.length - 1);
    }
    final budget = LegadoScriptBudget();
    return runLegadoScript(
      code,
      library: source.legado!.library,
      context: {
        'result': budget.convert(
          identical(value, root) && value is dom.Document ? input : value,
        ),
        '__zpBindings': Map.of(_variables),
        'src': input,
        'baseUrl': uri.toString(),
        'key': key,
        'page': page,
        'source': {
          'bookSourceUrl': source.endpoint.toString(),
          'sourceUrl': source.endpoint.toString(),
          'bookSourceName': source.name,
          'bookSourceGroup': source.group,
          'bookSourceComment': source.legado!.comment,
        },
        'book': {
          'origin': source.endpoint.origin,
          'name': book?.title ?? '',
          'author': book?.author ?? '',
          'bookUrl': book?.uri.toString() ?? '',
        },
        'chapter': {
          'title': chapter?.title ?? '',
          'url': chapter?.uri.toString() ?? '',
        },
      },
      bindings: _variables,
      documents: documents,
      select: (method, rule, input) =>
          _scriptSelect(method, rule, input, budget),
    );
  }

  Object? _scriptSelect(
    String method,
    String rule,
    Object? value,
    LegadoScriptBudget budget,
  ) {
    if (rule.length > 1024 ||
        legadoScriptMarker.hasMatch(rule) ||
        rule.contains('{{') ||
        rule.contains('##')) {
      throw const FormatException('脚本只可调用声明式选择器');
    }
    final target = value is String ? _parse(value) : value;
    return switch (method) {
      'string' => budget.convert(field(rule, target)),
      'list' => [
        for (final item in _evaluate(rule, target, list: false).take(200))
          _scriptText(item, budget),
      ],
      _ => [
        for (final item in elements(rule, target).take(200))
          budget.convert(item),
      ],
    };
  }

  Iterable<Object?> _evaluate(
    String rule,
    Object? value, {
    required bool list,
    int depth = 0,
    bool stringList = false,
  }) {
    var text = rule.trim();
    if (text.isEmpty) return const [];
    if (depth > 8) throw const FormatException('Legado 规则层数超过限制');
    final marker = legadoScriptMarker.firstMatch(text);
    if (marker != null) {
      return _withScript(text, marker, value, list, depth, stringList);
    }
    if (_put.hasMatch(text)) {
      text = text.replaceAllMapped(_put, (match) {
        final bindings = decodeLegadoJson(match[1]!);
        if (bindings is! Map || bindings.length > 32) {
          throw const FormatException('Legado 变量定义无效');
        }
        for (final entry in bindings.entries) {
          final name = entry.key as String;
          if (name.length > 128 ||
              entry.value is! String ||
              _variables.length >= 64) {
            throw const FormatException('Legado 变量数量或长度超过限制');
          }
          final values = _evaluate(
            entry.value,
            value,
            list: false,
            depth: depth + 1,
          );
          final item = _asText(values.firstOrNull);
          if (item.length > 4096) throw const FormatException('Legado 变量过长');
          _variables[name] = item;
        }
        return '';
      }).trim();
    }
    final parts = splitLegadoRule(text, '##');
    final expression = parts.first;
    final selected = _select(expression, value, list: list, depth: depth);
    if (parts.length == 1 || parts[1].isEmpty) return selected;
    return selected
        .take(list ? listLimit : _fieldLimit)
        .map(
          (item) => _replace(
            _asText(item),
            parts[1],
            parts.length > 2 ? parts[2] : '',
            parts.length > 3,
          ),
        );
  }

  Iterable<Object?> _withScript(
    String rule,
    RegExpMatch marker,
    Object? value,
    bool list,
    int depth,
    bool stringList,
  ) {
    final selector = rule.substring(0, marker.start).trim();
    Object? selected = value;
    if (selector.isNotEmpty) {
      final results = _evaluate(selector, value, list: list, depth: depth + 1);
      if (stringList) {
        final budget = LegadoScriptBudget();
        selected = BookChapterPages.checkedNodes(
          results,
        ).map((v) => _scriptText(v, budget)).toList();
      } else if (list) {
        selected = results.take(listLimit).toList();
      } else {
        final budget = LegadoScriptBudget();
        final output = StringBuffer();
        var first = true;
        for (final item in results.take(5000)) {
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
    final code = rule.substring(
      marker.end,
      end == null ? rule.length : marker.end + end.start,
    );
    final result = script(code, selected);
    final rest = end == null ? '' : rule.substring(marker.end + end.end).trim();
    if (rest.isNotEmpty) {
      return _evaluate(rest, result, list: list, depth: depth + 1);
    }
    return _values(result);
  }

  Iterable<Object?> _select(
    String rule,
    Object? value, {
    required bool list,
    required int depth,
  }) {
    if (rule.isEmpty) return _values(value);
    for (final operator
        in rule.startsWith(':') ? const <String>[] : const ['||', '&&', '%%']) {
      final parts = splitLegadoRule(rule, operator);
      if (parts.length <= 1) continue;
      if (parts.length > 32) throw const FormatException('Legado 组合规则过多');
      return _combined(parts, operator, value, list, depth);
    }
    if (rule.startsWith(':')) {
      final sourceText = identical(value, root)
          ? input
          : value is dom.Element
          ? value.outerHtml
          : _asText(value);
      final patterns = splitLegadoRule(rule.substring(1), '&&');
      if (patterns.length > 8) throw const FormatException('正则规则层数超过限制');
      var inputText = sourceText;
      for (final pattern in patterns.take(patterns.length - 1)) {
        inputText = _regex(pattern)
            .allMatches(inputText)
            .take(listLimit)
            .map((match) => match[0]!)
            .join();
      }
      final matches = _regex(
        patterns.last,
      ).allMatches(inputText).take(list ? listLimit : _fieldLimit);
      return list ? matches : matches.map((match) => match[0]);
    }
    if (value is RegExpMatch && _capture.hasMatch(rule)) {
      return [
        rule.replaceAllMapped(_capture, (match) {
          final index = int.parse(match[1]!);
          return index <= value.groupCount ? value[index] ?? '' : '';
        }),
      ];
    }
    if (_get.hasMatch(rule)) {
      final template = _template(rule, value, depth);
      return [template.replaceAllMapped(_get, (m) => _variables[m[1]] ?? '')];
    }
    if (rule.contains('{{') || rule.contains(r'{$')) {
      return [_template(rule, value, depth)];
    }
    final lower = rule.toLowerCase();
    if (lower.startsWith('https://') || lower.startsWith('http://')) {
      return [rule];
    }
    if (lower.startsWith('@json:') ||
        value is Map ||
        value is List ||
        rule.startsWith(r'$.') ||
        rule.startsWith(r'$[')) {
      return _json(rule, value, list ? listLimit : _fieldLimit);
    }
    if (lower.startsWith('@xpath:') ||
        rule.startsWith('/') ||
        rule.startsWith('./')) {
      final xpath = rule.replaceFirst(
        RegExp(r'^@xpath:', caseSensitive: false),
        '',
      );
      if (lower.startsWith('@xpath:') ||
          rule.startsWith('//') ||
          rule.startsWith('.//') ||
          rule.startsWith('/html/') ||
          rule.startsWith('./')) {
        return _xpath(xpath, value);
      }
      return [rule];
    }
    final node = value is dom.Node ? value : parseBookHtml(_asText(value));
    final selector = rule.replaceFirst(
      RegExp(r'^(?:@css:|@@)', caseSensitive: false),
      '',
    );
    return selectLegadoCss(
      node,
      selector,
      list: list,
      limit: list ? listLimit : _fieldLimit,
    );
  }

  Iterable<Object?> _combined(
    List<String> parts,
    String operator,
    Object? value,
    bool list,
    int depth,
  ) sync* {
    final groups = <List<Object?>>[];
    for (final part in parts) {
      final results = _evaluate(part, value, list: list, depth: depth + 1)
          .where(
            (item) =>
                item != null && (item is! String || item.trim().isNotEmpty),
          )
          .take(list ? listLimit : _fieldLimit)
          .toList();
      if (results.isEmpty) continue;
      if (operator == '||') {
        yield* results;
        return;
      }
      groups.add(results);
    }
    if (operator == '%%') {
      for (var i = 0; groups.any((group) => i < group.length); i++) {
        for (final group in groups) {
          if (i < group.length) yield group[i];
        }
      }
    } else {
      yield* groups.expand((group) => group);
    }
  }

  String _template(
    String rule,
    Object? value,
    int depth,
  ) => rule.replaceAllMapped(
    RegExp(r'\{\{(.*?)\}\}|\{(\$[^{}]+)\}', dotAll: true),
    (match) {
      final field = (match[1] ?? match[2]!).trim();
      if (field == 'baseUrl') return uri.toString();
      if (field == 'key') return key;
      if (field == 'page') return '$page';
      if (field == 'book.name') return book?.title ?? '';
      if (field == 'book.author') return book?.author ?? '';
      if (field == 'book.bookUrl') return book?.uri.toString() ?? '';
      if (field == 'chapter.title') return chapter?.title ?? '';
      if (field == 'chapter.url') return chapter?.uri.toString() ?? '';
      if (field == 'source.bookSourceUrl' || field == 'book.origin') {
        return source.endpoint.origin;
      }
      if (RegExp(
        r'^(?:java\.|book\.|chapter\.|source\.|baseUrl\.|result\b|encodeURIComponent\()',
      ).hasMatch(field)) {
        return _asText(script(field, value));
      }
      final results = _evaluate(field, value, list: false, depth: depth + 1);
      return results.map((item) => _asText(item)).firstOrNull ?? '';
    },
  );
}

Object? _parse(String input, {bool keepNavigation = false}) {
  final value = input.trimLeft();
  if (value.startsWith('{') || value.startsWith('[')) {
    try {
      return jsonDecode(value);
    } on FormatException {
      // HTML responses sometimes begin with a literal bracket.
    }
  }
  return parseBookHtml(input, keepNavigation: keepNavigation);
}

Iterable<Object?> _json(String rule, Object? value, int limit) {
  var path = rule
      .replaceFirst(RegExp(r'^@json:', caseSensitive: false), '')
      .trim();
  if (!path.startsWith(r'$')) {
    path = path.startsWith('[') ? '\$$path' : '\$.$path';
  }
  path = path.replaceAll('.[', '[');
  final target = value is String ? _parse(value) : value;
  if (target is dom.Node) return const [];
  return JsonPath(
    path,
  ).read(target).take(limit).expand((match) => _values(match.value));
}

Iterable<Object?> _xpath(String rule, Object? value) {
  final node = value is dom.Node ? value : parseBookHtml(_asText(value));
  final root = node is dom.Document ? node.documentElement : node;
  if (root == null) return const [];
  final result = HtmlXPath.node(
    root,
  ).query(rule.startsWith('.//') ? rule.substring(1) : rule);
  if (result.attrs.any((attribute) => attribute != null)) return result.attrs;
  return result.nodes.map((node) => node.node);
}

Iterable<Object?> _values(Object? value) => value is List ? value : [value];

String _scriptText(Object? value, LegadoScriptBudget budget) {
  if (value is dom.Node) {
    budget.checkNode(value);
  } else if (value is Map || value is List) {
    budget.chargeJson(value);
  }
  final text = _asText(value);
  budget.chargeJson(text);
  return text;
}

String _asText(Object? value, {bool long = false}) {
  if (value == null) return '';
  if (value is RegExpMatch) return value[0] ?? '';
  if (value is dom.Node) {
    return long ? plainBookText(value) : (value.text ?? '').trim();
  }
  final text = value is String ? value : '$value';
  if (!long) return text.trim();
  return RegExp(r'<[/!]?[A-Za-z]').hasMatch(text)
      ? plainBookText(parseBookHtml(text))
      : plainBookText(dom.Text(text));
}

String cleanLegadoContent(String input, String rule) {
  if (rule.isEmpty) return input;
  final segments = splitLegadoRule(
    rule,
    '##',
  ).where((part) => part.isNotEmpty).toList();
  if (segments.isEmpty) return input;
  return plainBookText(
    dom.Text(
      _replace(
        input,
        segments[0],
        segments.length > 1 ? segments[1] : '',
        false,
      ),
    ),
  );
}

RegExp _regex(String expression) {
  final flags = RegExp(r'^\(\?([ims]+)\)').firstMatch(expression);
  final enabled = flags?[1] ?? '';
  return RegExp(
    flags == null ? expression : expression.substring(flags.end),
    caseSensitive: !enabled.contains('i'),
    multiLine: enabled.contains('m'),
    dotAll: enabled.contains('s'),
  );
}

String _replace(
  String text,
  String expression,
  String substitution,
  bool first,
) {
  final pattern = _regex(expression);
  String replacement(Match match) =>
      substitution.replaceAllMapped(RegExp(r'\$(\d{1,2})'), (group) {
        final index = int.parse(group[1]!);
        return index <= match.groupCount ? match[index] ?? '' : '';
      });
  if (first) {
    final match = pattern.firstMatch(text);
    return match == null ? '' : replacement(match);
  }
  final output = StringBuffer();
  var start = 0;
  for (final match in pattern.allMatches(text)) {
    output.write(text.substring(start, match.start));
    output.write(replacement(match));
    if (output.length > BookChapterPages.maxLength) {
      throw const FormatException('Legado 替换结果超过大小限制');
    }
    start = match.end;
  }
  output.write(text.substring(start));
  if (output.length > BookChapterPages.maxLength) {
    throw const FormatException('Legado 替换结果超过大小限制');
  }
  return output.toString();
}
