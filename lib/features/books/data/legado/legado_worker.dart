import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:html/dom.dart' as dom;

import '../../../../core/network/cancellation_token.dart';
import '../../../sources/domain/video_source.dart' show stableId;
import '../../domain/book.dart';
import '../../domain/legado_source.dart';
import '../../domain/legado_web_options.dart';
import 'legado_web_page.dart';
import 'legado_web_ready.dart';
import 'legado_web_dom.dart';
import '../book_chapter_pages.dart';
import '../book_html.dart';
import '../book_resource_limits.dart';
import 'legado_cache.dart';
import 'legado_catalog.dart';
import 'legado_chapter_scripts.dart';
import 'legado_content_batch.dart';
import 'legado_discovery.dart';
import 'legado_request.dart';
import 'legado_illustrations.dart';
import 'legado_search_session.dart';
import 'legado_rule_tokens.dart';
import 'legado_rules.dart';
import 'legado_replay.dart';
import 'legado_script.dart';
import 'legado_script_codec.dart';
import 'legado_script_text.dart';
import 'legado_subscription.dart';
import 'legado_zip.dart';
import 'legado_fonts.dart';

enum LegadoOperation {
  renderPage,
  sourceHeaders,
  responseBody,
  address,
  discovery,
  matchBookUrl,
  details,
  downloads,
  books,
  preUpdate,
  toc,
  formatToc,
  contentBatch,
  content,
  subContent,
  contentTitle,
  cleanContent,
  articles,
  audio,
  images,
}

final class LegadoJob {
  const LegadoJob(
    this.source,
    this.uri,
    this.operation, {
    this.input = '',
    this.cleanupText,
    this.web,
    this.webTarget,
    this.address = '',
    this.query = '',
    this.page = 1,
    this.volume = '',
    this.discovery = false,
    this.keepImages = false,
    this.getNextPage = true,
    this.reverseToc = false,
    this.book,
    this.tocUri,
    this.nextUri,
    this.chapter,
    this.chapters = const [],
    this.headings = const {},
    this.documents = const {},
    this.variables = const {},
    this.catalogVariables,
  });
  final BookSource source;
  final Uri uri;
  final LegadoOperation operation;
  final LegadoWebOptions? web;
  final LegadoWebTarget? webTarget;
  final String input, address, query, volume;
  final String? cleanupText;
  final int page;
  final bool discovery, keepImages, getNextPage, reverseToc;
  final Book? book;
  final Uri? tocUri, nextUri;
  final BookChapter? chapter;
  final List<BookChapter> chapters;
  final Map<int, LegadoVolume> headings;
  final Map<String, String> documents, variables;
  final Map<String, String>? catalogVariables;

  LegadoJob withDocuments(Map<String, String> values) => LegadoJob(
    source,
    uri,
    operation,
    input: input,
    cleanupText: cleanupText,
    web: web,
    webTarget: webTarget,
    address: address,
    query: query,
    page: page,
    volume: volume,
    discovery: discovery,
    keepImages: keepImages,
    getNextPage: getNextPage,
    book: book,
    tocUri: tocUri,
    nextUri: nextUri,
    chapter: chapter,
    chapters: chapters,
    headings: headings,
    reverseToc: reverseToc,
    documents: values,
    variables: variables,
    catalogVariables: catalogVariables,
  );
}

final class LegadoPage {
  const LegadoPage({
    this.books = const [],
    this.chapters = const [],
    this.headings = const {},
    this.links = const [],
    this.nextContentLinks = const [],
    this.content = '',
    this.batchContent = const {},
    this.illustrations = const [],
    this.categories = const [],
    this.choices = const [],
    this.refreshExplore = false,
    this.matches = false,
    this.lastVolume,
    this.separateToc = false,
    this.headers = const {},
    this.variables = const {},
    this.catalogVariables = const {},
  });
  final List<Book> books;
  final List<BookChapter> chapters;
  final Map<int, LegadoVolume> headings;
  final List<String> links;
  final List<String> nextContentLinks;
  final String content;
  final List<Uri> illustrations;
  final Map<String, String> batchContent;
  final List<LegadoCategory> categories;
  final List<LegadoExploreChoice> choices;
  final bool refreshExplore;
  final bool matches;
  final String? lastVolume;
  final bool separateToc;
  final Map<String, String> headers;
  final Map<String, String> variables, catalogVariables;
}

Future<LegadoPage> runLegadoJob(
  LegadoJob job,
  CancellationToken token, {
  void Function(String)? onSourceUpdate,
  LegadoCacheFrame? cache,
  void Function(LegadoCacheFrame)? onCacheUpdate,
  bool allowRuleCipher = false,
  bool allowZip = false,
  bool allowFonts = false,
  Map<String, String>? webRuleResources,
  LegadoReplay? replay,
}) async {
  token.check();
  final spec = job.source.legado!;
  bool needs(String method) =>
      job.address.contains(method) ||
      spec.library.contains(method) ||
      spec.evaluationRules.values.any((s) => s.contains(method));
  final table = (
    needs('t2s') ? await legadoHanTable(false) : '',
    needs('s2t') ? await legadoHanTable(true) : '',
  );
  token.check();
  final receiver = ReceivePort();
  final result = Completer<Object?>();
  void complete(Object? value) {
    if (!result.isCompleted) result.complete(value);
  }

  receiver.listen(complete);
  final unlink = token.listen(() => complete(const RequestCancelled()));
  final timer = Timer(
    job.operation == LegadoOperation.toc
        ? const Duration(seconds: 10)
        : const Duration(seconds: 5),
    () => complete(const FormatException('Legado 规则处理超时')),
  );
  Isolate? worker;
  try {
    worker = await Isolate.spawn(_work, (
      receiver.sendPort,
      job,
      table,
      allowRuleCipher && job.source.hasLegadoHelpers && spec.usesRuleCipher,
      (
        zip: allowZip && job.source.hasLegadoHelpers && spec.usesZip,
        fonts: allowFonts && job.source.hasLegadoHelpers && spec.usesFonts,
        webRules:
            webRuleResources != null &&
                job.source.kind == BookKind.text &&
                spec.usesWebJsRules &&
                job.source.endpoint.origin == job.uri.origin
            ? webRuleResources
            : null,
      ),
      replay ?? LegadoReplay(),
      cache,
    ), onError: receiver.sendPort);
    final value = await result.future;
    token.check();
    if (value case (LegadoNeedsDocument pending, LegadoReplay recorded)) {
      replay?.resumeFrom(recorded);
      throw pending;
    }
    if (value is Exception) throw value;
    if (value case (LegadoPage page, String? update, LegadoCacheFrame? frame)) {
      if (frame != null) onCacheUpdate?.call(frame);
      if (update != null) onSourceUpdate?.call(update);
      return page;
    }
    throw const FormatException('Legado 规则无法解析此页面');
  } finally {
    unlink();
    timer.cancel();
    receiver.close();
    worker?.kill(priority: Isolate.immediate);
  }
}

