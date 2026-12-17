import 'legado_source.dart';

enum LegadoQueryScope { search, explore, details, toc, content }

/// Immutable paths from the imported rules. Never add a path learned from
/// a downloaded page, JavaScript result, cached book or chapter reference.
final class LegadoReadingQueries {
  const LegadoReadingQueries._(this._paths);
  static const none = LegadoReadingQueries._({});
  final Map<LegadoQueryScope, Set<String>> _paths;

  bool get isNotEmpty => _paths.isNotEmpty;
  List<String> get paths =>
      _paths.values.expand((set) => set).toSet().toList()..sort();

  static final _helper = RegExp(r'\bjava\s*\.\s*(?:ajax|connect|post)\s*\(');
  static final _post = RegExp(
    r'''(?:["']?method["']?\s*:\s*["']?post\b|\bjava\s*\.\s*post\s*\()''',
    caseSensitive: false,
  );
  static final _literal = RegExp(
    r'''(?:^|["'`\s])((?:https?://[a-zA-Z0-9.-]+(?::443)?/|/?)[a-zA-Z0-9_./-]{1,240})(?=["'`,])''',
    caseSensitive: false,
  );
  static final _read = RegExp(
    r'^(?:(?:get|load|query|fetch)?(?:novels?|books?|articles?|chapters?|reader|read|volumes?|catalog|directory|toc|content|page|text)(?:chapters?|list|info|details?|content|cata|page|text|js|index|data|body|catalog|directory){0,3})$',
  );
  static final _action = RegExp(
    r'login|logout|auth|token|cookie|password|session|account|user|admin|payment|buy|order|subscribe|delete|remove|update|create|insert|save|upload|report|reward|task|vote|favorite|shelf|bookcase',
    caseSensitive: false,
  );

  static LegadoQueryScope? _scope(String name) {
    if (name.startsWith('search')) return LegadoQueryScope.search;
    if (name.startsWith('explore')) return LegadoQueryScope.explore;
    if (name.startsWith('info')) return LegadoQueryScope.details;
    if (const {
      'toc',
      'chapters',
      'nextToc',
      'chapterTitle',
      'chapterUrl',
      'chapterVolume',
    }.contains(name)) {
      return LegadoQueryScope.toc;
    }
    if (const {'content', 'nextContent', 'subContent'}.contains(name)) {
      return LegadoQueryScope.content;
    }
    return null;
  }

  factory LegadoReadingQueries.fromRules(Uri site, LegadoSource source) {
    if (site.scheme != 'https' || source.webFile || source.separateReading) {
      return none;
    }
    final allowed = <LegadoQueryScope, Set<String>>{};
    for (final rule in source.evaluationRules.entries) {
      final scope = _scope(rule.key);
      if (scope == null ||
          !_helper.hasMatch(rule.value) ||
          !_post.hasMatch(rule.value)) {
        continue;
      }
      for (final match in _literal.allMatches(rule.value)) {
        final raw = match[1]!;
        if (raw.contains('..') ||
            raw.startsWith('//') ||
            !raw.contains('/') && !raw.contains('.')) {
          continue;
        }
        final part = Uri.tryParse(raw);
        if (part == null) continue;
        final url = site.resolveUri(part);
        if (url.host != site.host ||
            url.userInfo.isNotEmpty ||
            url.scheme != 'https' && url.scheme != 'http' ||
            url.path.isEmpty ||
            url.path.contains('//') ||
            _action.hasMatch(url.path)) {
          continue;
        }
        final name = url.pathSegments.where((s) => s.isNotEmpty).lastOrNull;
        if (name == null) continue;
        final stem = name
            .toLowerCase()
            .replaceFirst(RegExp(r'\.(?:php|aspx?|jsp|do|json|html?)$'), '')
            .replaceAll(RegExp(r'[-_]'), '');
        final nested =
            RegExp(
              r'/(?:books?|novels?|articles?|chapters?|reader)/',
              caseSensitive: false,
            ).hasMatch(url.path) &&
            const {
              'info',
              'detail',
              'list',
              'transcode',
              'data',
              'index',
            }.contains(stem);
        if (!_read.hasMatch(stem) && !nested) continue;
        (allowed[scope] ??= {}).add(url.path);
      }
    }
    if (allowed.isEmpty ||
        allowed.values.expand((s) => s).toSet().length > 12) {
      return none;
    }
    return LegadoReadingQueries._(allowed);
  }

  static const _identifiers = {
    'id',
    'novel',
    'novelid',
    'book',
    'bookid',
    'bid',
    'articleid',
    'aid',
    'chapter',
    'chapterid',
    'cid',
    'volumeid',
    'vid',
    'catalogid',
    'sectionid',
    'paperid',
  };
  static const _pages = {
    'page',
    'pageindex',
    'pageno',
    'pagenum',
    'pid',
    'p',
    'index',
    'start',
    'offset',
    'siteid',
  };
  static final _number = RegExp(r'^[0-9]{1,20}$');
  static final _field = RegExp(r'^[a-zA-Z][a-zA-Z0-9_]{0,25}$');

  bool accepts(
    LegadoQueryScope scope,
    Uri site,
    Uri target,
    Map<String, Object?> data,
  ) {
    if (target.scheme != 'https' ||
        !target.hasAuthority ||
        target.origin != site.origin ||
        target.userInfo.isNotEmpty ||
        target.hasQuery ||
        target.hasFragment ||
        _paths[scope]?.contains(target.path) != true ||
        data.isEmpty ||
        data.length > 12) {
      return false;
    }
    var identified = false;
    final names = <String>{};
    for (final entry in data.entries) {
      if (!_field.hasMatch(entry.key)) return false;
      final name = entry.key.toLowerCase().replaceAll('_', '');
      if (!names.add(name)) return false;
      final value = entry.value;
      if (value is! int && value is! String || !_number.hasMatch('$value')) {
        return false;
      }
      if (_identifiers.contains(name)) {
        identified = true;
      } else if (const {'pagesize', 'size', 'limit', 'count'}.contains(name)) {
        final count = int.tryParse('$value');
        if (count == null || count < 1 || count > 500) return false;
      } else if (!_pages.contains(name)) {
        return false;
      }
    }
    return identified;
  }
}
