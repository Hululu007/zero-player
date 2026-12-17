import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../../app/app_services.dart';
import '../../../core/persistence/metadata_domain.dart';
import '../../../core/platform/file_transfer.dart';
import '../../../core/network/cancellation_token.dart';
import '../../../core/network/document_client.dart';
import '../../supervision/domain/adult_source_evidence.dart';
import '../../supervision/presentation/sensitive_action.dart';
import '../application/book_site_checks.dart';
import '../application/legado_online_speech.dart';
import '../domain/legado_packages.dart';
import '../data/book_source_links.dart';
import '../../../core/channel_profile.dart';
import '../data/aoaostar_book_catalog.dart';
import '../data/book_import.dart';
import '../data/book_policy_evidence.dart';
import '../data/book_site_inspection.dart';
import '../data/book_site_script_clues.dart';
import '../data/book_source_groups.dart';
import '../data/book_source_risk_store.dart';
import '../data/book_store.dart';
import '../data/books_repository.dart';
import '../domain/book.dart';
import '../domain/book_rule_clues.dart';
import '../domain/book_site_audit_clues.dart';
import '../domain/book_source_category.dart';
import '../domain/book_source_risk.dart';
import 'book_links.dart';
import 'legado_browser.dart';

part 'book_source_group_management.dart';
part 'book_github_sources.dart';
part 'book_legado_review.dart';

enum _SourceAction { github, catalog, file, link, feed, exportRules }

final class BookSourcesPage extends StatefulWidget {
  const BookSourcesPage({
    super.key,
    required this.services,
    required this.kind,
    this.afterSourceReadForTesting,
    this.beforeSiteReadForTesting,
  });
  final AppServices services;
  final BookKind kind;

  /// Allows a test to change policy or source metadata between reads.
  @visibleForTesting
  final Future<void> Function()? afterSourceReadForTesting;
  @visibleForTesting
  final Future<void> Function()? beforeSiteReadForTesting;
  @override
  State<BookSourcesPage> createState() => _BookSourcesPageState();
}

final class _BookSourcesPageState extends State<BookSourcesPage> {
  List<BookSourceEntry> _entries = [];
  final _rowCache = BookSourceRowCache();
  List<BookSourceEntry>? _filtered;
  final _searchTerms = Expando<String>();
  final _categories = Expando<BookSourceCategory>();
  BookSourceCategory? _category;
  List<BookSourceGroup> _groups = [];
  String? _groupId;
  BookSourceGroups get _groupStore =>
      BookSourceGroups(_services.books.store, widget.kind);
  bool _busy = false, _favorites = false, _dynamicRules = false;
  bool _historicalAmsi = false, _pageScriptClues = false;
  bool? _enabled;
  String _query = '';
  final _scroll = ScrollController();
  bool _showTop = false;
  bool _showSearch = false;
  bool _selecting = false;
  final _selected = <String>{};
  CancellationToken? _token;
  late final BookSiteChecks _siteChecks;
  late String _sitePolicySnapshot;
  Map<String, BookSiteCheck> _siteResults = {};
  bool _siteResultsUnavailable = false;
  final _siteProgress = ValueNotifier<String?>(null);
  late final StreamSubscription<void> _sourceChanges;
  Timer? _sourceRefresh;
  Future<void>? _refreshInFlight;
  late final VoidCallback _releaseMonitor;
  int _sourceRevision = 0;
  AppServices get _services => widget.services;

  @override
  void initState() {
    super.initState();
    _siteChecks = _services.bookSiteChecks;
    _releaseMonitor = _services.bookSiteMonitor.pauseForManagement();
    _sitePolicySnapshot = bookSitePolicySnapshot(_services.contentPolicy);
    _services.contentPolicy.addListener(_policyChanged);
    _services.books.sourceRiskChanges.addListener(_policyChanged);
    _sourceChanges = _services.books.store.db
        .changesFor(const {'app_meta'}, metadataDomains: {MetadataDomain.books})
        .listen((_) => _dataChanged());
    _run(_services.books.ensureCatalog);
  }

  @override
  void dispose() {
    _token?.cancel();
    _sourceRefresh?.cancel();
    _siteProgress.dispose();
    _scroll.dispose();
    _releaseMonitor();
    unawaited(_sourceChanges.cancel());
    _services.contentPolicy.removeListener(_policyChanged);
    _services.books.sourceRiskChanges.removeListener(_policyChanged);
    super.dispose();
  }

  void _policyChanged() {
    if (!mounted) return;
    _sourceRevision++;
    final next = bookSitePolicySnapshot(_services.contentPolicy);
    if (next != _sitePolicySnapshot) _token?.cancel();
    final policyChanged = next != _sitePolicySnapshot;
    _sitePolicySnapshot = next;
    setState(() {
      // Revoke restricted rows immediately, preserving unaffected selection
      // and scroll while metadata is refreshed silently.
      _entries.removeWhere(
        (entry) => !_services.books.sourceEntryAllowed(entry),
      );
      if (policyChanged) _siteResults = {};
      _refreshFilter();
    });
    if (!_busy && _refreshInFlight == null) _queueRefresh();
  }

  void _dataChanged() {
    _sourceRevision++;
    if (mounted && !_busy && _refreshInFlight == null) _queueRefresh();
  }