void _work(
  (
    SendPort,
    LegadoJob,
    (String, String),
    bool,
    ({bool zip, bool fonts, Map<String, String>? webRules}),
    LegadoReplay,
    LegadoCacheFrame?,
  )
  message,
) {
  final (port, job, table, approved, access, replay, cache) = message;
  final codec = LegadoScriptCodec(approved: approved, ids: replay.ids);
  Object result;
  try {
    final evaluation = _LegadoEvaluation(
      job,
      table,
      codec,
      cache,
      access,
      replay,
    );
    result = (evaluation.run(), evaluation.evaluator.sourceUpdate, cache);
  } on LegadoNeedsDocument catch (error) {
    result = (error, replay);
  } on BookChapterPageException catch (error) {
    result = error;
  } on FormatException catch (error) {
    result = FormatException(error.message);
  } on Object {
    result = const FormatException('Legado 规则无法解析此页面');
  }
  Isolate.exit(port, result);
}

final class _LegadoEvaluation {
  _LegadoEvaluation(
    this.job,
    (String, String) table,
    LegadoScriptCodec codec,
    LegadoCacheFrame? cache,
    ({bool zip, bool fonts, Map<String, String>? webRules}) access,
    LegadoReplay replay,
  ) : source = job.source,
      rules = job.source.legado!.evaluationRules,
      evaluator = LegadoRules(
        job.source,
        job.uri,
        job.input,
        han: table == ('', '') ? null : LegadoHanText(table),
        codec: codec,
        replay: replay,
        zip: access.zip ? LegadoZip() : null,
        fonts: access.fonts ? LegadoFonts() : null,
        webRuleResources: access.webRules,
        cache: cache,
        chapterContent:
            job.operation == LegadoOperation.content ||
            job.operation == LegadoOperation.subContent ||
            job.operation == LegadoOperation.contentTitle,
        key: job.query,
        page: job.page,
        book: job.book,
        tocUri: job.tocUri,
        nextUri: job.nextUri,
        chapter: job.chapter,
        documents: job.documents,
        variables: job.variables,
        catalogVariables: job.catalogVariables,
        listLimit: job.operation == LegadoOperation.toc
            ? bookTransferCatalogLimit + 1
            : job.operation == LegadoOperation.articles
            ? 5001
            : 5000,
      );

  final LegadoJob job;
  final BookSource source;
  final Map<String, String> rules;
  final LegadoRules evaluator;

  LegadoPage run() => switch (job.operation) {
    LegadoOperation.renderPage => _renderPage(),
    LegadoOperation.sourceHeaders => _sourceHeaders(),
    LegadoOperation.responseBody => _responseBody(),
    LegadoOperation.address => _address(),
    LegadoOperation.discovery => _explore(),
    LegadoOperation.matchBookUrl => _matchBookUrl(),
    LegadoOperation.details => _detailBook(),
    LegadoOperation.downloads => _downloads(),
    LegadoOperation.books => _books(),
    LegadoOperation.preUpdate => _preUpdate(),
    LegadoOperation.toc => _toc(),
    LegadoOperation.formatToc => LegadoPage(
      chapters: formatLegadoTitles(
        job.chapters,
        rules['formatJs'] ?? '',
        headings: job.headings,
        reverse: job.reverseToc,
      ),
    ),
    LegadoOperation.contentBatch => _batch(),
    LegadoOperation.content => _content(),
    LegadoOperation.subContent => _supplement(),
    LegadoOperation.contentTitle => LegadoPage(
      content: bookLabel(
        _optional(
          'contentTitle',
          evaluator.root,
          single: true,
        ).replaceFirst(RegExp(r'(?:data|https?):[\s\S]+$'), ''),
      ),
    ),
    LegadoOperation.cleanContent => LegadoPage(
      content: _cleanContent(job.cleanupText ?? job.input),
    ),
    LegadoOperation.articles => _articles(),
    LegadoOperation.audio => _audio(),
    LegadoOperation.images => _images(),
  };

  LegadoPage _renderPage() {
    try {
      return LegadoPage(
        content: renderLegadoPage(
          job.uri,
          job.input,
          job.web!,
          job.documents,
          redirect: job.address,
          target: job.webTarget,
          rules: rules,
          replay: evaluator.replay,
        ),
      );
    } on LegadoResourceMatch catch (match) {
      // The outer client must revalidate a match before giving it to a rule.
      return LegadoPage(links: [match.url]);
    }
  }

  LegadoPage _sourceHeaders() {
    final code = source.legado!.headerScript;
    if (code.isEmpty || source.kind != BookKind.text) return const LegadoPage();
    final value = evaluator.script(code, '');
    if (value is String && value.length > 65536 ||
        value is Map && value.length > 128) {
      return const LegadoPage();
    }
    final headers = Map.of(legadoHeaders(value, source.endpoint))
      ..removeWhere((_, text) => RegExp(r'[^\x20-\x7e]').hasMatch(text));
    return LegadoPage(headers: headers);
  }

