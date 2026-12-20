import 'dart:convert';

import 'package:html/dom.dart' as dom;

import '../../domain/book.dart';
import '../../domain/legado_source.dart';
import '../../domain/legado_web_options.dart';
import '../book_chapter_pages.dart';
import '../book_html.dart';
import 'legado_content_batch.dart';
import 'legado_cache.dart';
import 'legado_css.dart';
import 'legado_detail_scope.dart';
import 'legado_html.dart';
import 'legado_markup.dart';
import 'legado_request.dart';
import 'legado_replacement_pattern.dart';
import 'legado_fonts.dart';
import 'legado_json.dart';
import 'legado_regex.dart';
import 'legado_rule_tokens.dart';
import 'legado_script.dart';
import 'legado_replay.dart';
import 'legado_script_budget.dart';
import 'legado_script_codec.dart';
import 'legado_script_dom.dart';
import 'legado_script_pattern.dart';
import 'legado_script_fields.dart';
import 'legado_script_text.dart';
import 'legado_web_page.dart';
import 'legado_xpath.dart';
import 'legado_zip.dart';

part 'legado_field_scripts.dart';

final class LegadoRules {
  LegadoRules(
    this.source,
    this.uri,
    this.input, {
    this.key = '',
    this.page = 1,
    this.book,
    this.chapter,
    this.tocUri,
    this.nextUri,
    this.documents = const {},
    this.webRuleResources,
    this.listLimit = 5000,
    this.chapterContent = false,
    this.han,
    this.cache,
    this.zip,
    this.fonts,
    LegadoScriptCodec? codec,
    LegadoReplay? replay,
    Map<String, String> variables = const {},
    Map<String, String>? catalogVariables,
  }) : replay = replay ?? LegadoReplay(),
       _codec = codec ?? LegadoScriptCodec() {
    if (source.kind == BookKind.text) {
      final active = chapter;
      if (active == null) {
        _variables.addAll({...?book?.variables, ...variables});
      } else {
        _bookScope = {
          ...?book?.variables,
          ...(catalogVariables ?? active.catalogVariables),
        };
        _variables.addAll({...active.chapterVariables, ...variables});
      }
    }
  }

  Map<String, String> snapshot({bool delta = false}) =>
      source.kind != BookKind.text
      ? const {}
      : legadoVariables(
          delta && _bookScope == null
              ? (Map.of(_variables)
                  ..removeWhere((key, value) => book?.variables[key] == value))
              : _variables,
        );

  Map<String, String>? _previousScope;
  Map<String, String> _previousSnapshot = const {};

  Map<String, String> catalogSnapshot() {
    final parent = _bookScope;
    if (parent == null || parent.isEmpty) return const {};
    // Share the filtered immutable map until a book value really changes.
    final previous = _previousScope;
    if (previous != null &&
        previous.length == parent.length &&
        parent.entries.every((entry) => previous[entry.key] == entry.value)) {
      return _previousSnapshot;
    }
    final snapshot = legadoVariables({
      for (final entry in parent.entries)
        if (book?.variables[entry.key] != entry.value) entry.key: entry.value,
    });
    _previousScope = Map.of(parent);
    return _previousSnapshot = snapshot;
  }

  final LegadoReplay replay;
  final LegadoScriptCodec _codec;
  final _replace = _FieldReplacement();
  late final _markup = source.kind == BookKind.text ? LegadoMarkup() : null;
  final LegadoZip? zip;
  final LegadoFonts? fonts;
  final BookSource source;
  final Uri uri;
  final String input, key;
  final int page;
  final Book? book;
  final BookChapter? chapter;
  final Uri? tocUri, nextUri;

  // Parsed fields are visible to later rules on this row only. Keep them
  // separate from persisted @put variables and the incoming book.
  late final bookFields = <String, String>{
    'origin': source.endpoint.origin,
    'name': book?.title ?? '',
    'author': book?.author ?? '',
    'bookUrl': documents['\x00located'] ?? book?.uri.toString() ?? '',
    'tocUrl': (tocUri ?? book?.uri)?.toString() ?? '',
    'kind': book?.legadoKind ?? '',
    'intro': book?.description ?? '',
    'coverUrl': book?.cover ?? '',
    'wordCount': source.kind == BookKind.text
        ? legadoWordCount(book?.wordCount ?? '')
        : book?.wordCount ?? '',
    'latestChapterTitle': book?.latestChapter ?? '',
  };
  late final chapterFields = <String, Object>{
    'title': chapter?.title ?? '',
    'url': chapter?.uri.toString() ?? '',
    'index': chapter?.index ?? 0,
    'isVip': chapter?.isVip ?? false,
    'isVolume': false,
    'isPay': chapter?.isPaid ?? false,
    'tag': chapter?.updatedLabel ?? '',
  };
  String get _title => chapterFields['title'] as String;

  String _getVariable(String name) => switch (name) {
    'bookName' when bookFields['name']!.isNotEmpty => bookFields['name']!,
    'title' when _title.isNotEmpty => _title,
    _ =>
      _variables[name]?.isNotEmpty == true
          ? _variables[name]!
          : _bookScope?[name] ?? '',
  };

  final Map<String, String> documents;
  final Map<String, String>? webRuleResources;
  String? sourceUpdate;
  final int listLimit;
  final bool chapterContent;
  final LegadoHanText? han;
  final LegadoCacheFrame? cache;
  // Keep the first excess node so paged chapters and catalogs can fail
  // explicitly instead of publishing a truncated index.
  int get _fieldLimit => chapterContent || listLimit > BookChapterPages.maxNodes
      ? BookChapterPages.maxNodes + 1
      : BookChapterPages.maxNodes;

