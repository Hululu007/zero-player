part of 'book_sources_page.dart';

List<String> legadoReviewReasons(BookSourceEntry entry) {
  final source = entry.source;
  if (source.kind != BookKind.text || source.legado == null) return const [];
  return [
    if (bookSourceHasHistoricalAmsiClue(source)) '首页曾触发系统防护提示',
    if (bookSourceHasDynamicCode(source)) '规则会动态执行代码',
    ...source.legado!.cautions,
    if (source.legado!.chapterSite case final site?)
      '在 ${source.declaredLegadoSearch!.host} 的指定路径搜索书名，从 ${source.endpoint.host} 获取详情和目录。'
          '正文只从 ${site.origin.host} 的指定路径读取，不会转发书源请求头或跟随跳转。'
    else if (source.alternateLegadoSearch case final url?)
      '在 ${url.host} 的指定路径搜索书名。书籍详情、目录和正文从 ${source.endpoint.host} 获取。',
    if (entry.health.isNotEmpty && !entry.health.startsWith('可用')) '上次检测未通过',
  ];
}

extension _LegadoSourceReview on _BookSourcesPageState {
  Future<void> _showSourceInfo(BookSourceEntry entry, String details) async {
    final rule = await BookRequestLimits.of(
      _services.books.client.network,
    ).learned(entry.source);
    if (!mounted) return;
    if (rule != null) {
      final until = rule.until;
      details = [
        details,
        '网站曾限制请求频率，已自动将请求间隔调至至少 ${rule.spacing} 毫秒。连续 7 天未再限流后恢复原规则。',
        if (until != null)
          '请在 ${_siteTime(until)}:${until.second.toString().padLeft(2, '0')} 后重试。',
      ].join('\n\n');
    }
    await showDialog<void>(
      context: context,
      builder: (context) => ListenableBuilder(
        listenable: Listenable.merge([
          _services.contentPolicy,
          _services.books.sourceRiskChanges,
        ]),
        builder: (context, _) {
          final allowed = _services.books.sourceEntryAllowed(entry);
          return AlertDialog(
            title: Text(allowed ? entry.source.name : '渠道信息'),
            content: SingleChildScrollView(
              child: SelectableText(allowed ? details : '当前内容策略限制访问此渠道'),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('关闭'),
              ),
            ],
          );
        },
      ),
    );
  }

  List<PopupMenuEntry<String>> _siteOptions(BookSourceEntry entry) => [
    if (entry.enabled && entry.source.supportsLegadoCookies)
      PopupMenuItem(
        value: 'cookies',
        child: Text(entry.siteCookies ? '关闭并清除临时 Cookie' : '允许临时 Cookie…'),
      ),
    if (entry.enabled && entry.source.readingQueries.isNotEmpty)
      PopupMenuItem(
        value: 'readingQueries',
        child: Text(entry.readingQueries ? '关闭书目和正文查询' : '允许书目和正文查询…'),
      ),
    if (entry.enabled && entry.source.supportsLegadoLookup)
      PopupMenuItem(
        value: 'bookLookup',
        child: Text(entry.bookLookup ? '关闭书籍地址找回' : '允许找回书籍地址…'),
      ),
    if (entry.enabled && entry.source.supportsLegadoSearchRedirect)
      PopupMenuItem(
        value: 'searchRedirect',
        child: Text(entry.searchRedirect ? '关闭搜索结果跳转' : '允许搜索结果跳转…'),
      ),
  ];

  Future<void> _configureBookLookup(BookSourceEntry entry) async {
    final source = entry.source;
    if (!entry.bookLookup) {
      final accepted = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          scrollable: true,
          title: const Text('允许重新搜索书名？'),
          content: Text(
            '${source.name}（${source.endpoint.origin}）\n\n'
            '原书页已失效（404 或 410），或目录更新规则调用 java.reGetBook() 时，应用会把书名再次发给这个书源。书架更新和整本下载时也可能触发，网站会知道你在读哪本书。\n\n'
            '只在搜索首页有唯一一项书名、作者都相同的结果时尝试更新。双方都缺少作者时只能按书名判断，可能找错书。找不到时保留原目录和下载。仅对当前规则生效，随时可以关闭。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('允许找回地址'),
            ),
          ],
        ),
      );
      if (accepted != true || !mounted) return;
    }
    await _run(() async {
      await _services.books.setLegadoBookLookup(entry, !entry.bookLookup);
      _notice(entry.bookLookup ? '已关闭书籍地址找回' : '已允许在本站找回书籍地址');
    }, protected: true);
  }

  Future<void> _configureReadingQueries(BookSourceEntry entry) async {
    final source = entry.source;
    if (!entry.readingQueries) {
      final accepted = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          scrollable: true,
          title: const Text('允许脚本查询书目和正文？'),
          content: Text(
            '${source.name}（${source.endpoint.origin}）\n\n'
            '搜索、查目录、阅读或下载时，脚本可以用 POST 向下列地址提交书籍编号、章节编号和页码等数字。'
            '网站可以据此了解你在看哪本书。整本下载时可能逐章提交。\n\n'
            '${source.readingQueries.paths.join('\n')}\n\n'
            '查询不会携带 Cookie，也不会跟随跳转。仅对当前规则生效，随时可以关闭。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('允许本站查询'),
            ),
          ],
        ),
      );
      if (accepted != true || !mounted) return;
    }
    await _run(() async {
      await _services.books.setLegadoReadingQueries(
        entry,
        !entry.readingQueries,
      );
      _notice(entry.readingQueries ? '已关闭书目和正文查询' : '已允许查询本站书目和正文');
    }, protected: true);
  }

  Future<void> _configureSearchRedirect(BookSourceEntry entry) async {
    final source = entry.source;
    if (!entry.searchRedirect) {
      final accepted = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('允许跳转到本站搜索结果？'),
          scrollable: true,
          content: Text(
            '${source.name}（${source.endpoint.origin}）\n\n'
            '提交书名后，如果网站要求跳转，应用会按网站给出的地址再访问一次本站页面。'
            '网站可能在地址里包含搜索词。应用不会重复提交表单或跟随跨站跳转。\n\n'
            '仅对当前书源规则生效，可以随时关闭。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('允许本站跳转'),
            ),
          ],
        ),
      );
      if (accepted != true || !mounted) return;
    }
    await _run(() async {
      await _services.books.setLegadoSearchRedirect(
        entry,
        !entry.searchRedirect,
      );
      _notice(entry.searchRedirect ? '已关闭搜索结果跳转' : '已允许跳转到本站搜索结果');
    }, protected: true);
  }

  Future<void> _configureCookies(BookSourceEntry entry) async {
    final source = entry.source;
    if (!entry.siteCookies) {
      final accepted = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('允许这个书源使用临时 Cookie？'),
          scrollable: true,
          content: Text(
            [
              '${source.name}（${source.endpoint.origin}）',
              if (source.legado!.enabledCookieJar)
                '该书源声明需要 Cookie 来连续加载搜索结果、目录或正文。'
              else
                '如果搜索后无法打开目录或正文，可以尝试此选项。',
              '网站可以据此关联你的访问。Cookie 只在同一书源的本站请求间传递，不读取浏览器数据，也不提供给脚本。',
              '应用会记住你的选择。Cookie 只保留在内存中，最长 8 小时，退出应用、停用书源或关闭此选项时清除。',
            ].join('\n\n'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('允许此书源'),
            ),
          ],
        ),
      );
      if (accepted != true || !mounted) return;
    }
    await _run(() async {
      await _services.books.setLegadoCookies(entry, !entry.siteCookies);
      _notice(entry.siteCookies ? '已关闭并清除临时 Cookie' : '已允许此书源使用临时 Cookie');
    }, protected: true);
  }

  Future<void> _openLoginPage(BookSource source) => _run(() async {
    final target = source.legadoLoginPage;
    if (!mounted || target == null) return;
    final token = _token = CancellationToken();
    try {
      await confirmBookPage(
        context,
        _services.books,
        source,
        target,
        token,
        login: true,
      );
    } finally {
      if (identical(token, _token)) _token = null;
    }
  }, protected: true);

  Future<void> _probe(BookSource source) async {
    final current = _entries.where((e) => e.source.id == source.id).firstOrNull;
    if (current != null &&
        (!current.enabled ||
            (source.needsScriptReview && !current.rulesReviewed)) &&
        source.kind == BookKind.text &&
        (await _chooseLegadoSources([current], probe: true)).isEmpty) {
      return;
    }
    if (!mounted) return;
    final query = source.format == BookFormat.feed
        ? ''
        : await _prompt('检测用书名', initial: source.sample);
    if (!mounted || query == null) return;
    await _run(() async {
      final token = _token = CancellationToken();
      setStateIfMounted(() {});
      try {
        await withBookPagePrompt(
          context,
          _services.books,
          source.id,
          () => _services.books.probe(
            source,
            query,
            token,
            reviewedSearch: source.needsScriptReview ? current : null,
          ),
        );
      } finally {
        if (identical(token, _token)) setStateIfMounted(() => _token = null);
      }
    }, protected: true);
  }

  Future<List<BookSourceEntry>> _chooseLegadoSources(
    List<BookSourceEntry> entries, {
    bool probe = false,
  }) async {
    final warnings = <BookSourceEntry, List<String>>{};
    for (final entry in entries) {
      final reasons = legadoReviewReasons(entry);
      if (reasons.isNotEmpty) warnings[entry] = reasons;
    }
    if (warnings.isEmpty) return entries;
    final items = warnings.keys.toList();
    final single = entries.length == 1;
    final chosen = entries
        .where((e) => single || !warnings.containsKey(e))
        .toSet();
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, refresh) => ListenableBuilder(
          listenable: Listenable.merge([
            _services.contentPolicy,
            _services.books.sourceRiskChanges,
          ]),
          builder: (context, _) {
            final valid = entries.every(_services.books.sourceEntryAllowed);
            final all = chosen.length == entries.length;
            Widget row(BookSourceEntry entry) {
              final title = Text(entry.source.name);
              final detail = Text(
                [entry.source.endpoint.host, ...warnings[entry]!].join('\n'),
              );
              return single
                  ? ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: title,
                      subtitle: detail,
                    )
                  : CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: title,
                      subtitle: detail,
                      value: chosen.contains(entry),
                      onChanged: (v) => refresh(() {
                        if (v == true) {
                          chosen.add(entry);
                        } else {
                          chosen.remove(entry);
                        }
                      }),
                    );
            }

            return AlertDialog(
              title: Text(probe ? '检测前请确认' : '启用前请确认'),
              content: !valid
                  ? const Text('渠道权限已变化，请返回列表重新选择。')
                  : SizedBox(
                      width: 460,
                      child: single
                          ? SingleChildScrollView(child: row(items.single))
                          : Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  '有 ${items.length} 个渠道需要确认，默认跳过。其他 ${entries.length - items.length} 个渠道会一起启用。',
                                ),
                                TextButton(
                                  onPressed: () => refresh(() {
                                    if (all) {
                                      chosen.removeAll(items);
                                    } else {
                                      chosen.addAll(items);
                                    }
                                  }),
                                  child: Text(all ? '跳过这些渠道' : '全选这些渠道'),
                                ),
                                Flexible(
                                  child: ListView.builder(
                                    shrinkWrap: true,
                                    itemCount: items.length,
                                    itemBuilder: (_, i) => row(items[i]),
                                  ),
                                ),
                              ],
                            ),
                    ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog, false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: !valid || chosen.isEmpty
                      ? null
                      : () => Navigator.pop(dialog, true),
                  child: Text(
                    probe
                        ? '仅检测一次'
                        : single
                        ? '确认启用'
                        : '启用 ${chosen.length} 个渠道',
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
    return approved == true && mounted ? chosen.toList() : const [];
  }
}