  LegadoPage _explore() {
    final raw = evaluator.elements(job.address, job.input);
    final cache = source.legado!.usesExploreChoices ? evaluator.cache : null;
    if (cache == null) return LegadoPage(categories: legadoCategories(raw));
    final info = cache.info;
    final choices = <String, LegadoExploreChoice>{};
    final categories = legadoCategories(
      raw,
      onChoice: (item) {
        if (choices.length >= 16) return;
        final choice = LegadoExploreChoice.parse(item, info);
        if (choice != null) choices[choice.title] = choice;
      },
    );
    final defaults = cache.saveChoices({
      for (final option in choices.values) option.title: option.selected,
    });
    return LegadoPage(
      categories: categories,
      choices: choices.values.toList(),
      refreshExplore: defaults || cache.refreshExplore,
    );
  }

  LegadoPage _matchBookUrl() {
    final expression = RegExp(source.legado!.bookUrlPattern);
    bool matches(Uri uri) {
      final value = '$uri';
      final match = expression.matchAsPrefix(value);
      return match?.end == value.length;
    }

    return LegadoPage(
      matches:
          matches(job.uri) ||
          matches(job.uri.replace(scheme: 'http', port: 80)),
    );
  }

  LegadoPage _responseBody() {
    if (!declaredLegadoUrlScript(source, 'bodyJs', job.address)) {
      throw const FormatException('响应脚本未在书源中声明');
    }
    final value = evaluator.script(job.address, job.input);
    if (value == null) throw const FormatException('响应脚本未返回内容');
    return LegadoPage(
      content: value is String ? value : jsonEncode(value),
      catalogVariables: evaluator.catalogSnapshot(),
      variables: evaluator.snapshot(),
    );
  }

  String? _rewrite(String code, String address) {
    final value = evaluator.script(code, address);
    if (value == null) return null;
    if (value is! String) throw const FormatException('请求脚本没有返回地址');
    return value;
  }

  bool _urlScript(String value) =>
      source.kind == BookKind.text &&
      source.legado!.usesUrlScripts &&
      LegadoSource.declaresUrlScript(value);

  LegadoPage _address() {
    var address = job.address;
    Object? result = address;
    var start = 0;
    final blocks = RegExp(
      r'<js>(.*?)</js>|@js:(.*)$',
      caseSensitive: false,
      dotAll: true,
    );
    for (final match in blocks.allMatches(address)) {
      final prefix = address.substring(start, match.start).trim();
      if (prefix.isNotEmpty) {
        result = prefix.replaceAll('@result', result.toString());
      }
      result = evaluator.script((match[1] ?? match[2]!).trim(), result);
      start = match.end;
    }
    if (start > 0 && start < address.length) {
      final tail = address.substring(start).trim();
      if (tail.isNotEmpty) {
        result = tail.replaceAll('@result', result.toString());
      }
    }
    final values = result is List ? result : [result];
    final links = <String>[];
    for (final item in values.take(80)) {
      final value = item is Map ? item['url'] : item;
      if (value is! String || value.isEmpty) continue;
      if (!needsLegadoExpression(value) && !_urlScript(value)) {
        links.add(value);
        continue;
      }
      String evaluate(String expression) {
        if (expression == 'source.getKey()' ||
            expression == 'source.key' ||
            expression == 'source.bookSourceUrl') {
          return source.endpoint.toString();
        }
        final output = evaluator.script(expression, job.query);
        if (output == null) return '';
        if (output is! String && output is! num && output is! bool) {
          throw const FormatException('书源地址表达式没有返回文本');
        }
        if (output.toString().length > 4096) {
          throw const FormatException('书源地址表达式超长');
        }
        return output.toString();
      }

      final request =
          source.declaredLegadoSearch != null &&
              job.address == source.legado!.search
          ? LegadoSearchSession(source, null).parse(
              value,
              job.query,
              job.page,
              evaluate: evaluate,
              rewrite: _rewrite,
            )
          : LegadoRequest.parse(
              source,
              job.uri,
              value,
              key: job.query,
              page: job.page,
              evaluate: evaluate,
              rewrite: _rewrite,
            );
      links.add(request.targetKey);
    }
    return LegadoPage(links: links, variables: evaluator.snapshot());
  }