  // Legado getStringList keeps the list as the input to a following
  // script, even when only one anchor was selected.
  Iterable<String> fileLinks(String rule, Object? row) sync* {
    final values = _evaluate(rule, row, list: false, stringList: true);
    var remaining = 64 * 1024;
    for (final item in values.take(256)) {
      final value = item is dom.Element
          ? item.attributes['href'] ?? ''
          : _asText(item);
      remaining -= value.length;
      if (remaining < 0) throw const FormatException('下载地址列表过长');
      for (final part in const LineSplitter().convert(value)) {
        final address = part.trim();
        if (address.isNotEmpty) yield address;
      }
    }
  }

  // Legado evaluates nextTocUrl with getStringList. A following script
  // receives the selected attributes as an array, even for one match.
  List<String> catalogLinks(String rule, Object? value) {
    final selected = _evaluate(rule, value, list: false, stringList: true);
    final links = <String>{};
    var nodes = 0;
    for (final item in selected) {
      if (++nodes > BookChapterPages.maxNodes) {
        throw const FormatException('目录分页节点过多，未完整加载');
      }
      if (item is! String) continue;
      for (final line in const LineSplitter().convert(item)) {
        final link = line.trim();
        if (link.isNotEmpty &&
            links.add(link) &&
            links.length > bookChapterPageLimit) {
          throw const FormatException('目录分页超过安全上限，未完整加载');
        }
      }
    }
    return links.toList();
  }

  List<String> chapterLinks(String rule, Object? value) {
    final selected = _evaluate(rule, value, list: false, stringList: true);
    return BookChapterPages.checkedLinks(selected.map(_asText));
  }

  // Navigation may need a second copy of the page, with chapter links
  // filtered from "next page" buttons. It shares the original response.
  dom.Document? _navigation;
  LegadoPageLinks? _pageLinks;
  dom.Document navigation({required bool chapterPage, String pageRule = ''}) {
    if (source.kind == BookKind.text && source.format == BookFormat.html) {
      _pageLinks = LegadoPageLinks.forRule(
        pageRule,
        uri,
        chapterPage: chapterPage,
      );
    }
    return _navigation ??=
        _markup?.parse(
          input,
          keepNavigation: true,
          chapterLinks: chapterPage,
        ) ??
        (chapterPage
            ? chapterNavigation(input)
            : parseBookHtml(input, keepNavigation: true));
  }

  bool _page(Object? value) =>
      identical(value, root) ||
      (_navigation != null && identical(value, _navigation));

  late final Object? root = zip != null && input.startsWith('504b0304')
      ? input
      : _parse(input, keepNavigation: !chapterContent, markup: _markup);
  final _paths = LegadoJsonPaths();
  Iterable<Object?> _json(String rule, Object? value, {required bool list}) {
    final limit = list ? listLimit : _fieldLimit;
    final target = value is String ? _parse(value) : value;
    if (target is dom.Node) return const [];
    if (source.kind == BookKind.text) {
      return _paths.readText(rule, target, limit, rows: list);
    }
    return _paths.read(rule, target, limit);
  }

  // The current scope is normally a book. TOC rows and content scripts
  // get a local scope with a fallback to the book, including catalog writes.
  var _variables = <String, String>{};
  Map<String, String>? _bookScope;
  static final _get = RegExp(r'@get:\{([^{}]+)\}', caseSensitive: false);
  static final _capture = RegExp(r'\$(\d{1,2})');

  // Variables belong to a single row. Page-level bindings remain visible
  // but a missing field must not inherit the previous book's value.
  Iterable<Object?> rows(
    List<Object?> items, {
    bool chapterRows = false,
  }) sync* {
    final parent = _bookScope;
    final shared = _variables;
    final scoped = chapterRows && source.kind == BookKind.text;
    if (scoped) {
      _bookScope = shared;
      _variables = {};
    }
    final initial = Map.of(_variables);
    final initialBook = Map.of(bookFields);
    final initialChapter = Map.of(chapterFields);
    void reset() {
      _variables
        ..clear()
        ..addAll(initial);
      bookFields
        ..clear()
        ..addAll(initialBook);
      chapterFields
        ..clear()
        ..addAll(initialChapter);
    }

    try {
      for (final item in items) {
        reset();
        yield item;
      }
    } finally {
      reset();
      _variables = shared;
      _bookScope = parent;
    }
  }

  // AnalyzeRule.getElement keeps selected elements together for bookInfo.init
  // and setContent. Field selectors then use their combined document order.
  final _groups = Expando<dom.Document>();
  final _markupGroups = Expando<dom.Document>();

  Object? _selectorTarget(Object? value, {bool data = false}) {
    if (source.kind != BookKind.text ||
        value is! List ||
        value.isEmpty ||
        value.first is! dom.Element ||
        !value.every((node) => node is dom.Element)) {
      return value;
    }
    if (value.length == 1) return value.first;
    final groups = data ? _markupGroups : _groups;
    final cached = groups[value];
    if (cached != null) return cached;
    final budget = LegadoScriptBudget();
    final html = StringBuffer();
    for (final node in BookChapterPages.checkedNodes(value)) {
      html.writeln(
        budget.convert(data ? _markup!.scope(node as dom.Element) : node),
      );
    }
    return groups[value] = parseBookHtml(
      html.toString(),
      keepNavigation: true,
      keepDataNodes: data,
    );
  }

  bool _jsonRows(String selector, Object? value) {
    if (source.kind != BookKind.text ||
        selector.isEmpty ||
        selector.startsWith(':') ||
        selector.startsWith('##') ||
        selector.startsWith('@@##')) {
      return false;
    }
    if (value is Map) return true;
    if (value is List) return value.firstOrNull is! dom.Node;
    return value is String && RegExp(r'^\s*[\[{]').hasMatch(value);
  }

  bool _objectPath(String selector, Object? target) =>
      (target is Map || target is List) &&
      !selector.startsWith(':') &&
      !selector.contains('##') &&
      !selector.contains('||') &&
      !selector.contains('&&') &&
      !selector.contains('%%') &&
      !selector.contains('{{') &&
      !selector.toLowerCase().contains('@get:') &&
      !legadoPut.hasMatch(selector) &&
      !legadoFieldMarker.hasMatch(selector);