  void _queueRefresh() {
    if (_sourceRefresh != null) return;
    _sourceRefresh = Timer(const Duration(milliseconds: 150), () {
      _sourceRefresh = null;
      if (mounted && !_busy) unawaited(_reloadSources());
    });
  }

  void _notice(String message) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _run(
    Future<void> Function() action, {
    bool protected = false,
  }) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (protected) {
        await runSensitive(
          context,
          _services.supervision,
          SensitiveOperation.channels,
          action,
        );
      } else {
        await action();
      }
    } on RequestCancelled {
      _notice('操作已取消');
    } on FormatException catch (error) {
      _notice(error.message);
    } on RemoteFailure catch (error) {
      _notice(error.message);
    } catch (_) {
      _notice('操作未完成，请重试');
    } finally {
      // Invalidate an in-flight background snapshot even if the database
      // notification hasn't been dispatched yet.
      _sourceRevision++;
      if (mounted) await _reloadSources();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reloadSources() {
    _sourceRefresh?.cancel();
    _sourceRefresh = null;
    return _refreshInFlight ??= _readSources().whenComplete(() {
      _refreshInFlight = null;
    });
  }

  Future<void> _readSources() async {
    try {
      for (var attempt = 0; attempt < 4 && mounted; attempt++) {
        final revision = _sourceRevision;
        final policy = bookSitePolicySnapshot(_services.contentPolicy);
        final entries = await _services.books.sources(
          widget.kind,
          rowCache: _rowCache,
        );
        if (!mounted) return;
        await widget.afterSourceReadForTesting?.call();
        if (!mounted) return;
        if (revision != _sourceRevision) continue;
        Map<String, BookSiteCheck>? siteResults;
        try {
          await widget.beforeSiteReadForTesting?.call();
          siteResults = await _siteChecks.load(entries);
        } catch (_) {
          // Source and policy reads still have to complete and be revalidated.
          // A failed metadata read is not evidence that a source was unchecked.
          siteResults = null;
        }
        if (!mounted) return;
        if (revision != _sourceRevision) continue;
        final latest = await _services.books.sources(
          widget.kind,
          rowCache: _rowCache,
        );
        final groups = await _groupStore.load();
        if (!mounted) return;
        if (revision != _sourceRevision ||
            policy != bookSitePolicySnapshot(_services.contentPolicy) ||
            !_sameEntries(entries, latest)) {
          continue;
        }
        // No asynchronous work between the final policy check and setState.
        final allowed = latest
            .where(_services.books.sourceEntryAllowed)
            .toList();
        allowed.sort((a, b) {
          if (a.enabled != b.enabled) return a.enabled ? -1 : 1;
          if (a.favorite != b.favorite) return a.favorite ? -1 : 1;
          return a.source.name.compareTo(b.source.name);
        });
        setState(() {
          _entries = allowed;
          _groups = groups;
          _siteResults = siteResults ?? {};
          _siteResultsUnavailable = siteResults == null;
          _refreshFilter();
        });
        return;
      }
      if (mounted) _queueRefresh();
    } catch (_) {
      _notice('无法读取来源清单');
    }
    if (mounted) {
      setState(() {
        _entries.removeWhere(
          (entry) => !_services.books.sourceEntryAllowed(entry),
        );
        _siteResults = {};
        _siteResultsUnavailable = true;
        _refreshFilter();
      });
    }
  }

  bool _sameEntries(List<BookSourceEntry> first, List<BookSourceEntry> second) {
    if (first.length != second.length) return false;
    // Custom rules reuse a source only when its raw row is identical.
    // Built-ins share the repository's immutable definitions.
    final previous = {for (final entry in first) entry.source.id: entry};
    return second.every((entry) {
      final old = previous[entry.source.id];
      return old != null &&
          identical(old.source, entry.source) &&
          old.enabled == entry.enabled &&
          old.favorite == entry.favorite &&
          old.group == entry.group &&
          old.health == entry.health &&
          old.checkedAt == entry.checkedAt &&
          old.subscriptionId == entry.subscriptionId &&
          old.fromCatalog == entry.fromCatalog;
    });
  }

  Future<String?> _prompt(
    String label, {
    String initial = '',
    int limit = 80,
  }) async {
    var value = initial;
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(label),
        content: TextFormField(
          initialValue: initial,
          maxLength: limit,
          autofocus: true,
          onChanged: (text) => value = text,
          onFieldSubmitted: (text) => Navigator.pop(context, text.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, value.trim()),
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }

  Future<void> _import() => _run(() async {
    final file = await openFile(
      acceptedTypeGroups: [
        const XTypeGroup(
          label: 'Legado 书源或备份',
          extensions: ['json', 'txt', 'zip'],
        ),
      ],
    );
    if (file == null || !mounted) return;
    final token = _token = CancellationToken();
    setState(() {});
    try {
      final parsed = await readBookSourceFile(
        file.path,
        stageSearchSites: widget.kind == BookKind.text,
      );
      token.check();
      if (!mounted) return;
      final result = await _services.books.importSources(
        parsed.sources,
        token: token,
      );
      _importNotice(parsed, result);
    } finally {
      setStateIfMounted(() => _token = null);
    }
  }, protected: true);

  Future<void> _exportRules() => _run(() async {
    final repository = _services.books;
    final revision = repository.sourceConfigurationRevision;
    final entries = (await repository.sources(widget.kind))
        .where((entry) => !_selecting || _selected.contains(entry.source.id))
        .toList();
    if (entries.isEmpty) throw const FormatException('没有可导出的渠道规则');
    if (!mounted) return;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('导出 ${entries.length} 个渠道的解析规则'),
        content: const Text('规则可以重新导入，包含渠道地址和原有请求参数。导出文件请存放于个人位置。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('导出 JSON'),
          ),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    await runSensitive(
      context,
      _services.supervision,
      SensitiveOperation.export,
      () async {
        void verify() {
          _services.supervision.require(SensitiveOperation.export);
          if (!repository.sourceRisksReady ||
              repository.sourceConfigurationChanging ||
              repository.sourceConfigurationRevision != revision ||
              entries.any((entry) => !repository.sourceEntryAllowed(entry))) {
            throw const FormatException('渠道权限已变化，请重新选择');
          }
        }

        verify();
        await FileTransfer.saveText(
          'reading-${widget.kind.name}-rules.json',
          encodeBookSourceRules(entries.map((entry) => entry.source)),
          beforeWrite: verify,
        );
      },
    );
  });

  Future<void> _importCatalog() => _run(() async {
    final catalog = await AoaoStarBookCatalog.load();
    if (!mounted) return;
    final packId = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('aoaostar/legado 书源包'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('书源包随应用提供。新增渠道默认停用，可检测后启用。'),
                const Divider(),
                for (final pack in catalog.packs)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(pack.name),
                    subtitle: Text('${pack.count} 个渠道'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.pop(context, pack.id),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, 'all'),
            child: Text('导入全部 ${catalog.packs.length} 包'),
          ),
        ],
      ),
    );
    if (!mounted || packId == null) return;
    final token = _token = CancellationToken();
    setState(() {});
    try {
      final result = await _services.books.importCatalog(
        catalog,
        token,
        packId: packId == 'all' ? null : packId,
      );
      _importNotice(result.parsed, result.changes);
    } finally {
      setStateIfMounted(() => _token = null);
    }
  }, protected: true);

  Future<void> _subscribe(String address, {bool refreshAlternate = false}) =>
      _run(() async {
        final token = _token = CancellationToken();
        setStateIfMounted(() {});
        try {
          final result = await _services.books.subscribe(
            address,
            token,
            kind: widget.kind,
            refreshAlternate: refreshAlternate,
          );
          _importNotice(result.parsed, result.changes);
        } finally {
          setStateIfMounted(() => _token = null);
        }
      }, protected: true);

  void _importNotice(BookSourceImport parsed, BookImportChanges changes) {
    _notice(
      [
        '新增 ${changes.added}',
        if (changes.updated > 0) '更新 ${changes.updated}',
        '重复 ${changes.duplicates + parsed.duplicates}',
        if (parsed.rejected > 0) '不兼容 ${parsed.rejected}${parsed.issueSummary}',
        if (changes.skipped > 0) '受黑名单、内容策略或容量限制 ${changes.skipped}',
      ].join('，'),
    );
  }

  Future<void> _subscriptions() async {
    final entries = await _services.books.subscriptions();
    if (!mounted) return;
    final choice =
        await showDialog<({BookSourceSubscription entry, bool refresh})>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('书源订阅'),
            content: SizedBox(
              width: 520,
              height: 280,
              child: ListenableBuilder(
                listenable: Listenable.merge([
                  _services.contentPolicy,
                  _services.books.sourceRiskChanges,
                ]),
                builder: (context, _) {
                  final policy = _services.contentPolicy;
                  final shown =
                      !_services.books.sourceRisksReady ||
                          policy.supervision.enabled ||
                          policy.supervision.corrupted
                      ? <BookSourceSubscription>[]
                      : entries
                            .where(
                              (entry) =>
                                  policy.textAllowed(
                                    '${entry.url.host} ${entry.url.path}',
                                  ) &&
                                  !(policy.filterAdult &&
                                      knownAdultHost(entry.url.host)),
                            )
                            .toList();
                  if (shown.isEmpty) {
                    return const Center(child: Text('没有可显示的订阅链接'));
                  }
                  return ListView.builder(
                    itemCount: shown.length,
                    itemBuilder: (context, index) {
                      final entry = shown[index];
                      return ListTile(
                        title: Text(
                          LegadoPackage.match(entry.url)?.name ??
                              entry.url.host,
                        ),
                        subtitle: Text(
                          '${entry.url.path}\n最近核对 ${entry.count} 个源',
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: PopupMenuButton<bool>(
                          tooltip: '订阅操作',
                          onSelected: (refresh) => Navigator.pop(context, (
                            entry: entry,
                            refresh: refresh,
                          )),
                          itemBuilder: (_) => const [
                            PopupMenuItem(value: true, child: Text('刷新订阅')),
                            PopupMenuItem(value: false, child: Text('移除订阅链接')),
                          ],
                        ),
                      );
                    },
                  );
                },
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('关闭'),
              ),
            ],
          ),
        );
    if (!mounted || choice == null) return;
    if (choice.refresh) {
      await _subscribe(choice.entry.url.toString());
    } else {
      await _run(
        () => _services.books.removeSubscription(choice.entry),
        protected: true,
      );
    }
  }

  Future<void> _addFeed() async {
    final url = await _prompt('RSS / Atom 地址', limit: 2048);
    if (!mounted || url == null || url.isEmpty) return;
    final name = await _prompt('订阅名称');
    if (!mounted || name == null || name.isEmpty) return;
    final host = widget.kind == BookKind.audio
        ? await _prompt('音频 CDN 域名（同站可留空）', limit: 250)
        : '';
    if (!mounted || host == null) return;
    await _run(() async {
      final source = BookSource.fromJson({
        'name': name,
        'url': url,
        'kind': widget.kind.name,
        'format': 'feed',
        'group': '订阅',
        if (host.isNotEmpty) 'mediaHosts': [host],
      });

      final result = await _services.books.importSources([source]);
      _notice(
        result.added == 1
            ? '已添加，请检测后启用'
            : result.duplicates == 1
            ? '已有该订阅'
            : '该来源受内容策略限制',
      );
    }, protected: true);
  }

  Future<void> _scanSites(List<BookSourceEntry> entries) => _run(() async {
    final token = _token = CancellationToken();
    setStateIfMounted(() => _siteProgress.value = '网页抽查 0 / ${entries.length}');
    try {
      final summary = await _services.bookSiteMonitor.whileManual(
        token,
        () => _siteChecks.run(
          entries,
          token,
          onProgress: (checked, total) {
            if (mounted) _siteProgress.value = '网页抽查 $checked / $total';
          },
        ),
        kind: widget.kind,
      );
      _notice(
        '网页抽查 ${summary.checked} 项，博彩强线索隔离 ${summary.quarantined} 项，'
        '成人强线索标记 ${summary.adult} 项；跳过 ${summary.skipped} 项，'
        '未完成 ${summary.failed} 项，其余仍需人工复核',
      );
    } on RequestCancelled {
      _notice('网页抽查已取消或因策略变化中止，已完成的结果和风险记录保留');
    } finally {
      if (identical(token, _token)) {
        setStateIfMounted(() {
          _token = null;
          _siteProgress.value = null;
        });
      }
    }
  }, protected: true);

  Future<void> _scanVisibleSites() async {
    final entries = _visibleEntries()
        .where((entry) => !_selecting || _selected.contains(entry.source.id))
        .toList();
    if (entries.isEmpty) {
      _notice('没有可检查的来源');
      return;
    }
    if (entries.length > 100) _notice('本次最多检查 100 项，请缩小筛选范围继续');
    await _scanSites(entries.take(100).toList());
  }

  Future<void> _sourceRisks() => _run(() async {
    final risks = await _services.books.sourceRiskEntries();
    if (!mounted) return;
    final selected = await showDialog<BookSourceRiskEntry>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('风险记录'),
        content: SizedBox(
          width: 520,
          height: 300,
          child: Column(
            children: [
              const Text('列表受当前内容策略限制；同域关联项请复核产生记录的来源。'),
              const SizedBox(height: 8),
              Expanded(
                child: ListenableBuilder(
                  listenable: Listenable.merge([
                    _services.contentPolicy,
                    _services.books.sourceRiskChanges,
                  ]),
                  builder: (context, _) {
                    final shown = risks
                        .where(_services.books.sourceRiskEntryAllowed)
                        .toList();
                    if (shown.isEmpty) {
                      return const Center(child: Text('没有可显示的风险记录'));
                    }
                    return ListView.builder(
                      itemCount: shown.length,
                      itemBuilder: (_, index) {
                        final risk = shown[index];
                        return ListTile(
                          title: Text(risk.name),
                          subtitle: Text(
                            [
                              risk.host,
                              if (risk.adult) '成人线索',
                              if (risk.quarantined) '已隔离',
                              if (risk.fixedQuarantine) '内置隔离',
                            ].join(' · '),
                          ),
                          trailing: risk.fixedQuarantine || risk.version <= 0
                              ? null
                              : TextButton(
                                  onPressed: () => Navigator.pop(context, risk),
                                  child: const Text('人工复核'),
                                ),
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
    if (!mounted || selected == null) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('解除风险记录'),
        content: const Text('请在安全环境中人工复核后再解除。解除后，同域历史书籍和来源可能重新可用。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认解除'),
          ),
        ],
      ),
    );
    if (confirm == true) {
      await _services.books.clearSourceRisk(selected);
      _notice('已解除该条风险记录；其他同域记录仍可能生效');
    }
  }, protected: true);

  Future<void> _bookPolicyReviews() => _run(() async {
    final entries = await _services.books.bookPolicyReviewEntries();
    if (!mounted) return;
    final selected = await showDialog<BookPolicyReviewEntry>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('作品成人标记复核'),
        content: SizedBox(
          width: 520,
          height: 300,
          child: ListenableBuilder(
            listenable: Listenable.merge([
              _services.contentPolicy,
              _services.books.sourceRiskChanges,
              _services.books.bookObservationChanges,
            ]),
            builder: (context, _) {
              final shown = entries
                  .where(_services.books.bookPolicyReviewEntryAllowed)
                  .toList();
              if (shown.isEmpty) {
                return const Center(child: Text('没有可复核的书架作品'));
              }
              return ListView.builder(
                itemCount: shown.length,
                itemBuilder: (context, index) {
                  final entry = shown[index];
                  return ListTile(
                    title: Text(entry.book.title),
                    subtitle: entry.book.author.isEmpty
                        ? null
                        : Text(entry.book.author),
                    trailing: TextButton(
                      onPressed: () => Navigator.pop(context, entry),
                      child: const Text('人工复核'),
                    ),
                  );
                },
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
    if (!mounted ||
        selected == null ||
        !_services.books.bookPolicyReviewEntryAllowed(selected)) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('解除作品成人标记'),
        content: const Text(
          '请先人工确认这本书的历史标记属于误判，历史标记可能合并了多次观察。'
          '此操作只解除该作品的自动成人标记；'
          '其他内容或来源限制仍会生效。若来源再次提供相同成人线索，标记会重新出现。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认解除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _services.books.clearBookAdultEvidence(selected);
    _notice('已解除该作品的自动成人标记；其他限制仍可能生效，请重新打开书籍');
  }, protected: true);

  void setStateIfMounted(VoidCallback update) {
    if (mounted) setState(update);
  }

  Future<void> _blacklist() async {
    final blocked = await _services.books.store.blockedSources();
    if (!mounted) return;
    final id = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('书源黑名单'),
        content: SizedBox(
          width: 440,
          height: 280,
          child: ListenableBuilder(
            listenable: Listenable.merge([
              _services.contentPolicy,
              _services.books.sourceRiskChanges,
            ]),
            builder: (context, _) {
              final policy = _services.contentPolicy;
              final shown =
                  !_services.books.sourceRisksReady ||
                      policy.supervision.enabled ||
                      policy.supervision.corrupted
                  ? <MapEntry<String, String>>[]
                  : blocked.entries
                        .where((entry) => policy.textAllowed(entry.value))
                        .toList();
              if (shown.isEmpty) return const Center(child: Text('暂无可显示的屏蔽书源'));
              return ListView(
                children: [
                  for (final entry in shown)
                    ListTile(
                      title: Text(entry.value),
                      trailing: TextButton(
                        onPressed: () => Navigator.pop(context, entry.key),
                        child: const Text('解除屏蔽'),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
    if (mounted && id != null) {
      await _run(() => _services.books.unblockSource(id), protected: true);
    }
  }

  Future<void> _setEnabled(Set<String> ids, bool enabled) async {
    final entries = _entries
        .where((e) => ids.contains(e.source.id) && e.enabled != enabled)
        .toList();
    final reviewed = enabled && widget.kind == BookKind.text
        ? await _chooseLegadoSources(entries)
        : entries;
    if (!mounted || reviewed.isEmpty) return;
    final selected = reviewed.map((e) => e.source).toList();
    final needsComicApproval =
        enabled &&
        widget.kind == BookKind.comic &&
        selected.any((source) => !_services.books.comicAccess.allowed(source));
    await _run(() async {
      if (needsComicApproval) {
        final confirmed = await runSensitive(
          context,
          _services.supervision,
          SensitiveOperation.supervision,
          () => _services.books.authorizeAndEnableComics(selected),
          explanation: '验证后启用所选 ${selected.length} 个漫画渠道。授权绑定当前规则，规则变更后需要重新验证。',
        );
        if (!confirmed) return;
      } else {
        await _services.books.setSourcesEnabled(
          widget.kind,
          selected.map((s) => s.id).toSet(),
          enabled,
          reviewed: enabled && widget.kind == BookKind.text ? reviewed : null,
        );
      }
      setStateIfMounted(() {
        _selected.clear();
        _selecting = false;
      });
    }, protected: !needsComicApproval);
  }

  Future<void> _batch(bool enabled) => _setEnabled(Set.of(_selected), enabled);

  Widget _selectionTools(List<BookSourceEntry> visible) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12),
    child: Wrap(
      spacing: 8,
      children: [
        TextButton(
          onPressed: _busy
              ? null
              : () => setState(() {
                  _selected.addAll(visible.map((entry) => entry.source.id));
                }),
          child: const Text('全选筛选结果'),
        ),
        TextButton(
          onPressed: _selected.isEmpty ? null : () => setState(_selected.clear),
          child: Text('清空 ${_selected.length} 项'),
        ),
        TextButton(
          onPressed: _busy || _selected.isEmpty ? null : () => _batch(true),
          child: const Text('一键启用'),
        ),
        TextButton(
          onPressed: _busy || _selected.isEmpty ? null : () => _batch(false),
          child: const Text('一键停用'),
        ),
        TextButton(
          onPressed: _busy || _selected.isEmpty
              ? null
              : () => _addToGroup(Set.of(_selected)),
          child: const Text('添加到分组'),
        ),
      ],
    ),
  );

  Widget _restoreControls(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Wrap(
        children: [
          TextButton.icon(
            onPressed: _busy
                ? null
                : () => _run(
                    () => _services.books.restoreDefaultSources(widget.kind),
                    protected: true,
                  ),
            icon: const Icon(Icons.restore),
            label: const Text('一键还原默认渠道'),
          ),
          TextButton.icon(
            onPressed: _busy ? null : _scanVisibleSites,
            icon: const Icon(Icons.fact_check_outlined),
            label: const Text('网页抽查'),
          ),
          TextButton.icon(
            onPressed: _busy || _services.supervision.enabled
                ? null
                : _sourceRisks,
            icon: const Icon(Icons.gpp_maybe_outlined),
            label: const Text('风险记录'),
          ),
          TextButton.icon(
            onPressed: _busy || _services.contentPolicy.filterAdult
                ? null
                : _bookPolicyReviews,
            icon: const Icon(Icons.fact_check_outlined),
            label: const Text('作品标记复核'),
          ),
        ],
      ),
      ListenableBuilder(
        listenable: _services.settings,
        builder: (context, _) => SwitchListTile(
          dense: true,
          title: const Text('书源自动网页抽查'),
          subtitle: Text(
            _services.settings.value.backgroundProbe
                ? '管理页面打开时暂停，关闭页面后恢复'
                : '还需在「网络与存储 → 自动刷新与检测」中开启后台检测源可用性。',
          ),
          value: _services.settings.value.bookSiteAutoCheck,
          onChanged: (value) => _run(() async {
            await runSensitive(
              context,
              _services.supervision,
              SensitiveOperation.settings,
              () => _services.settings.update({'bookSiteAutoCheck': value}),
            );
          }),
        ),
      ),
      ListenableBuilder(
        listenable: _services.settings,
        builder: (context, _) => SwitchListTile(
          dense: true,
          secondary: const Icon(Icons.verified_user_outlined),
          title: const Text('聚合使用已确认的证书'),
          subtitle: const Text('默认跳过校验失败的渠道。单独进入渠道可临时加载或记住证书。'),
          value: _services.settings.value.bookAggregateCertificateExceptions,
          onChanged: (value) => _run(() async {
            await runSensitive(
              context,
              _services.supervision,
              SensitiveOperation.settings,
              () => _services.settings.update({
                'bookAggregateCertificateExceptions': value,
              }),
            );
          }),
        ),
      ),
      if (widget.kind == BookKind.comic)
        const ListTile(
          leading: Icon(Icons.shield_outlined),
          title: Text('旧漫画书源包已隔离'),
          subtitle: Text('随包漫画仅开放新人漫画。自行导入的其他漫画仍需监管授权。'),
        ),
      const ExpansionTile(
        key: PageStorageKey('source-check-help'),
        expansionAnimationStyle: AnimationStyle.noAnimation,
        dense: true,
        title: Text('自动检测说明'),
        leading: Icon(Icons.help_outline),
        childrenPadding: EdgeInsets.fromLTRB(16, 0, 16, 8),
        children: [
          Text(
            '开启后，应用会定期抽查已启用书源的首页，提示需要复核的内容或疑似网页脚本。'
            '管理页面打开时暂停自动抽查，离开后恢复；也可手动发起网页抽查。'
            '抽查不执行网页脚本，结果仅供参考。',
          ),
        ],
      ),
    ],
  );

  BookSourceCategory _categoryOf(BookSourceEntry entry) {
    final source = entry.source;
    if (_services.books.sourceAssessedAdult(source)) {
      return BookSourceCategory.sensitive;
    }
    return _categories[entry] ??=
        entry.group != source.group && adultBookLabels(source.name, entry.group)
        ? BookSourceCategory.sensitive
        : bookSourceCategory(source);
  }

  void _changeFilter(VoidCallback change) => setState(() {
    change();
    _refreshFilter();
  });

  void _refreshFilter() {
    _filtered = null;
    if (_selected.isNotEmpty) {
      _selected.retainAll(_visibleEntries().map((entry) => entry.source.id));
    }
  }

  List<BookSourceEntry> _visibleEntries() {
    if (_filtered != null) return _filtered!;
    final query = _query.trim().toLowerCase();
    final members = _groupId == null
        ? null
        : _group?.sourceIds ?? const <String>{};
    return _filtered = _entries
        .where(
          (entry) =>
              (members?.contains(entry.source.id) ?? true) &&
              (_category == null || _categoryOf(entry) == _category) &&
              (!_favorites || entry.favorite) &&
              (!_dynamicRules || bookSourceHasDynamicCode(entry.source)) &&
              (!_pageScriptClues ||
                  _siteResults[entry.source.id]
                          ?.pendingScriptClues
                          .isNotEmpty ==
                      true) &&
              (!_historicalAmsi ||
                  bookSourceHasHistoricalAmsiClue(entry.source)) &&
              (_enabled == null || entry.enabled == _enabled) &&
              (query.isEmpty ||
                  (_searchTerms[entry] ??=
                          '${entry.source.name} ${entry.group} ${entry.source.endpoint.host}'
                              .toLowerCase())
                      .contains(query)),
        )
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final list = _visibleEntries();
    return Scaffold(
      appBar: _appBar(),
      floatingActionButton: _showTop
          ? FloatingActionButton.small(
              heroTag: null,
              tooltip: '渠道列表回顶',
              onPressed: () => _scroll.jumpTo(0),
              child: const Icon(Icons.vertical_align_top),
            )
          : null,
      body: NotificationListener<ScrollUpdateNotification>(
        onNotification: (event) {
          final show = event.metrics.pixels > 300;
          if (event.depth == 0 && show != _showTop) {
            setState(() => _showTop = show);
          }
          return false;
        },
        child: CustomScrollView(
          controller: _scroll,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            SliverToBoxAdapter(
              child: Column(
                children: [
                  if (_busy) const LinearProgressIndicator(minHeight: 2),
                  ValueListenableBuilder(
                    valueListenable: _siteProgress,
                    builder: (_, progress, _) => progress == null
                        ? const SizedBox.shrink()
                        : Text(
                            progress,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                  ),
                  _filters(),
                  if (_selecting) _selectionTools(list),
                  ExpansionTile(
                    key: const PageStorageKey('source-maintenance'),
                    // Changing the header's height every animation frame
                    // repeatedly lays out the variable-height sliver below.
                    expansionAnimationStyle: AnimationStyle.noAnimation,
                    dense: true,
                    title: const Text('渠道维护'),
                    children: [Builder(builder: _restoreControls)],
                  ),
                ],
              ),
            ),
            if (list.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Text(
                    _siteResultsUnavailable && _pageScriptClues
                        ? '网页抽查记录读取失败，无法筛选，请重试'
                        : '没有符合条件的来源',
                  ),
                ),
              )
            else
              SliverList.builder(
                itemCount: list.length,
                itemBuilder: (_, index) => _tile(list[index]),
              ),
          ],
        ),
      ),
    );
  }

  AppBar _appBar() => AppBar(
    title: Text(switch (widget.kind) {
      BookKind.text => '网络小说渠道',
      BookKind.audio => '听书源',
      BookKind.comic => '网络漫画渠道',
    }),
    actions: [
      if (_token != null)
        IconButton(
          tooltip: '取消操作',
          onPressed: () => _token?.cancel(),
          icon: const Icon(Icons.stop_circle_outlined),
        ),
      PopupMenuButton<_SourceAction>(
        tooltip: '导入书源',
        enabled: !_busy,
        icon: const Icon(Icons.more_vert),
        onSelected: (action) => switch (action) {
          _SourceAction.github => _github(),
          _SourceAction.catalog => _importCatalog(),
          _SourceAction.file => _import(),
          _SourceAction.link => _importAddress(),
          _SourceAction.feed => _addFeed(),
          _SourceAction.exportRules => _exportRules(),
        },
        itemBuilder: (_) => [
          if (widget.kind == BookKind.text)
            const PopupMenuItem(
              value: _SourceAction.github,
              child: Text('从 GitHub 加载书源、订阅和朗读'),
            ),
          if (fullChannels && widget.kind != BookKind.comic)
            const PopupMenuItem(
              value: _SourceAction.catalog,
              child: Text('内置 Legado 书源包'),
            ),
          const PopupMenuItem(value: _SourceAction.file, child: Text('导入来源文件')),
          const PopupMenuItem(
            value: _SourceAction.link,
            child: Text('导入 Legado 链接'),
          ),
          const PopupMenuItem(
            value: _SourceAction.exportRules,
            child: Text('导出解析规则'),
          ),
          if (widget.kind != BookKind.comic)
            const PopupMenuItem(
              value: _SourceAction.feed,
              child: Text('添加 RSS / Atom'),
            ),
        ],
      ),
      IconButton(
        tooltip: '管理书源订阅',
        onPressed: _busy ? null : _subscriptions,
        icon: const Icon(Icons.subscriptions_outlined),
      ),
    ],
  );

  Widget _filters() => Padding(
    padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_showSearch)
          TextFormField(
            initialValue: _query,
            autofocus: true,
            onChanged: (value) => _changeFilter(() => _query = value),
            decoration: InputDecoration(
              hintText: '筛选名称、分组或域名',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: IconButton(
                tooltip: '清除并收起搜索',
                onPressed: () => _changeFilter(() {
                  _query = '';
                  _showSearch = false;
                }),
                icon: const Icon(Icons.close),
              ),
            ),
          ),
        Wrap(
          spacing: 6,
          children: [
            if (!_showSearch)
              IconButton(
                tooltip: '搜索渠道',
                onPressed: () => setState(() => _showSearch = true),
                icon: const Icon(Icons.search),
              ),
            IconButton(
              tooltip: '仅收藏源',
              isSelected: _favorites,
              onPressed: () => _changeFilter(() => _favorites = !_favorites),
              icon: const Icon(Icons.star_outline),
              selectedIcon: const Icon(Icons.star),
            ),
            ActionChip(
              avatar: const Icon(Icons.folder_outlined),
              label: Text(_group?.name ?? '渠道分组'),
              onPressed: _busy ? null : _manageGroups,
            ),
            if (widget.kind == BookKind.text) _categoryFilter(),
            FilterChip(
              avatar: _selecting ? null : const Icon(Icons.checklist),
              label: Text(_selecting ? '退出批量选择' : '批量选择'),
              selected: _selecting,
              onSelected: _busy
                  ? null
                  : (value) => setState(() {
                      _selecting = value;
                      _selected.clear();
                    }),
            ),
            IconButton(
              tooltip: '书源黑名单',
              icon: const Icon(Icons.block),
              onPressed: _busy || _services.supervision.enabled
                  ? null
                  : _blacklist,
            ),
            for (final (value, label) in const [
              (null, '全部'),
              (true, '已启用'),
              (false, '已停用'),
            ])
              ChoiceChip(
                label: Text(label),
                selected: _enabled == value,
                onSelected: (_) => _changeFilter(() => _enabled = value),
              ),
            FilterChip(
              label: const Text('动态求值'),
              selected: _dynamicRules,
              onSelected: (value) => _changeFilter(() => _dynamicRules = value),
            ),
            FilterChip(
              label: const Text('疑似网页脚本'),
              selected: _pageScriptClues,
              onSelected: (value) =>
                  _changeFilter(() => _pageScriptClues = value),
            ),
            FilterChip(
              label: const Text('历史检出'),
              selected: _historicalAmsi,
              onSelected: (value) =>
                  _changeFilter(() => _historicalAmsi = value),
            ),
          ],
        ),
      ],
    ),
  );

  Widget _sourceActions(BookSourceEntry entry) {
    final source = entry.source;
    return PopupMenuButton<String>(
      tooltip: '来源操作',
      enabled: !_busy,
      onSelected: (value) async {
        switch (value) {
          case 'copy':
            await copyBookLink(context, source.endpoint);
          case 'probe':
            await _probe(source);
          case 'login':
            await _openLoginPage(source);
          case 'cookies':
            await _configureCookies(entry);
          case 'bookLookup':
            await _configureBookLookup(entry);
          case 'readingQueries':
            await _configureReadingQueries(entry);
          case 'searchRedirect':
            await _configureSearchRedirect(entry);
          case 'membership':
            await _addToGroup({source.id});
          case 'group':
            final group = await _prompt(
              '来源标签',
              initial: entry.group,
              limit: 60,
            );
            if (mounted && group != null) {
              await _run(
                () => _services.books.saveSource(source, {'group': group}),
                protected: true,
              );
            }
          case 'remove':
            await _run(
              () => _services.books.removeSource(source),
              protected: true,
            );
          case 'block':
            await _run(
              () => _services.books.blockSource(source),
              protected: true,
            );
        }
      },
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'copy', child: Text('复制渠道链接')),
        if (source.legadoLoginPage != null)
          const PopupMenuItem(value: 'login', child: Text('打开书源登录页')),
        ..._siteOptions(entry),
        const PopupMenuItem(value: 'probe', child: Text('解析检测（执行来源规则）')),
        const PopupMenuItem(value: 'group', child: Text('修改来源标签')),
        const PopupMenuItem(value: 'membership', child: Text('添加到分组')),
        const PopupMenuItem(value: 'remove', child: Text('删除书源')),
        const PopupMenuItem(value: 'block', child: Text('屏蔽并加入黑名单')),
      ],
    );
  }

  Widget _tile(BookSourceEntry entry) {
    final source = entry.source;
    final siteCheck = _siteResults[source.id];
    if (_selecting) {
      return CheckboxListTile(
        value: _selected.contains(source.id),
        title: Text(source.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          '${entry.enabled ? '已启用' : '已停用'} · ${source.endpoint.host}',
        ),
        onChanged: _busy
            ? null
            : (value) => setState(() {
                if (value == true) {
                  _selected.add(source.id);
                } else {
                  _selected.remove(source.id);
                }
              }),
      );
    }
    final details = [
      if (widget.kind == BookKind.text) _categoryOf(entry).label,
      if (source.kind == BookKind.comic &&
          !_services.books.comicAccess.allowed(source))
        '强制停用：需验证监管密码授权',
      if (source.builtin) '内置',
      if (entry.fromCatalog) 'aoaostar/legado',
      if (source.legado != null) 'Legado',
      if (source.kind == BookKind.text) ...?source.legado?.cautions,
      if (bookSourceHasDynamicCode(source)) '规则含动态求值，待复核',
      if (bookSourceHasHistoricalAmsiClue(source)) '2026-11-15 首页防护检出，待复核',
      if (entry.group.isNotEmpty) entry.group,
      source.endpoint.host,
      if (entry.health.isNotEmpty) '解析：${entry.health}',
      if (siteCheck != null)
        '网页：${siteCheck.inspection.label} · ${siteCheck.inspection.finding == BookSiteFinding.sourceChanged ? '上次检查于 ' : ''}${_siteTime(siteCheck.checkedAt)}${siteCheck.isDue(DateTime.now()) ? '（已过期）' : ''}',
      if (siteCheck == null)
        _siteResultsUnavailable ? '网页：抽查记录读取失败，请重试' : '网页：无可用抽查记录，待检查',
      if (siteCheck != null)
        for (final clue in siteCheck.historicalScriptClues.entries)
          '历史网页脚本待复核：${_scriptClueLabel(clue.key)}（上次发现 ${_siteTime(clue.value)}）',
    ].join(' · ');
    return ListTile(
      onTap: () => _showSourceInfo(entry, details),
      leading: IconButton(
        tooltip: entry.favorite ? '取消收藏源' : '收藏源',
        icon: Icon(entry.favorite ? Icons.star : Icons.star_outline),
        onPressed: _busy
            ? null
            : () => _run(
                () => _services.books.saveSource(source, {
                  'favorite': !entry.favorite,
                }),
                protected: true,
              ),
      ),
      title: Text(source.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(details, maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Switch(
            value: entry.enabled,
            onChanged: _busy
                ? null
                : (value) => _setEnabled({source.id}, value),
          ),
          _sourceActions(entry),
        ],
      ),
    );
  }

  Future<void> _showSourceInfo(BookSourceEntry entry, String details) =>
      showDialog<void>(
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

  String _siteTime(DateTime value) {
    String two(int n) => n.toString().padLeft(2, '0');
    final local = value.toLocal();
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  String _scriptClueLabel(BookPageScriptClue clue) => switch (clue) {
    BookPageScriptClue.crossOriginRedirect => '跨源跳转写法',
    BookPageScriptClue.decodedDynamicEvaluation => '解码后动态求值写法',
  };
}