  LegadoPage _books() {
    final root = evaluator.root;
    final prefix = job.discovery && (rules['exploreList'] ?? '').isNotEmpty
        ? 'explore'
        : 'search';
    final pattern = source.legado!.bookUrlPattern;
    final externalSearch =
        !job.discovery && job.uri.origin != source.endpoint.origin;
    if (!job.discovery &&
        !externalSearch &&
        pattern.isNotEmpty &&
        _matchBookUrl().matches) {
      return _detailBook();
    }
    final selector = rules['${prefix}List'] ?? '';
    final rows = evaluator.elements(
      selector.replaceFirst(RegExp(r'^[-+]'), ''),
      root,
    );
    if (rows.isEmpty) {
      return !externalSearch && pattern.isEmpty
          ? _detailBook()
          : const LegadoPage();
    }
    final result = <String, Book>{};
    if (source.kind == BookKind.text &&
        source.legado!.listRequests.contains(prefix)) {
      _rowRequests = <String>{};
    }
    void collect(Object? row) {
      final name = bookLabel(_field('${prefix}Title', row));
      if (name.isEmpty) return;
      final fields = _bookFields(prefix, row, name);
      final linkRule = '${prefix}Link';
      final declared = (rules[linkRule] ?? '').isNotEmpty;
      var link = declared ? _link(linkRule, row) : '';
      if (link.isEmpty) {
        // An exact search hit can contain the book itself instead of a link.
        // Do not turn unrelated list rows or a search-only host into a book.
        final textSearch = !job.discovery && source.kind == BookKind.text;
        if (externalSearch || (textSearch ? rows.length != 1 : declared)) {
          return;
        }
        link = job.address.isEmpty ? '${job.uri}' : job.address;
      }
      // The search-only site cannot become a reading endpoint. Interpret
      // relative book links at the original source, validate all absolutes.
      final request = _request(
        link,
        base: externalSearch ? source.endpoint : null,
      );
      if (request == null) return;
      result.putIfAbsent(
        request.targetKey,
        () => Book(
          source.id,
          source.kind,
          fields.title,
          fields.author,
          request.uri,
          alternateLabels: fields.originalLabels,
          request: request.reference,
          description: fields.description,
          cover: fields.cover,
          category: fields.category,
          legadoKinds: fields.kinds,
          wordCount: fields.wordCount,
          latestChapter: fields.latest,
          updatedLabel: fields.updated,
          rankLabel: fields.rank,
          variables: evaluator.snapshot(),
        ),
      );
    }

    for (final row in evaluator.rows(rows)) {
      try {
        collect(row);
      } on LegadoNeedsDocument catch (pending) {
        // Title or link depends on a missing document. A failed lookup
        // cannot create a book pointing back to the search endpoint.
        if (!_requestRow(pending)) rethrow;
      }
    }
    final lookups = _rowRequests;
    _rowRequests = null;
    if (lookups != null && lookups.isNotEmpty) {
      throw LegadoNeedsDocument(lookups.first, 'list', lookups.toList());
    }
    return LegadoPage(
      books: selector.startsWith('-')
          ? result.values.toList().reversed.toList()
          : result.values.toList(),
      links: job.discovery ? _links('nextExplore', root) : const [],
      // rows() restores the page variables, excluding per-book writes.
      variables:
          (job.discovery
              ? source.legado!.sharesExplore
              : source.legado!.sharesSearchList)
          ? evaluator.snapshot()
          : const {},
    );
  }

  Set<String>? _rowRequests;

  // Collect a page in one pass. Replaying one row at a time both exhausts
  // the generic script limit and reevaluates all earlier rows repeatedly.
  bool _requestRow(LegadoNeedsDocument pending) {
    final queue = _rowRequests;
    if (queue == null || pending.mode != 'ajax' || pending.batch.isNotEmpty) {
      return false;
    }
    final address = pending.address;
    final budget =
        int.tryParse(job.documents[LegadoNeedsDocument.listBudget] ?? '') ?? 0;
    if (address.isNotEmpty &&
        address.length <= 4096 &&
        queue.length < budget &&
        !job.documents.containsKey(pending.skipped)) {
      queue.add(address);
    }
    return true;
  }

  // BookHelp.formatBookName / formatBookAuthor. Keep the original labels
  // alongside normalized values for the reader's content filters.
  static final _byline = RegExp(r'\s+作\s*者.*|\s+\S+\s+著');
  static final _author = RegExp(r'^\s*作\s*者[:：\s]+|\s+著');

  // Evaluate in source order, so bookUrl and tocUrl see earlier bindings.
  ({
    String title,
    String originalLabels,
    String author,
    String category,
    List<String> kinds,
    String wordCount,
    String latest,
    String description,
    String cover,
    String updated,
    String rank,
  })
  _bookFields(String prefix, Object? row, String name) {
    final info = prefix == 'info';
    final canRename =
        !info ||
        job.book == null ||
        source.legado!.chapterFields['infoCanRename'] == '1';
    final fields = evaluator.bookFields;
    String bind(String key, String value) {
      if (value.isNotEmpty &&
          (canRename ||
              (key != 'name' && key != 'author') ||
              fields[key]!.isEmpty)) {
        fields[key] = value;
      }
      return value;
    }

    String label(String suffix, [int max = 160]) =>
        bookLabel(_optional('$prefix$suffix', row), max);

    final text = source.kind == BookKind.text;
    final novel = text && source.format == BookFormat.html;
    final title = bind(
      'name',
      novel ? name.replaceAll(_byline, '').trim() : name,
    );
    final rawAuthor = _optional('${prefix}Author', row);
    final author = bind(
      'author',
      bookLabel(
        novel
            ? rawAuthor.replaceAll(_author, '')
            : rawAuthor.replaceFirst(RegExp(r'^作\s*者\s*[:：]\s*'), ''),
      ),
    );
    final originalLabels = novel
        ? [
            if (title != name) name,
            if (author != bookLabel(rawAuthor)) bookLabel(rawAuthor),
          ].join(' · ')
        : '';
    final kinds = text
        ? _kinds(rules['${prefix}Category'] ?? '', row)
        : const <String>[];
    final category = text ? kinds.join(' ') : label('Category');
    bind('kind', text ? kinds.join(',') : category);
    final wordCount = label('WordCount');
    bind('wordCount', text ? legadoWordCount(wordCount) : wordCount);
    final latest = bind('latestChapterTitle', label('Latest'));
    final rawIntro = _optional('${prefix}Description', row);
    final description = bind(
      'intro',
      bookLabel(text ? _intro(rawIntro) : rawIntro, info ? 4000 : 600),
    );
    final cover = bind(
      'coverUrl',
      bookCoverAddress(job.uri, _optional('${prefix}Cover', row, single: true)),
    );
    return (
      title: title,
      originalLabels: originalLabels,
      author: author,
      category: category,
      kinds: kinds.length > 1 ? kinds : const [],
      wordCount: wordCount,
      latest: latest,
      description: description,
      cover: cover,
      updated: label('Updated'),
      rank: info ? '' : label('Rank'),
    );
  }