  LegadoDetailScope? prepareDetails(Object? row, Map<String, String> saved) {
    if (source.kind != BookKind.text ||
        source.format != BookFormat.html ||
        source.legado!.webFile ||
        documents.keys.any((key) => key.startsWith('\x00skipped:'))) {
      return null;
    }
    return LegadoDetailScope.capture(
      source.legado!.evaluationRules,
      root,
      row,
      _variables,
      saved,
    );
  }

  Object? resumeDetails(LegadoDetailScope prepared) => prepared.resume(
    root,
    _variables,
    () => detailScope(source.legado!.evaluationRules['infoInit'] ?? '', root),
  );

  Object? detailScope(String rule, Object? value) {
    if (rule.isEmpty) return value;
    final items = _evaluate(
      rule,
      value,
      list: true,
      singleObject: source.kind == BookKind.text,
    ).where((item) => item != null).take(listLimit).toList();
    if (source.kind == BookKind.text &&
        items.length > 1 &&
        items.every((item) => item is dom.Element)) {
      return items;
    }
    return items.firstOrNull ?? value;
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
    bool stringList = false,
    Object? sourceRow,
    String Function(dom.Element)? image,
  }) {
    final selected = _evaluate(
      rule,
      value,
      list: false,
      row: sourceRow,
      stringList: stringList,
      single: single,
    );
    final text = source.kind == BookKind.text;
    String scalar(String raw) =>
        text && !stringList ? legadoScalar(raw, address: single) : raw;
    final items = (long ? BookChapterPages.checkedNodes(selected) : selected)
        .map(
          (item) => long && text
              ? legadoChapterText(
                  item is dom.Node ? item : _asText(item),
                  image: image,
                )
              : _asText(item, long: long, image: image),
        )
        .where((item) => item.isNotEmpty);
    if (single) return scalar(items.firstOrNull ?? '');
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
    return scalar(buffer.toString());
  }

  // Keep {{page}} and {{key}} in generated addresses. The search or
  // discovery session supplies them when it requests the chosen page.
  static final _scriptValue = RegExp(
    r'^(?:book|chapter|source)\.\w+$|^(?:title|baseUrl|redirectUrl|nextChapterUrl|result)$|^(?:java\.(?:get|getString|md5Encode)|baseUrl\.match)\(',
  );
  static final _embedded = RegExp(
    r"""(["']?)\{\{\s*((?:\$\[|\$\.|@@|@css:|@json:|@xpath:|//)[^{}]+?)\s*\}\}\1""",
    caseSensitive: false,
  );

  // Bind selector results as data. A title containing JS punctuation must
  // never become part of the executable rule.
  Object? _embeddedScript(
    String code,
    Object? row,
    Object? selected,
    int depth, {
    required bool jsonRows,
    Object? Function(String, List<Object?>)? web,
  }) {
    final text = source.kind == BookKind.text;
    final groups = selected is RegExpMatch ? selected : null;
    Object? run(String js, [List<Object?> fields = const []]) =>
        script(js, selected, row: row, fields: fields, jsonRows: jsonRows);
    if (!code.contains('{{') &&
        !(text &&
            (_get.hasMatch(code) ||
                groups != null && _capture.hasMatch(code)))) {
      if (web != null) return web(code, const []);
      return run(code);
    }
    final params = <Object?>[];
    if (text) {
      code = bindLegadoPatterns(
        code,
        (inner) {
          if (inner == 'title' ||
              inner == 'chapter.title' ||
              inner == 'book.durChapterTitle') {
            return RegExp.escape(_title);
          }
          if (inner.isEmpty || legadoFieldMarker.hasMatch(inner)) {
            throw const FormatException('脚本正则模板无效');
          }
          if (inner.startsWith('@') ||
              inner.startsWith(r'$.') ||
              inner.startsWith(r'$[') ||
              inner.startsWith('//')) {
            return RegExp.escape(_parameter(inner, selected, row, depth));
          }
          final result = run(inner);
          if (result == null) return '';
          if (result is! String && result is! num && result is! bool) {
            throw const FormatException('脚本正则模板须返回文字');
          }
          return result.toString();
        },
        (pattern) {
          if (params.length >= 32) throw const FormatException('脚本内嵌参数过多');
          params.add(pattern);
          return '__zpFields[${params.length - 1}]';
        },
      );
    }
    String add(Object? value) {
      if (params.length >= 32) throw const FormatException('脚本内嵌参数过多');
      if (value is String && value.length > 4096) {
        throw const FormatException('脚本内嵌字段过长');
      }
      params.add(value);
      return '__zpFields[${params.length - 1}]';
    }

    String? bind(String token, bool quoted) {
      if (token.startsWith(r'$') && groups != null) {
        final index = int.parse(token.substring(1));
        final capture = index <= groups.groupCount ? groups[index] ?? '' : '';
        if (!quoted && RegExp(r'^(?:0|[1-9][0-9]{0,14})$').hasMatch(capture)) {
          return add(int.parse(capture));
        }
        return add(capture);
      }
      if (token.startsWith('@')) {
        return add(_getVariable(token.substring(6, token.length - 1)));
      }
      final selector = token.substring(2, token.length - 2).trim();
      if (!selector.startsWith('@') &&
          !selector.startsWith(r'$.') &&
          !selector.startsWith(r'$[') &&
          !selector.startsWith('//')) {
        if (!_scriptValue.hasMatch(selector)) return null;
        if (selector.startsWith('baseUrl.match(')) {
          final result = run(selector);
          return add(_asText(result));
        }
        return add(_parameter(selector, selected, row, depth));
      }
      if (params.length >= 32 || legadoFieldMarker.hasMatch(selector)) {
        throw const FormatException('脚本内嵌选择器无效');
      }
      final value = _scalar(
        _evaluate(selector, row, list: false, depth: depth + 1),
        limit: 4096,
      );
      final text = _asText(value);
      return add(
        !quoted && (value is num || value is bool || value == null)
            ? value
            : text,
      );
    }

    final expression = text
        ? bindLegadoScriptFields(code, captures: groups != null, bind: bind)
        : code.replaceAllMapped(_embedded, (match) {
            final ref = bind('{{${match[2]}}}', match[1]!.isNotEmpty)!;
            return '($ref)';
          });
    if (web != null) return web(expression, params);
    if (expression == '!(__zpFields[0])' &&
        params.single is bool &&
        source.legado!.library.isEmpty) {
      return !(params.single as bool);
    }
    return run(expression, params);
  }

  Object? script(
    String code,
    Object? value, {
    Object? row,
    List<Object?> fields = const [],
    bool jsonRows = false,
    LegadoContentBatch? batch,
  }) {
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
    final nodes = LegadoScriptDom(budget);
    final original = row ?? value;
    final pageInput =
        source.kind == BookKind.text &&
        !chapterContent &&
        value is dom.Document &&
        identical(value, original) &&
        identical(value, root) &&
        _markup!.canCopyForScript(value);
    Object? encode(Object? data) => _page(data) ? input : nodes.encode(data);
    final scopedBook =
        source.kind == BookKind.text &&
            source.legado!.usesBookState &&
            cache != null &&
            book?.sourceId == source.id
        ? book
        : null;
    final output = runLegadoScript(
      code,
      library: source.legado!.library,
      replay: replay,
      javaValues: _codec.approved && source.legado!.usesJavaValues,
      context: {
        // Legado passes the response text into an initial JS block, even
        // for JSON. Only selected rows and intermediate values are objects.
        'result': encode(value),
        if (pageInput) '__zpPageInput': true,
        if (jsonRows) '__zpJsonRows': true,
        if (scopedBook != null)
          '__zpBookState':
              cache!.bookValue(scopedBook.id, 'custom') ??
              (_bookScope ?? _variables)['custom'] ??
              '',
        '__zpFields': fields,
        if (source.legado!.usesExploreChoices && cache != null)
          '__zpInfo': cache!.info,
        if (batch != null) '__zpBatch': true,
        'baseUrl': uri.toString(),
        'redirectUrl': uri.toString(),
        'key': key,
        'page': page,
        'title': _title,
        'nextChapterUrl': nextUri?.toString(),
        'source': {
          'bookSourceUrl': source.endpoint.toString(),
          'sourceUrl': source.endpoint.toString(),
          'bookSourceName': source.name,
          if (source.legado!.readsSearchPost)
            'header': jsonEncode(
              legadoHeaders(source.legado!.headers, source.endpoint),
            ),
          'bookSourceGroup': source.group,
          'bookSourceComment': source.legado!.comment,
          'lastUpdateTime': source.updatedAt,
        },
        'book': {
          ...bookFields,
          'durChapterTitle': _title,
          'durChapterIndex': chapterFields['index'],
        },
        'chapter': chapterFields,
      },
      allowLongValues: source.kind == BookKind.text,
      bindings: _variables,
      bookBindings: _bookScope,
      documents: documents,
      select: (method, rule, data) {
        if (method == 'codec') return _codec(rule, data);
        if (method == 'ttf') {
          final bridge = fonts;
          if (bridge == null) throw const FormatException('请在书源管理中确认字体读取');
          return bridge.invoke(rule, data, documents);
        }
        if (method == 'zip') {
          final reader = zip;
          if (reader == null) throw const FormatException('请在书源管理中确认 ZIP 读取');
          LegadoZip.checkOptions(data);
          if (RegExp(r'^https?://', caseSensitive: false).hasMatch(rule)) {
            if (rule.length > 2048 ||
                RegExp(r'[\x00-\x20\\#]').hasMatch(rule)) {
              throw const FormatException('书源 ZIP 地址无效');
            }
            final pending = LegadoNeedsDocument(rule, 'zip');
            return reader.read(documents[pending.key] ?? (throw pending), data);
          }
          return reader.read(rule, data);
        }
        if (method == 'bookState') {
          if (scopedBook == null) {
            throw const FormatException('请在书源管理中确认书籍自定义数据');
          }
          if (rule == 'readIntro') {
            return cache!.bookValue(scopedBook.id, 'intro');
          }
          cache!.saveBookValue(scopedBook.id, rule, data);
          return null;
        }
        if (method == 'explore') {
          final active = cache;
          if (active == null || !source.legado!.usesExploreChoices) {
            throw const FormatException('请在书源管理中确认发现页筛选');
          }
          if (rule == 'save') active.saveChoices(data);
          if (rule == 'refresh') active.refreshExplore = true;
          return null;
        }
        if (method == 'cache') {
          final active = cache;
          if (active == null || !source.legado!.usesCache) {
            throw const FormatException('请在书源管理中确认本机缓存');
          }
          return active.invoke(rule, data);
        }
        if (method == 'cookieReset') {
          if (documents['\x00cookieReset'] == 'ready' && rule.length <= 2048) {
            final target = Uri.tryParse(rule);
            if (target != null &&
                target.scheme == 'https' &&
                target.host.isNotEmpty &&
                target.userInfo.isEmpty &&
                target.origin == source.endpoint.origin) {
              throw const LegadoNeedsDocument('', 'cookieReset');
            }
          }
          return '';
        }
        if (method == 'sourceRead') {
          return sourceUpdate ??
              documents['\x00source'] ??
              _getVariable('source.variable');
        }
        if (method == 'sourceWrite') {
          if (rule.length > 4096 || rule.contains('\x00')) {
            throw const FormatException('书源变量格式无效或过长');
          }
          sourceUpdate = rule;
          if (!documents.containsKey('\x00source')) {
            _variables['source.variable'] = rule;
          }
          return rule;
        }
        if (method == 'cacheContent' && batch != null) {
          return batch.save(rule, data);
        }
        if (method == 't2s' || method == 's2t') {
          return han?.convert(rule, traditional: method == 's2t') ??
              (throw const FormatException('书源缺少繁简转换表'));
        }
        if (method == 'src' || method == 'row') return encode(original);
        if (method == 'parsePage' && pageInput) return nodes.copy(value);
        if (method == 'parse') return nodes.parse(rule);
        if (method == 'editNode') return nodes.update(rule, data);
        if (method == 'group') return nodes.group(rule, data);
        final target = data is Map && data['__zpCurrentRow'] == true
            ? original
            : nodes.decode(data);
        return _scriptSelect(method, rule, target, nodes);
      },
    );
    return nodes.decode(output);
  }

  Object? _scriptSelect(
    String method,
    String rule,
    Object? value,
    LegadoScriptDom nodes,
  ) {
    final budget = nodes.budget;
    if (method == 'select') {
      return nodes.select(rule, value, listLimit, idsOnly: true);
    }
    if (rule.length > 1024 ||
        legadoPut.hasMatch(rule) ||
        legadoFieldMarker.hasMatch(rule) ||
        rule.contains('{{') ||
        rule.contains(r'{$')) {
      throw const FormatException('脚本只可调用声明式选择器');
    }
    final bare = rule.trimLeft();
    final useString =
        source.kind == BookKind.text &&
        (bare.startsWith('##') ||
            bare.startsWith('@@##') ||
            bare.startsWith(':'));
    var target = value is String && !useString
        ? _parse(value, markup: _markup)
        : value;
    if (method == 'node') {
      if (value is String && target is dom.Document) {
        target =
            target.body?.children.firstOrNull ??
            target.head?.children.firstOrNull;
      }
      return nodes.read(rule, target);
    }
    if (source.kind != BookKind.text) {
      return switch (method) {
        'string' ||
        'stringRaw' ||
        'stringUrl' => budget.convert(field(rule, target)),
        'list' || 'listUrl' => [
          for (final item in _evaluate(
            rule,
            target,
            list: false,
          ).take(listLimit))
            _scriptText(item, budget),
        ],
        'element' => nodes.encode(elements(rule, target).firstOrNull),
        _ => nodes.encode(elements(rule, target)),
      };
    }
    if (method == 'element') {
      final selector = rule.trim();
      if (selector.isEmpty) return null;
      target = _selectorTarget(target);
      if (_objectPath(selector, target)) {
        return nodes.encode(_paths.readObject(selector, target, listLimit));
      }
      final selected = elements(rule, target);
      if (selector.startsWith(':')) return nodes.encode(selected.firstOrNull);
      return nodes.encode(selected);
    }
    if (method == 'elements') {
      final rows = nodes.encode(elements(rule, target));
      return _jsonRows(bare, target) ? {'__zpJsonRows': rows} : rows;
    }
    if (value is String && target is dom.Document) {
      target = LegadoMarkup.attributeScope(target, value, rule);
    }
    final asList = method == 'list' || method == 'listUrl';
    final selected = _evaluate(
      rule,
      target,
      list: false,
      stringList: asList,
      single: method == 'stringUrl',
    );
    final items = BookChapterPages.checkedNodes(
      selected,
    ).map((item) => _scriptText(item, budget));
    if (asList) {
      if (method == 'list') return items.toList();
      return {
        for (final item in items)
          if (item.isNotEmpty) source.resolve(uri, item).toString(),
      }.toList();
    }

    // AnalyzeRule.getString(rule, false) suppresses the final HTML entity
    // pass. The string can be an entire chapter, so avoid field's label cap.
    final asUrl = method == 'stringUrl';
    var text = asUrl ? items.firstOrNull ?? '' : items.join('\n');
    if (method != 'stringRaw' && text.contains('&')) {
      text = legadoScalar(text, address: asUrl);
    }
    if (!asUrl) return text;
    return text.trim().isEmpty
        ? uri.toString()
        : source.resolve(uri, text).toString();
  }

  // A leading ## applies to the serialized row, including its attributes.
  // For a page use the original response, before HTML normalization.
  String _rawText(Object? value) {
    if (_page(value)) return input;
    if (value is dom.Element || value is dom.Document) {
      return LegadoScriptBudget().convert(value) as String;
    }
    if (value is List && value.isNotEmpty && value.first is dom.Element) {
      final budget = LegadoScriptBudget();
      return value.map(budget.convert).join('\n');
    }
    if (value is Map || value is List) return jsonEncode(value);
    return _asText(value);
  }

  // Scalar selectors join the whole result before replacement, @put or
  // interpolation. Preserve single JSON numbers and booleans for JS bindings.
  Object? _scalar(
    Iterable<Object?> values, {
    int limit = BookChapterPages.maxLength,
    bool join = false,
  }) {
    if (!join && source.kind != BookKind.text) return values.firstOrNull;
    final items = BookChapterPages.checkedNodes(values).iterator;
    if (!items.moveNext()) return null;
    final first = items.current;
    if (!items.moveNext()) return first;
    final buffer = StringBuffer();
    void append(Object? item) {
      final text = _asText(item);
      if (text.isEmpty) return;
      if (buffer.isNotEmpty) buffer.writeln();
      if (buffer.length + text.length > limit) {
        throw const FormatException('Legado 合并字段超过大小限制');
      }
      buffer.write(text);
    }

    append(first);
    do {
      append(items.current);
    } while (items.moveNext());
    return buffer.toString();
  }

  Iterable<Object?> _evaluate(
    String rule,
    Object? value, {
    required bool list,
    int depth = 0,
    bool stringList = false,
    bool single = false,
    bool singleObject = false,
    Object? row,
  }) {
    final original = row ?? value;
    var text = rule.trim();
    if (text.isEmpty) return const [];
    if (depth > 8) throw const FormatException('Legado 规则层数超过限制');
    final marker = legadoFieldMarker.firstMatch(text);
    if (marker != null &&
        (marker.start == 0 ||
            !legadoPut
                .allMatches(text)
                .any((m) => m.start < marker.start && m.end > marker.start))) {
      return _withScript(
        text,
        marker,
        value,
        list,
        depth,
        stringList,
        original,
        single,
        singleObject,
      );
    }
    if (legadoPut.hasMatch(text)) {
      text = text.replaceAllMapped(legadoPut, (match) {
        final bindings = legadoPutBindings(match[1]!);
        for (final entry in bindings.entries) {
          final name = entry.key;
          if (_variables.length >= 64 && !_variables.containsKey(name)) {
            throw const FormatException('Legado 变量数量或长度超过限制');
          }
          final values = _evaluate(
            entry.value,
            original,
            list: false,
            depth: depth + 1,
          );
          final text = source.kind == BookKind.text;
          final raw = _asText(
            _scalar(values, limit: text ? legadoScopeLimit : 4096),
          );
          if (!text && raw.length > 4096) {
            throw const FormatException('Legado 变量过长');
          }
          setLegadoVariable(_variables, name, text ? legadoScalar(raw) : raw);
        }
        return '';
      }).trim();
    }
    if (legadoFieldMarker.hasMatch(text)) {
      return _evaluate(
        text,
        value,
        list: list,
        depth: depth + 1,
        stringList: stringList,
        single: single,
        singleObject: singleObject,
        row: original,
      );
    }
    // AnalyzeRule.getElement uses getObject for every JSONPath step,
    // including the result of a preceding JS block. getList would drop
    // maps or flatten the selected array before the next script runs.
    if (singleObject && _jsonRows(text, value)) {
      final target = value is String ? _parse(value) : value;
      if (_objectPath(text, target)) {
        return [_paths.readObject(text, target, listLimit)];
      }
    }
    final parts = splitLegadoRule(text, '##');
    final expression = parts.first.trim();
    final raw =
        source.kind == BookKind.text &&
        parts.length > 1 &&
        parts[1].isNotEmpty &&
        (expression.isEmpty || expression == '@@');
    final selected = raw
        ? [_rawText(value)]
        : _select(expression, value, original, list: list, depth: depth);
    if (parts.length == 1 || parts[1].isEmpty) return selected;
    final pattern = _replacementPart(
      parts[1],
      value,
      original,
      depth,
      pattern: true,
    );
    final replacement = parts.length > 2
        ? _replacementPart(parts[2], value, original, depth)
        : '';
    if (pattern.isEmpty) return selected;
    // getString0 (a URL) uses just the first hit. getStringList retains
    // each value for pagination, category lists and download addresses.
    if (!list &&
        !stringList &&
        (source.kind == BookKind.text ||
            pattern.contains(r'\n') ||
            pattern.contains('\n'))) {
      final input = single && source.kind == BookKind.text
          ? selected.firstOrNull
          : _scalar(selected, join: true);
      if (input == null) return const [];
      return [_replace(_asText(input), pattern, replacement, parts.length > 3)];
    }
    return selected
        .take(list ? listLimit : _fieldLimit)
        .map(
          (item) =>
              _replace(_asText(item), pattern, replacement, parts.length > 3),
        );
  }

  Iterable<Object?> _select(
    String rule,
    Object? value,
    Object? row, {
    required bool list,
    required int depth,
  }) {
    if (rule.isEmpty) return _values(value);
    if (rule.toLowerCase().startsWith('@json:') &&
        (rule.contains('{{') || rule.contains(r'{$'))) {
      rule = rule.substring(6).trim();
    }
    if (rule.startsWith('@') &&
        !RegExp(
          r'^@(?:@|put:|get:|css:|json:|xpath:)',
          caseSensitive: false,
        ).hasMatch(rule)) {
      rule = rule.substring(1);
    }
    for (final operator
        in rule.startsWith(':') ? const <String>[] : const ['||', '&&', '%%']) {
      final parts = splitLegadoRule(rule, operator);
      if (parts.length <= 1) continue;
      if (parts.length > 32) throw const FormatException('Legado 组合规则过多');
      return _combined(parts, operator, value, row, list, depth);
    }
    if (rule.startsWith(':')) {
      final sourceText = _rawText(value);
      final patterns = splitLegadoRule(rule.substring(1), '&&');
      if (patterns.length > 8) throw const FormatException('正则规则层数超过限制');
      var inputText = sourceText;
      for (final pattern in patterns.take(patterns.length - 1)) {
        inputText = legadoRegex(pattern)
            .allMatches(inputText)
            .take(listLimit)
            .map((match) => match[0]!)
            .join();
      }
      final matches = legadoRegex(
        patterns.last,
      ).allMatches(inputText).take(list ? listLimit : _fieldLimit);
      return list ? matches : matches.map((match) => match[0]);
    }
    if (value is RegExpMatch && _capture.hasMatch(rule)) {
      if (source.kind == BookKind.text) {
        return [_template(rule, value, row, depth, captures: value)];
      }
      return [
        rule.replaceAllMapped(_capture, (match) {
          final index = int.parse(match[1]!);
          return index <= value.groupCount ? value[index] ?? '' : '';
        }),
      ];
    }
    if (_get.hasMatch(rule) || rule.contains('{{') || rule.contains(r'{$')) {
      return [_template(rule, value, row, depth)];
    }
    final lower = rule.toLowerCase();
    if (lower.startsWith('https://') || lower.startsWith('http://')) {
      return [rule];
    }
    final data = !list && _markup != null && LegadoMarkup.readsData(rule);
    final target = _selectorTarget(value, data: data);
    if (target is String &&
        RegExp(r'^\s*[\[{]').hasMatch(target) &&
        !lower.startsWith('@css:') &&
        !lower.startsWith('@@') &&
        !lower.startsWith('@xpath:')) {
      final decoded = _parse(target);
      if (decoded is Map || decoded is List) {
        return _json(rule, decoded, list: list);
      }
    }
    if (lower.startsWith('@json:') ||
        target is Map ||
        target is List ||
        rule == r'$' ||
        rule.startsWith(r'$.') ||
        rule.startsWith(r'$[')) {
      return _json(rule, target, list: list);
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
        return selectLegadoXPath(
          target is dom.Node
              ? target
              : _markup?.parse(_asText(target)) ??
                    parseBookHtml(_asText(target)),
          xpath,
        );
      }
      return [rule];
    }
    final node = target is dom.Node
        ? data
              ? _markup.scope(target)
              : target
        : _markup?.parse(_asText(target), keepDataNodes: data) ??
              parseBookHtml(_asText(target));
    final selector = rule.replaceFirst(
      RegExp(r'^(?:@css:|@@)', caseSensitive: false),
      '',
    );
    return selectLegadoCss(
      !list && _markup != null && target is String && node is dom.Document
          ? LegadoMarkup.attributeScope(node, target, rule)
          : node,
      selector,
      list: list,
      groupFields: source.kind == BookKind.text,
      pageLinks: identical(node, _navigation) ? _pageLinks : null,
      limit: list ? listLimit : _fieldLimit,
    );
  }

  Iterable<Object?> _combined(
    List<String> parts,
    String operator,
    Object? value,
    Object? row,
    bool list,
    int depth,
  ) sync* {
    final groups = <List<Object?>>[];
    for (final part in parts) {
      List<Object?> results;
      try {
        results = _evaluate(part, value, row: row, list: list, depth: depth + 1)
            .where(
              (item) =>
                  item != null && (item is! String || item.trim().isNotEmpty),
            )
            .take(list ? listLimit : _fieldLimit)
            .toList();
      } on LegadoJsonSyntax {
        if (operator != '||') rethrow;
        continue;
      }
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

  static final _tokens = RegExp(
    r'\{\{(.*?)\}\}|\{(\$[^{}]+)\}|@get:\{([^{}]+)\}',
    dotAll: true,
    caseSensitive: false,
  );

  static final _rowTokens = RegExp(
    '${_tokens.pattern}|${_capture.pattern}',
    dotAll: true,
    caseSensitive: false,
  );

  String _template(
    String rule,
    Object? value,
    Object? row,
    int depth, {
    RegExpMatch? captures,
  }) {
    final tokens = captures == null ? _tokens : _rowTokens;
    var count = 0, length = 0;
    String resolve(Match match) {
      if (++count > 128) throw const FormatException('Legado 模板参数过多');
      final index = captures == null ? null : int.tryParse(match[4] ?? '');
      final text = index != null && captures != null
          ? (index <= captures.groupCount ? captures[index] ?? '' : '')
          : match[3] != null
          ? _getVariable(match[3]!)
          : _parameter((match[1] ?? match[2]!).trim(), value, row, depth);
      length += text.length;
      if (length > BookChapterPages.maxLength) {
        throw const FormatException('Legado 模板结果过长');
      }
      return text;
    }

    if (source.kind == BookKind.text) {
      final post = renderLegadoPostTemplate(rule, tokens, resolve);
      if (post != null) return post;
    }
    return rule.replaceAllMapped(tokens, resolve);
  }

  String _parameter(String field, Object? value, Object? row, int depth) {
    if (field == 'baseUrl' || field == 'redirectUrl') return uri.toString();
    if (field == 'key') return key;
    if (field == 'page') return '$page';
    if (field == 'nextChapterUrl') return nextUri?.toString() ?? '';
    if (field == 'book.durChapterTitle' || field == 'title') return _title;
    if (field == 'book.durChapterIndex') {
      return chapterFields['index'].toString();
    }
    if (field == 'source.bookSourceUrl') return source.endpoint.toString();
    if (field.startsWith('book.')) {
      final text = bookFields[field.substring(5)];
      if (text != null) return text;
    }
    if (field.startsWith('chapter.')) {
      final item = chapterFields[field.substring(8)];
      if (item != null) return item.toString();
    }
    if (field == 'result') {
      if (_page(value)) return input;
      if (value is String) return value;
      if (value is double &&
          value.isFinite &&
          value.truncateToDouble() == value) {
        return value.toStringAsFixed(0);
      }
      if (value is Map || value is List) return _rawText(value);
      return _asText(value);
    }
    final quoted = field.startsWith("'") || field.startsWith('"');
    if (quoted && source.legado!.library.isEmpty) {
      final literal = legadoStringLiteral(field);
      if (literal != null) return literal;
    }
    if (quoted ||
        RegExp(
          r'^(?:java\.|book\.|chapter\.|source\.|baseUrl\.|result\b|title\b|src\b|cache\.|key\.|page\b|Math\.|parseInt\(|parseFloat\(|String\(|Number\(|JSON\.|Date\.|encodeURI(?:Component)?\(|decodeURIComponent\(|\()',
        ).hasMatch(field)) {
      final result = script(field, value, row: row);
      return result is String ? result : _asText(result);
    }
    // Nested selectors always read the source row. The last script result
    // remains available independently as {{result}}.
    return _asText(
      _scalar(_evaluate(field, row, list: false, depth: depth + 1)),
    );
  }

  // Resolve tokens after splitting ##. Do not let punctuation in a book
  // title create a new regex, group reference or replacement delimiter.
  String _replacementPart(
    String part,
    Object? value,
    Object? row,
    int depth, {
    bool pattern = false,
  }) {
    if (!part.contains('{{') && !part.contains('@get:')) return part;
    final token = RegExp(
      r'\{\{.*?\}\}|@get:\{([^{}]+)\}',
      dotAll: true,
      caseSensitive: false,
    );
    var count = 0, length = 0;
    return part.replaceAllMapped(token, (m) {
      if (++count > 32) throw const FormatException('替换参数过多');
      final text = m[1] == null
          ? _template(m[0]!, value, row, depth)
          : _getVariable(m[1]!);
      length += text.length;
      if (length > 65536) throw const FormatException('替换参数过长');
      return pattern
          ? RegExp.escape(text)
          : text.replaceAll(r'\', r'\\').replaceAll(r'$', r'$$');
    });
  }

  String cleanContent(String input, String rule) {
    if (rule.isEmpty) return input;
    final parts = splitLegadoRule(rule, '##');
    final offset = parts.first.isEmpty ? 1 : 0;
    if (parts.length <= offset || parts[offset].isEmpty) return input;
    final pattern = _replacementPart(
      parts[offset],
      input,
      input,
      0,
      pattern: true,
    );
    if (pattern.isEmpty) return input;
    final replacement = parts.length > offset + 1
        ? _replacementPart(parts[offset + 1], input, input, 0)
        : '';
    return plainBookText(
      dom.Text(
        _replace(input, pattern, replacement, parts.length > offset + 2),
      ),
    );
  }
}

Object? _parse(
  String input, {
  bool keepNavigation = false,
  LegadoMarkup? markup,
}) {
  final value = input.trimLeft();
  if (value.startsWith('{') || value.startsWith('[')) {
    try {
      return jsonDecode(value);
    } on FormatException {
      // HTML responses sometimes begin with a literal bracket.
    }
  }
  return markup?.parse(input, keepNavigation: keepNavigation) ??
      parseBookHtml(input, keepNavigation: keepNavigation);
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

// Script metadata follows Legado's wordCountFormat. Keep the original
// label for display and storage, including non-numeric source-specific units.
String legadoWordCount(String value) {
  if (!RegExp(r'^[0-9]+$').hasMatch(value)) return value;
  final words = int.tryParse(value);
  if (words == null || words > 0x7fffffff) return value;
  if (words == 0) return '';
  if (words <= 10000) return '$words字';
  // DecimalFormat("#.#") rounds to even at the midpoint.
  var tenths = words ~/ 1000;
  final rest = words % 1000;
  if (rest > 500 || (rest == 500 && tenths.isOdd)) tenths++;
  final fraction = tenths % 10;
  return '${tenths ~/ 10}${fraction == 0 ? '' : '.$fraction'}万字';
}

String _asText(
  Object? value, {
  bool long = false,
  String Function(dom.Element)? image,
}) {
  if (value == null) return '';
  if (value is RegExpMatch) return value[0] ?? '';
  if (value is dom.Node) {
    return long
        ? plainBookText(value, image: image)
        : (value.text ?? '').trim();
  }
  final text = value is Map || value is List ? jsonEncode(value) : '$value';
  if (!long) return text.trim();
  return RegExp(r'<[/!]?[A-Za-z]').hasMatch(text)
      ? plainBookText(parseBookHtml(text), image: image)
      : plainBookText(dom.Text(text));
}

// Keep compiled expressions local to this rule evaluation. A long chapter
// list often applies the same title cleanup thousands of times.
final class _FieldReplacement {
  final _compiled = <String, RegExp?>{};
  static final _references = RegExp(
    r'\\(.)|\$\$|\$(\d{1,2})|\$\{([A-Za-z][A-Za-z0-9]*)\}',
    dotAll: true,
  );

  RegExp? _pattern(String expression) {
    if (_compiled.containsKey(expression)) return _compiled[expression];
    if (_compiled.length >= 16) _compiled.remove(_compiled.keys.first);
    try {
      return _compiled[expression] = legadoReplacementPattern(
        legadoCharacterClasses(expression),
      );
    } on FormatException {
      // A source written against an older reader can still be valid in the
      // previous dialect. If both reject it, use AnalyzeRule's literal fallback.
      try {
        return _compiled[expression] = legadoRegex(expression);
      } on FormatException {
        return _compiled[expression] = null;
      }
    }
  }

  String call(String text, String expression, String substitution, bool first) {
    final pattern = _pattern(expression);
    if (first && pattern == null) return substitution;
    final output = StringBuffer();
    void append(String value) {
      if (output.length + value.length > BookChapterPages.maxLength) {
        throw const FormatException('Legado 替换结果超过大小限制');
      }
      output.write(value);
    }

    void replacement(Match match) {
      if (pattern == null || substitution.isEmpty) {
        append(substitution);
        return;
      }
      var start = 0;
      for (final token in _references.allMatches(substitution)) {
        append(substitution.substring(start, token.start));
        if (token[1] case final escaped?) {
          append(escaped);
        } else if (token[2] case final digits?) {
          var index = int.parse(digits);
          // In $12 the second digit belongs to the replacement text when
          // only group 1 exists.
          if (index > match.groupCount && digits.length > 1) {
            index = int.parse(digits[0]);
            if (index <= match.groupCount) append(match[index] ?? '');
            append(digits[1]);
          } else if (index <= match.groupCount) {
            append(match[index] ?? '');
          }
        } else if (token[3] case final name?) {
          if (match is RegExpMatch && match.groupNames.contains(name)) {
            append(match.namedGroup(name) ?? '');
          }
        } else {
          append(r'$');
        }
        start = token.end;
      }
      append(substitution.substring(start));
    }

    final Pattern matcher = pattern ?? expression;
    var start = 0;
    for (final match in matcher.allMatches(text)) {
      if (!first) append(text.substring(start, match.start));
      replacement(match);
      if (first) return output.toString();
      start = match.end;
    }
    if (!first) append(text.substring(start));
    return output.toString();
  }
}
