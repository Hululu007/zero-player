part of 'book_sources_page.dart';

typedef _PackageSelection = ({LegadoPackage file, bool pages, bool remove});

extension _GitHubBookSources on _BookSourcesPageState {
  Future<void> _importAddress() async {
    final address = await _prompt('Legado 导入链接、来源 JSON 或源仓库详情页', limit: 4096);
    if (!mounted || address == null || address.isEmpty) return;
    final url = Uri.tryParse(address);
    if (url != null &&
        url.scheme == 'https' &&
        url.userInfo.isEmpty &&
        ((url.host == 'github.com' &&
                const {
                  '/aoaostar/legado',
                  '/aoaostar/legado/',
                  '/aoaostar/legado/tree/release',
                }.contains(url.path)) ||
            (url.host == 'legado.aoaostar.com' &&
                const {'', '/'}.contains(url.path)))) {
      if (widget.kind == BookKind.text) {
        await _github();
      } else {
        await _importCatalog();
      }
      return;
    }
    if (widget.kind == BookKind.text && url != null) {
      try {
        final target = bookSourceLink(
          url.scheme == 'legado' &&
                  url.host == 'import' &&
                  url.path.toLowerCase() == '/httptts'
              ? url.queryParameters['src'] ?? ''
              : address,
        );
        if (LegadoPackage.match(target)?.kind == LegadoPackageKind.speech) {
          await _loadVoices(target);
          return;
        }
      } on FormatException {
        // Normal source import reports malformed addresses in the shared UI.
      }
    }
    await _subscribe(address);
  }

  Future<void> _github() async {
    final voices = await OnlineBookVoices(_services.books).installed();
    final saved = (await _services.books.subscriptions())
        .map((e) => e.url)
        .toSet();
    if (!mounted) return;
    var pages = true;
    bool updatesAlternate(Uri uri) =>
        !saved.contains(uri) &&
        saved.contains(LegadoPackage.alternateSubscription(uri));
    Widget? packageNote(LegadoPackage file) {
      if (voices.containsKey(file)) {
        return Text('已加载 ${voices[file]!.length} 个音色 · 点击更新');
      }
      final target = file.url(pages: pages);
      if (saved.contains(target)) return const Text('已订阅 · 点击刷新');
      if (updatesAlternate(target)) {
        return const Text('通过所选地址刷新一次，保留原订阅链接');
      }
      return null;
    }

    final selected = await showDialog<_PackageSelection>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, refresh) => AlertDialog(
          title: const Text('从 GitHub 加载'),
          content: SizedBox(
            width: 490,
            height: 460,
            child: DefaultTabController(
              length: 3,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('aoaostar/legado · release'),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    value: pages,
                    onChanged: (value) => refresh(() => pages = value),
                    title: const Text('通过作者的 GitHub Pages 加载'),
                    subtitle: Text(
                      pages
                          ? 'legado.aoaostar.com'
                          : 'raw.githubusercontent.com',
                    ),
                  ),
                  const TabBar(
                    isScrollable: true,
                    tabAlignment: TabAlignment.start,
                    tabs: [
                      Tab(text: '书源'),
                      Tab(text: '订阅源'),
                      Tab(text: '在线朗读'),
                    ],
                  ),
                  Expanded(
                    child: TabBarView(
                      children: [
                        for (final kind in LegadoPackageKind.values)
                          ListView(
                            padding: const EdgeInsets.only(top: 12),
                            children: [
                              Text(switch (kind) {
                                LegadoPackageKind.books =>
                                  '只导入文字书源。新渠道默认关闭，启用前请先检查可用性。可在书源订阅中刷新。',
                                LegadoPackageKind.rss =>
                                  '导入后请在渠道列表启用，可按订阅名称搜索，或在发现中打开。',
                                LegadoPackageKind.speech =>
                                  '点击合集加载或更新音色。朗读时可选择音色，确认后才会发送正文。依赖登录、凭据或脚本的配置会跳过。',
                              }, style: Theme.of(context).textTheme.bodySmall),
                              for (final file in LegadoPackage.values.where(
                                (entry) => entry.kind == kind,
                              ))
                                ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  title: Text(file.name),
                                  subtitle: packageNote(file),
                                  trailing: voices.containsKey(file)
                                      ? IconButton(
                                          tooltip: '移除音色合集',
                                          icon: const Icon(
                                            Icons.delete_outline,
                                          ),
                                          onPressed: () =>
                                              Navigator.pop(dialog, (
                                                file: file,
                                                pages: pages,
                                                remove: true,
                                              )),
                                        )
                                      : const Icon(
                                          Icons.cloud_download_outlined,
                                        ),
                                  onTap: () => Navigator.pop(dialog, (
                                    file: file,
                                    pages: pages,
                                    remove: false,
                                  )),
                                ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('关闭'),
            ),
          ],
        ),
      ),
    );
    if (selected == null || !mounted) return;
    final file = selected.file;
    final uri = file.url(pages: selected.pages);
    if (file.kind != LegadoPackageKind.speech) {
      await _subscribe(uri.toString(), refreshAlternate: updatesAlternate(uri));
    } else if (selected.remove) {
      await _run(() async {
        await OnlineBookVoices(_services.books).remove(file);
        _notice('已移除${file.name}的音色');
      }, protected: true);
    } else {
      await _loadVoices(uri);
    }
  }

  Future<void> _loadVoices(Uri url) => _run(() async {
    final token = _token = CancellationToken();
    setStateIfMounted(() {});
    try {
      final result = await OnlineBookVoices(_services.books).load(url, token);
      _notice(
        '已加载 ${result.voices.length} 个音色，跳过 ${result.skipped} 条。在小说阅读页点朗读即可选择。',
      );
    } finally {
      setStateIfMounted(() => _token = null);
    }
  }, protected: true);
}