  // Book labels are single-line in this reader. Strip markup before
  // truncation, retaining a single boundary between paragraphs.
  String _intro(String value) {
    if (value.isEmpty) return '';
    var text = value.replaceAll(RegExp(r'\\r\\n|\\[rn]'), '\n');
    if (RegExp(r'<[/!]?[a-zA-Z]|&(?:#\d+|\w+);').hasMatch(text)) {
      text = plainBookText(parseBookHtml(text), limit: 8192);
    }
    return text
        .replaceAll(RegExp('[\u2009\u200c\u200d]'), '')
        .replaceAll(RegExp(r'[\s\u00a0\u2002\u2003]+'), ' ')
        .trim();
  }

  List<String> _kinds(String rule, Object? row) {
    if (rule.isEmpty) return const [];
    try {
      final value = evaluator.field(rule, row, stringList: true);
      // Limit the entire label, not each part independently.
      final labels = <String>[];
      var remaining = 160;
      for (final line in value.split('\n')) {
        final label = bookLabel(line, remaining).trimRight();
        if (label.isEmpty) continue;
        labels.add(label);
        remaining -= label.length + 1;
        if (remaining <= 0) break;
      }
      return List.unmodifiable(labels);
    } on LegadoNeedsDocument catch (pending) {
      if (!_requestRow(pending)) rethrow;
      return const [];
    } on FormatException {
      return const [];
    }
  }

  LegadoPage _downloads() {
    if (source.legado!.fileIndex) return _fileIndex();
    final rule = rules['downloadUrls'] ?? '';
    if (rule.isEmpty) return const LegadoPage();
    final row = _details(evaluator.root);
    _bookFields('info', row, bookLabel(_optional('infoTitle', row)));
    return LegadoPage(links: evaluator.fileLinks(rule, row).take(256).toList());
  }

  // The same chapter URL rule can yield alternate files for a single
  // book. Do not expose those links as saved text chapters.
  LegadoPage _fileIndex() {
    final root = evaluator.root;
    if (job.page == 1) {
      final row = _details(root);
      _bookFields('info', row, bookLabel(_optional('infoTitle', row)));
      final address = _link('toc', row, fallback: false);
      if (address.isNotEmpty && job.uri.resolve(address) != job.uri) {
        return LegadoPage(
          separateToc: true,
          links: [address],
          variables: evaluator.snapshot(),
        );
      }
    }
    final rule = rules['chapters']!;
    final selector = rule.replaceFirst(RegExp(r'^[+-]'), '');
    final items = evaluator.elements(selector, root);
    if (items.length > 256) throw const FormatException('下载列表超过 256 项');
    final links = <String>[];
    for (final row in evaluator.rows(items)) {
      final name = _optional('chapterTitle', row, single: true);
      evaluator.chapterFields['title'] = name;
      if (_flag('chapterVip', row) ||
          _flag('chapterPaid', row) ||
          _flag('chapterVolume', row)) {
        continue;
      }
      final address = _link('chapterUrl', row, fallback: false);
      if (address.isNotEmpty) links.add(address);
    }
    return LegadoPage(
      links: rule.startsWith('-') ? links.reversed.toList() : links,
    );
  }

  LegadoPage _detailBook() {
    final row = _details(evaluator.root);
    final title = bookLabel(_optional('infoTitle', row));
    if (title.isEmpty && job.book == null && !source.legado!.directOnly) {
      return const LegadoPage();
    }
    final fields = _bookFields('info', row, title);
    final resolveToc = job.documents.containsKey('\x00resolveToc');
    return LegadoPage(
      links: [if (resolveToc) _link('toc', row, fallback: false)],
      books: [
        Book(
          source.id,
          source.kind,
          fields.title.isEmpty
              ? (job.book?.title ?? source.name)
              : fields.title,
          fields.author,
          source.requestTarget(job.uri),
          alternateLabels: fields.originalLabels,
          request: job.address,
          description: fields.description,
          cover: fields.cover,
          category: fields.category,
          legadoKinds: fields.kinds,
          wordCount: fields.wordCount,
          latestChapter: fields.latest,
          updatedLabel: fields.updated,
          variables: evaluator.snapshot(),
        ),
      ],
    );
  }

  bool get _needsInfo {
    final writes = RegExp(
      r'@put:|\.\s*(?:put|putMemory|putFile|putVariable|setVariable|putCustomVariable|upCustomIntro|setCustomIntro)\s*\(',
      caseSensitive: false,
    );
    final readsBook = RegExp(
      r'\bbook\s*\.|@get:\{bookName\}|\bget\s*\(\s*["\x27]bookName',
    );
    for (final entry in rules.entries) {
      if (entry.key.startsWith('info') && entry.key != 'infoInit') {
        if (writes.hasMatch(entry.value) ||
            (!job.variables.containsKey('book.reverseToc') &&
                RegExp(
                  r'\bbook\s*\.\s*setReverseToc\s*\(',
                ).hasMatch(entry.value))) {
          return true;
        }
      } else if ((entry.key == 'toc' ||
              entry.key == 'preUpdateJs' ||
              entry.key.startsWith('chapter') ||
              entry.key == 'nextToc') &&
          readsBook.hasMatch(entry.value)) {
        return true;
      }
    }
    return false;
  }

  // Legado treats the catalogue page as a chapter when the rule has no
  // chapter address. Keep its request options only at the original URL.
  String _catalogTarget() {
    final original = job.address.isNotEmpty
        ? job.address
        : job.page == 1
        ? job.documents['\x00locatedRequest'] ?? job.book?.request ?? ''
        : '';
    return original.isNotEmpty &&
            legadoAddressPart(original) == job.uri.toString()
        ? original
        : job.uri.toString();
  }

  static final _chapterLink = RegExp(
    r'^(?:[a-z][\w+.-]*:|[/#?]|\.{1,2}/)|^[^:/\s]+[./][^/\s]',
    caseSensitive: false,
  );

  String _chapterTarget(Object? row, int count, String link) {
    final explicit = (rules['chapterUrl'] ?? '').isNotEmpty;
    if (source.kind != BookKind.text ||
        source.format != BookFormat.html ||
        source.legado!.chapterSite != null ||
        (rules['content'] ?? '').isEmpty) {
      if (!explicit &&
          link.isEmpty &&
          job.page == 1 &&
          count == 1 &&
          row is dom.Element &&
          row.localName == 'body') {
        return job.book?.request.isNotEmpty == true
            ? job.book!.request
            : job.uri.toString();
      }
      return link;
    }
    // A script can produce a list of titles. A bare title is not a
    // relative URL. Keep implicit anchor hrefs and actual URL lists.
    if (link.isEmpty ||
        (!explicit && row is String && !_chapterLink.hasMatch(link))) {
      return _catalogTarget();
    }
    return link;
  }

  void _runPreUpdate(Object? root) {
    final pre = rules['preUpdateJs'] ?? '';
    if (pre.isEmpty) return;
    if (legadoScriptMarker.hasMatch(pre)) {
      evaluator.field(pre, root);
    } else {
      evaluator.script(pre, root);
    }
  }

  LegadoPage _preUpdate() {
    _runPreUpdate(evaluator.root);
    return LegadoPage(variables: evaluator.snapshot());
  }

  LegadoPage _toc() {
    final root = evaluator.root;
    final resolved = job.documents['\x00resolvedToc'];
    var toc = resolved ?? '';
    if (resolved == null && job.page == 1 && job.address.isEmpty) {
      final info = _details(root);
      if (source.kind == BookKind.text) {
        // Direct downloads can enter the catalog without opening details.
        if (_needsInfo) {
          _bookFields('info', info, bookLabel(_optional('infoTitle', info)));
        }
        if (source.format != BookFormat.html || !source.legado!.rechecksBook) {
          _runPreUpdate(root);
        }
      }
      toc = _link('toc', info, fallback: false);
    }
    final tocRequest = toc.isEmpty
        ? null
        : LegadoRequest.parse(source, job.uri, toc, rewrite: _rewrite);
    if (tocRequest != null &&
        (tocRequest.uri != job.uri ||
            (tocRequest.reference.isNotEmpty &&
                tocRequest.reference !=
                    (job.documents['\x00locatedRequest'] ??
                        job.book?.request)))) {
      return LegadoPage(
        links: [tocRequest.targetKey],
        separateToc: true,
        variables: evaluator.snapshot(),
      );
    }
    var selector = rules['chapters'] ?? '';
    if (selector.isEmpty &&
        job.book != null &&
        (rules['content'] ?? '').isNotEmpty) {
      final book = job.book!;
      final page =
          source.kind == BookKind.text && source.legado!.chapterSite == null
          ? _request(_catalogTarget())
          : null;
      return LegadoPage(
        chapters: [
          BookChapter(
            book.title,
            job.uri,
            variables: evaluator.snapshot(delta: true),
            request:
                page?.reference ?? (job.uri == book.uri ? book.request : ''),
          ),
        ],
      );
    }
    final reverse = selector.startsWith('-');
    if (reverse || selector.startsWith('+')) selector = selector.substring(1);
    final rows = evaluator.elements(selector, root);
    if (rows.length > bookTransferCatalogLimit) {
      throw const FormatException('单页目录超过 $bookTransferCatalogLimit 项，未完整加载');
    }
    final next = job.getNextPage ? _links('nextToc', root) : const <String>[];
    final text = source.kind == BookKind.text;
    final result = LegadoCatalog(keepLast: text && !reverse);
    var volume = job.volume;

    for (final (number, row)
        in evaluator.rows(rows, chapterRows: true).indexed) {
      final title = bookLabel(_field('chapterTitle', row));
      if (title.isEmpty) continue;
      final fields = evaluator.chapterFields;
      fields['title'] = title;
      final link = _link('chapterUrl', row);
      LegadoRequest? resolve() => _request(
        _chapterTarget(row, rows.length, link),
        media:
            source.kind == BookKind.audio && (rules['content'] ?? '').isEmpty,
        comicChapter: source.kind == BookKind.comic,
        separateChapter: source.legado!.chapterSite != null,
      );
      // An empty heading URL must remain empty until isVolume has run.
      // In particular, do not apply the single-page fallback or URL scripts
      // to a row that will never be downloaded.
      final classify = text && (rules['chapterVolume'] ?? '').isNotEmpty;
      final initial = classify ? null : resolve();
      fields['url'] = classify ? link : initial?.uri.toString() ?? '';
      final updated = bookLabel(_optional('chapterUpdated', row));
      fields['tag'] = updated;
      final marker = _optional('chapterVolume', row);
      if (text
          ? legadoChapterFlag(marker)
          : const {'true', '1', 'yes'}.contains(marker.toLowerCase())) {
        volume = title;
        if (text) {
          final url = link.isEmpty ? '$title$number' : link;
          fields['isVolume'] = true;
          fields['url'] = url;
          final vip = _flag('chapterVip', row);
          fields['isVip'] = vip;
          result.volume(
            LegadoVolume(title, url, updated, vip, _flag('chapterPaid', row)),
          );
        }
        continue;
      }
      final request = classify ? resolve() : initial;
      fields['url'] = request?.uri.toString() ?? '';
      if (request == null) {
        // Volume headings may omit their ID. A missing real chapter must
        // not silently truncate a catalogue used for a full download.
        if (source.legado!.chapterSite != null) {
          throw const FormatException('目录包含不符合正文站路径的章节，未完整加载');
        }
        continue;
      }
      final vip = _flag('chapterVip', row);
      fields['isVip'] = vip;
      final paid = _flag('chapterPaid', row);
      result.chapter(
        BookChapter(
          title,
          request.uri,
          request: request.reference,
          volume: volume,
          isVip: vip,
          isPaid: paid,
          updatedLabel: updated,
          variables: evaluator.snapshot(delta: true),
          catalogVariables: evaluator.catalogSnapshot(),
        ),
        key: request.targetKey,
      );
    }
    final page = result.ordered();
    return LegadoPage(
      chapters: page.chapters,
      headings: page.headings,
      links: next,
      lastVolume: volume,
      variables: evaluator.snapshot(),
    );
  }

  LegadoPage _articles() {
    final root = evaluator.root;
    final result = <String, BookChapter>{};
    final rule = rules['articles'] ?? '';
    final rows = evaluator.elements(
      rule.replaceFirst(RegExp(r'^[-+]'), ''),
      root,
    );
    if (rows.length > 5000) throw const FormatException('订阅单页超过 5000 篇，未完整加载');
    final paging = rules['nextArticles']?.toUpperCase() == 'PAGE';
    final next = paging ? const <String>[] : _links('nextArticles', root);
    for (final row in evaluator.rows(rows)) {
      final title = bookLabel(_field('articleTitle', row));
      if (title.isEmpty) continue;
      final date = bookLabel(_optional('articleDate', row));
      final media =
          source.kind == BookKind.audio && (rules['content'] ?? '').isEmpty;
      final summary = source.kind == BookKind.text
          ? _optional('articleDescription', row, long: true)
          : '';
      final description = (rules['content'] ?? '').isEmpty ? summary : '';
      final link = _link('articleLink', row);
      final request = _request(
        link,
        media: media,
        comicChapter: source.kind == BookKind.comic,
      );
      // Text-only feeds may provide the whole article without a hyperlink.
      // A local fragment identifies the row without manufacturing a new URL.
      if (request == null && (link.isNotEmpty || description.isEmpty)) continue;
      final uri =
          request?.uri ??
          (job.book?.uri ?? job.uri).replace(
            fragment: stableId('$title\n$date\n$description'),
          );
      result.putIfAbsent(
        request?.targetKey ?? uri.toString(),
        () => BookChapter(
          title,
          uri,
          body: description,
          request: request?.reference ?? '',
          updatedLabel: date,
          variables: evaluator.snapshot(delta: true),
        ),
      );
    }
    final articles = result.isEmpty
        ? publishedSubscription(source, job.uri, root, job.input)
        : result.values.toList();
    return LegadoPage(
      chapters: rule.startsWith('-') ? articles.reversed.toList() : articles,
      links: next,
      variables: evaluator.snapshot(),
    );
  }

  LegadoPage _batch() {
    final batch = LegadoContentBatch(job.uri, job.chapters);
    evaluator.script(
      legadoBatchScript(rules['contentBatch'] ?? ''),
      batch.rows,
      batch: batch,
    );
    final bodies = <String, String>{};
    var total = 0;
    for (final item in job.chapters) {
      final body = batch.saved[item.id];
      if (body == null) continue;
      try {
        final part = LegadoRules(
          source,
          item.uri,
          body,
          book: job.book,
          chapter: item,
          han: evaluator.han,
          replay: evaluator.replay,
          cache: evaluator.cache,
          fonts: evaluator.fonts,
          zip: evaluator.zip,
          documents: job.documents,
        );
        final clean = _cleanContent(body, part);
        if (clean.isEmpty || clean.length > BookChapterPages.maxLength) {
          continue;
        }
        total += clean.length;
        if (total > LegadoContentBatch.maxCharacters) break;
        bodies[item.id] = clean;
      } on FormatException {
        // A bad per-chapter replacement can still use ordinary extraction.
        continue;
      }
    }
    return LegadoPage(batchContent: bodies);
  }

  late final _pictures = LegadoIllustrations(source, job.uri);

  LegadoPage _supplement() {
    final body = evaluator.field(
      rules['subContent'] ?? '',
      evaluator.root,
      long: true,
      image: job.keepImages ? _pictures.image : null,
    );
    return LegadoPage(
      content: body,
      illustrations: job.keepImages ? _pictures.addresses : const [],
      catalogVariables: evaluator.catalogSnapshot(),
      variables: evaluator.snapshot(),
    );
  }

  LegadoPage _content() {
    final root = evaluator.root;
    final rule = rules['content'] ?? '';
    if (rule.isEmpty && isWikiArticle(source, job.uri)) {
      return LegadoPage(content: publicWikiText(job.uri, job.input));
    }
    final body = evaluator.field(
      rule,
      root,
      long: true,
      image: job.keepImages ? _pictures.image : null,
    );
    final links = job.getNextPage
        ? _links('nextContent', root)
        : const <String>[];
    final content =
        job.page == 1 && links.isEmpty && !source.hasLegadoSupplement
        ? _cleanContent(body)
        : body;
    if (content.isEmpty &&
        evaluator
            .elements(rule.replaceFirst(RegExp(r'@(?:text|html)$'), ''), root)
            .whereType<dom.Element>()
            .any(
              (node) =>
                  node.localName == 'img' || node.querySelector('img') != null,
            )) {
      throw const FormatException('章节仅提供图片，文本阅读器无法打开');
    }
    return LegadoPage(
      content: content,
      illustrations: job.keepImages ? _pictures.addresses : const [],
      links: links,
      catalogVariables: evaluator.catalogSnapshot(),
      variables: evaluator.snapshot(),
    );
  }

  String _cleanContent(String body, [LegadoRules? context]) {
    final parser = context ?? evaluator;
    final rule = rules['replaceContent'] ?? '';
    if (legadoFieldMarker.hasMatch(rule)) {
      return parser.field(
        rule,
        body,
        // AnalyzeRule keeps the first response as src, while result is
        // the extracted (and possibly paginated) chapter body.
        sourceRow: parser.root,
        long: true,
        image: job.keepImages
            ? LegadoIllustrations(source, job.uri).image
            : null,
      );
    }
    return parser.cleanContent(body, rule);
  }

  LegadoPage _audio() {
    final link = evaluator.field(
      rules['content'] ?? '',
      evaluator.root,
      single: true,
    );
    final request = _request(link, media: true);
    return LegadoPage(links: [if (request != null) request.uri.toString()]);
  }

  LegadoPage _images() {
    final rule = rules['content'] ?? '';
    if (rule.isEmpty) return const LegadoPage();
    final addresses = <Uri, String>{};
    void add(String? value) {
      final address = value?.trim() ?? '';
      if (address.isEmpty) return;
      try {
        final uri = source.resolve(job.uri, address, media: true);
        addresses.putIfAbsent(uri, () => address);
      } on FormatException {
        return;
      }
      if (addresses.length > BookResourceLimits.chapterImages) {
        throw const FormatException('章节图片数量超过限制，未完整获取');
      }
    }

    void addElement(dom.Element element) {
      final images = element.localName == 'img'
          ? [element]
          : element.querySelectorAll('img');
      for (final image in images) {
        add(
          image.attributes['data-src'] ??
              image.attributes['data-lazy-src'] ??
              image.attributes['data-echo'] ??
              image.attributes['data-original'] ??
              image.attributes['src'],
        );
      }
    }

    void addValue(Object? value) {
      if (value is dom.Element) {
        addElement(value);
      } else if (value is String) {
        final trimmed = value.trim();
        if (trimmed.startsWith('[')) {
          Object? decoded;
          try {
            decoded = jsonDecode(trimmed);
          } on FormatException {
            // Continue with HTML or a direct media address.
          }
          if (decoded is List) {
            for (final item in decoded.whereType<String>()) {
              add(item);
            }
            return;
          }
        }
        if (trimmed.contains('<img')) {
          for (final image in parseBookHtml(trimmed).querySelectorAll('img')) {
            addElement(image);
          }
        } else {
          for (final line in trimmed.split(RegExp(r'[\r\n]+'))) {
            add(line);
          }
        }
      }
    }

    final selectorRule = splitLegadoRule(rule, '##').first.trim();
    if (selectorRule.endsWith('@html') || selectorRule.endsWith('@all')) {
      final selector = selectorRule.substring(0, selectorRule.lastIndexOf('@'));
      final hasReplacement = splitLegadoRule(rule, '##').length > 1;
      for (final element in evaluator.elements(selector, evaluator.root)) {
        if (element is dom.Element &&
            (!hasReplacement || element.localName == 'img')) {
          addElement(element);
        }
      }
    }

    for (final value in evaluator.rawValues(rule, evaluator.root)) {
      addValue(value);
    }
    return LegadoPage(
      links: addresses.values.toList(),
      nextContentLinks: _links('nextContent', evaluator.root),
    );
  }

  Object? _details(Object? root) =>
      evaluator.detailScope(rules['infoInit'] ?? '', root);

  bool _flag(String field, Object? row) =>
      source.kind == BookKind.text && legadoChapterFlag(_optional(field, row));

  String _field(
    String name,
    Object? value, {
    bool long = false,
    bool single = false,
  }) => evaluator.field(rules[name] ?? '', value, long: long, single: single);

  String _optional(
    String name,
    Object? value, {
    bool long = false,
    bool single = false,
  }) {
    try {
      return _field(name, value, long: long, single: single);
    } on LegadoNeedsDocument catch (pending) {
      if (name.startsWith('info') &&
          job.documents.containsKey(pending.skipped)) {
        return '';
      }
      if (!_requestRow(pending)) rethrow;
      return '';
    } on FormatException {
      return '';
    }
  }

  String _link(String name, Object? value, {bool fallback = true}) {
    final rule = rules[name] ?? '';
    if (rule.isNotEmpty) return evaluator.field(rule, value, single: true);
    if (!fallback) return '';
    if (value is dom.Element) return value.attributes['href'] ?? '';
    return value is String ? value : '';
  }

  List<String> _links(String name, Object? value) {
    final links = _rawLinks(name, value);
    if (source.kind != BookKind.text || !source.legado!.usesUrlScripts) {
      return links;
    }
    return [
      for (final link in links)
        _urlScript(link)
            ? LegadoRequest.parse(
                source,
                job.uri,
                link,
                page: job.page + 1,
                rewrite: _rewrite,
              ).targetKey
            : link,
    ];
  }

  List<String> _rawLinks(String name, Object? value) {
    final rule = rules[name] ?? '';
    if (rule.isEmpty) return const [];
    final document = value is dom.Document
        ? evaluator.navigation(
            pageRule: name == 'nextToc' || name == 'nextContent' ? rule : '',
            chapterPage:
                name == 'nextContent' &&
                job.operation == LegadoOperation.content,
          )
        : value;
    if (name == 'nextContent' && job.operation == LegadoOperation.content) {
      return evaluator.chapterLinks(rule, document);
    }
    if (name == 'nextToc' && source.kind == BookKind.text) {
      return evaluator.catalogLinks(rule, document);
    }
    if (name == 'nextToc' || name == 'nextArticles') {
      // Ordinary fields are limited to 4096 characters and twelve links.
      // A directory page may instead list every page of a long novel.
      return evaluator
          .rawValues(rule, document)
          .whereType<String>()
          .expand((value) => value.split('\n'))
          .map((value) => value.trim())
          .where((value) => value.isNotEmpty)
          .toSet()
          .toList();
    }
    return evaluator
        .field(rule, document)
        .split('\n')
        .where((item) => item.isNotEmpty)
        .take(12)
        .toList();
  }

  LegadoRequest? _request(
    String value, {
    bool media = false,
    bool comicChapter = false,
    bool separateChapter = false,
    Uri? base,
  }) {
    if (value.isEmpty) return null;
    try {
      if (separateChapter) return LegadoRequest.chapter(source, value);
      return LegadoRequest.parse(
        source,
        base ?? job.uri,
        value,
        rewrite: _rewrite,
        key: job.query,
        page: job.page,
        media:
            media ||
            (comicChapter &&
                isBookImageAddress(job.uri.resolve(legadoAddressPart(value)))),
      );
    } on FormatException {
      return null;
    }
  }
}
