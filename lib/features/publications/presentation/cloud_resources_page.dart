import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import '../../../app/module_search.dart';
import '../../../core/network/cancellation_token.dart';
import '../../../core/platform/video_files.dart';
import '../application/publication_module.dart';
import '../application/cloud_resource_download.dart';
import '../data/cloud_navhub_catalog.dart';
import '../data/cloud_resource_catalog.dart';
import '../data/cloud_shared_catalogs.dart';
import '../data/cloud_shared_file.dart';
import '../data/publication_http.dart';
import '../data/publication_share_provider.dart';
import '../domain/publication.dart';
import '../domain/share_text.dart';
import 'baidu_token_guide.dart';
import 'cloud_drive_accounts_dialog.dart';
import 'cloud_resource_catalog_view.dart';
import 'cloud_resource_search_view.dart';
import 'publication_dialogs.dart';

final class CloudResourcesPage extends StatefulWidget {
  const CloudResourcesPage({
    super.key,
    required this.module,
    required this.onOpenLibrary,
    required this.onOpenTasks,
    this.wrapList,
  });

  final PublicationModule module;
  final VoidCallback? onOpenLibrary, onOpenTasks;
  final Widget Function(Widget)? wrapList;

  @override
  State<CloudResourcesPage> createState() => _CloudResourcesPageState();
}

final class _CloudResourcesPageState extends State<CloudResourcesPage> {
  late final _access = _module.cloudAccess.value;
  final _search = GlobalKey<CloudResourceSearchViewState>();
  final _linkField = TextEditingController();
  final _codeField = TextEditingController();
  final _progressClock = Stopwatch();
  late Future<CloudResourceCatalog> _catalogData = _mergedCatalog();
  final _catalogUpdates = <String, CloudResourceEntry>{};
  final _catalogErrors = <String, String>{};
  final _refreshingCatalogs = <String>{};
  ({Uri link, String? code})? _share;
  Uri? _attemptedShareLink;
  List<CloudShareItem> _files = const [];
  final _selected = <CloudShareItem>{};
  List<String> _folder = const [];
  bool _truncated = false;
  String? _inspectedCode;
  String? _message;
  String? _savedPath;
  List<({CloudShareItem item, String path})> _savedFiles = const [];
  String? _operation;
  CancellationToken? _libraryBatch;

  void _cancelOperation() {
    final batch = _libraryBatch;
    if (batch != null) {
      batch.cancel();
    } else {
      _module.cloudResources.cancel();
    }
  }

  int _received = 0;
  int? _total;
  int _tab = 0;
  bool _searchOpened = false;
  bool _catalogOpened = false;

  bool get _busy => _operation != null;
  bool get _active => mounted && !_access.isCancelled && _module.cloudsEnabled;
  bool get _codeChanged =>
      _share != null && _codeField.text.trim() != _inspectedCode;
  bool get _canDownload => !_busy && !_codeChanged;
  PublicationModule get _module => widget.module;
  bool get _canManageAccounts =>
      _active &&
      !_module.policy.supervision.enabled &&
      !_module.policy.supervision.corrupted;

  @override
  void dispose() {
    if (!_access.isCancelled && _busy) _cancelOperation();
    _linkField.dispose();
    _codeField.dispose();
    super.dispose();
  }

  Widget _guardOverlay(Widget child) => ListenableBuilder(
    listenable: _module.cloudAccess,
    child: child,
    builder: (context, content) {
      if (_active) return content!;
      final route = ModalRoute.of(context);
      if (route != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (route.isActive) route.navigator?.removeRoute(route);
        });
      }
      return const SizedBox.shrink();
    },
  );

  void _invalidate() {
    _share = null;
    _attemptedShareLink = null;
    _inspectedCode = null;
    _files = const [];
    _selected.clear();
    _folder = const [];
    _truncated = false;
    _message = null;
    _savedPath = null;
    _savedFiles = const [];
  }

  Future<void> _run(
    String operation,
    Future<void> Function() action, {
    bool shareHelp = true,
  }) async {
    if (!_active || _busy) return;
    setState(() {
      _operation = operation;
      _message = null;
      _savedPath = null;
      _savedFiles = const [];
      _received = 0;
      _total = null;
    });
    try {
      await action();
    } catch (error) {
      if (!mounted || !_active) return;
      // Parsing may itself be the reason the operation failed.
      final link = shareHelp ? (_share?.link ?? _attemptedShareLink) : null;
      final problem = error is PublicationFailure ? error.problem : null;
      final hint = link != null && problem != null
          ? _shareAccountHint(link, problem)
          : '';
      setState(() => _message = '${_errorMessage(error)}$hint');
      if (link != null && problem != null) {
        await showBaiduTokenGuideOnce(
          context,
          _module,
          link,
          problem,
          allowed: _shareGuideAllowed,
          wrap: _guardOverlay,
        );
      }
    } finally {
      if (_active) setState(() => _operation = null);
    }
  }

  Future<CloudShareListing> _previewShare(
    Uri link,
    String? code,
    CancellationToken token,
  ) async {
    _access.check();
    _module.requireCloudAccess(link.host);
    final detach = _access.listen(token.cancel);
    try {
      final listing = await _module.cloudShares.inspectTree(
        link,
        code,
        token,
        preview: true,
      );
      token.check();
      return listing;
    } finally {
      detach();
    }
  }

  Future<void> _inspect() => _run('正在解析分享', () async {
    final share = _requestedShare();
    _attemptedShareLink = share.link;
    if (isBaiduPublicationShare(share.link)) {
      _module.requireCloudAccess(share.link.host);
      _module.cloudShares.http.authorize(
        baiduPublicationSharePage(share.link, share.code),
      );
    }
    Future<CloudShareListing> inspect() =>
        _module.cloudResources.inspectTree(share.link, share.code);
    late final CloudShareListing listing;
    try {
      listing = await inspect();
    } on PublicationFailure catch (error) {
      if (error.problem != PublicationProblem.login ||
          PublicationShareProvider.of(share.link) !=
              PublicationShareProvider.pan123 ||
          !await _accountDialog(PublicationShareProvider.pan123)) {
        rethrow;
      }
      listing = await inspect();
    }
    if (!_active) return;
    final sameShare = _share == share;
    final selected = {if (sameShare) ..._selected.map(_fileKey)};
    setState(() {
      _share = share;
      _inspectedCode = _codeField.text.trim();
      _files = listing.files;
      _selected
        ..clear()
        ..addAll(_files.where((item) => selected.contains(_fileKey(item))));
      if (!sameShare || !_files.any((item) => item.inside(_folder))) {
        _folder = const [];
      }
      _truncated = listing.truncated;
      if (_files.isEmpty) _message = '没有可访问的文件';
    });
  });

  (CloudSharedFile, String) _fileKey(CloudShareItem item) =>
      (item.file, item.folders.join('\u0000'));

  ({Uri link, String? code}) _requestedShare() {
    final input = _readInput();
    final typedCode = _codeField.text.trim();
    if (typedCode.isEmpty && input.needsConfirmation) {
      throw const FormatException('发现多个提取码，请在提取码栏中填写正确的值');
    }
    if (typedCode.isNotEmpty &&
        !RegExp(r'^[A-Za-z0-9]{1,32}$').hasMatch(typedCode)) {
      throw const FormatException('提取码应由字母或数字组成');
    }
    return (link: input.link, code: typedCode.isEmpty ? input.code : typedCode);
  }

  Future<void> _manageAccounts() async {
    await _accountDialog();
  }

  Future<bool> _accountDialog([PublicationShareProvider? target]) async {
    void authorize() {
      _access.check();
      if (!_canManageAccounts) throw const RequestCancelled();
      _module.requireCloudAccess('网盘账号管理');
    }

    if (!_canManageAccounts) return false;
    final added = await showCloudDriveAccounts(
      context,
      _module.cloudAccounts,
      authorize,
      _module.cloudPrelogin,
      target: target,
      wrap: _guardOverlay,
    );
    if (_active) setState(() {});
    return _canManageAccounts && added == true;
  }

  Future<void> _saveAccountFile({bool quark = false}) async {
    if (_busy || !_canManageAccounts) return;
    final accounts = _module.cloudAccounts;
    Object? session() => quark ? accounts.quark : accounts.baiduToken;
    if (session() == null) await _manageAccounts();
    if (!mounted || !_canManageAccounts) return;
    final account = session();
    if (account == null) return;
    final service = quark ? '夸克' : '百度';
    final path = await _promptAccountPath(service);
    if (!mounted || !_canManageAccounts || path == null || path.isEmpty) return;
    if (session() != account) return;
    await _run('正在查找$service网盘账号文件', () async {
      _progressClock
        ..reset()
        ..start();
      final result = quark
          ? await _module.cloudResources.saveQuarkAccountFile(
              path,
              accounts.quark!,
              _progress,
            )
          : await _module.cloudResources.saveBaiduAccountFile(
              path,
              accounts.baiduToken!,
              _progress,
            );
      if (!_active || result == null) return;
      setState(() {
        _message = '已下载 1 个文件';
        _savedPath = result.destination;
        _savedFiles = [(item: result.item, path: result.path)];
      });
    }, shareHelp: false);
  }

  Future<String?> _promptAccountPath(String service) {
    var input = '';
    return showDialog<String>(
      context: context,
      builder: (dialog) => _guardOverlay(
        AlertDialog(
          title: Text('下载$service网盘账号文件'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('分享受限时，先在$service网盘中将文件转存到自己的账号，再填写转存后的完整路径。'),
              TextField(
                decoration: const InputDecoration(
                  labelText: '网盘文件路径',
                  hintText: '/资料/文件.zip',
                ),
                onChanged: (value) => input = value,
                onSubmitted: (value) => Navigator.pop(dialog, value.trim()),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, input.trim()),
              child: const Text('查找并下载'),
            ),
          ],
        ),
      ),
    );
  }

  Future<({String? token})?> _downloadAccess(Uri link) async {
    if (PublicationShareProvider.of(link) == PublicationShareProvider.tianyi &&
        _module.cloudAccounts.tianyi == null) {
      await _accountDialog(PublicationShareProvider.tianyi);
      if (!mounted || !_active || _module.cloudAccounts.tianyi == null) {
        return null;
      }
    }
    final token = _module.cloudAccounts.baiduToken;
    if (token != null && isBaiduPublicationShare(link)) return (token: token);
    return choosePublicationDownloadAccess(context, link, wrap: _guardOverlay);
  }

  Future<void> _addToLibrary(List<CloudShareItem> items) => _run(
    '正在创建图书下载任务',
    () async {
      final share = _share;
      if (share == null || widget.onOpenTasks == null || items.isEmpty) return;
      final access = await _downloadAccess(share.link);
      if (access == null || !_active || widget.onOpenTasks == null) return;
      final batch = _libraryBatch = CancellationToken();
      final unlink = _access.listen(batch.cancel);
      var queued = 0;
      try {
        for (final item in items) {
          if (!_active || widget.onOpenTasks == null) return;
          final file = sharedPublication(item.file);
          if (file == null) continue;
          try {
            batch.check();
            for (final folder in item.folders) {
              _module.requireCloudAccess(folder);
            }
            _module.requireCloudAccess(file.name);
            await _module.workflow.addSharedFile(
              share.link,
              file,
              code: share.code,
              baiduAccessToken: access.token,
              entryAccess: batch,
            );
          } on Exception catch (error) {
            if (!_active) return;
            setState(() {
              _selected.addAll(items.skip(queued));
              _message =
                  '已提交 $queued / ${items.length} 本。\n${_errorMessage(error)}';
            });
            return;
          }
          if (!_active) return;
          queued++;
          setState(() {
            _selected.remove(item);
            _operation = '已提交 $queued / ${items.length} 本';
          });
        }
        if (_active && queued > 0 && !batch.isCancelled) {
          widget.onOpenTasks?.call();
        }
      } finally {
        unlink();
        _libraryBatch = null;
      }
    },
  );

  Future<void> _save(List<CloudShareItem> items) => _run('选择目录并检查空间', () async {
    final share = _share;
    if (share == null || items.isEmpty) return;
    final access = await _downloadAccess(share.link);
    if (access == null || !_active) return;
    _progressClock
      ..reset()
      ..start();
    final result = await _module.cloudResources.saveBatch(
      share.link,
      share.code,
      items,
      _progress,
      login: (problem) async {
        if (!_active || !canRetryCloudLogin(share.link, problem)) return false;
        return _accountDialog(PublicationShareProvider.of(share.link));
      },
      baiduAccessToken: access.token,
    );
    if (!mounted || !_active || result == null) return;
    final completed = result.saved.length;
    final failure = result.failure;
    final accountHint = failure is PublicationFailure
        ? _shareAccountHint(share.link, failure.problem)
        : '';
    setState(() {
      _selected.removeAll(result.saved);
      if (failure != null) {
        _selected.addAll(items.where((item) => !result.saved.contains(item)));
      }
      _message = failure == null
          ? '已下载 $completed 个文件'
          : '已保存 $completed / ${items.length} 个文件。\n'
                '${items[completed].file.name}：${_errorMessage(failure)}$accountHint';
      _savedPath = result.destination;
      _savedFiles = [
        for (final (index, item) in result.saved.indexed)
          (item: item, path: result.savedPaths[index]),
      ];
    });
    if (failure case PublicationFailure(:final problem)) {
      await showBaiduTokenGuideOnce(
        context,
        _module,
        share.link,
        problem,
        allowed: _shareGuideAllowed,
        wrap: _guardOverlay,
      );
    }
  });

  Future<void> _openSaved(String destination, {bool folder = false}) async {
    final files = _savedFiles
        .where(
          (entry) =>
              _allowed(entry.item.file.name) &&
              entry.item.folders.every(_allowed),
        )
        .toList();
    if (files.isEmpty) return;
    final file = await choosePublicationValue(
      context,
      folder ? '选择要定位的文件' : '选择要打开的文件',
      files,
      (entry) => [...entry.item.folders, entry.item.file.name].join(' / '),
      wrap: _guardOverlay,
    );
    if (!mounted || !_active || file == null) return;
    try {
      _module.requireCloudAccess(file.item.file.name);
      for (final name in file.item.folders) {
        _module.requireCloudAccess(name);
      }
      if (Platform.isAndroid) {
        await VideoFiles.openCloudResource(destination, file.path);
      } else if (Platform.isWindows &&
          (folder || !canOpenCloudFile(file.path))) {
        if (!folder) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('此类型的文件请在文件夹中确认后自行打开。')));
        }
        await Process.start('explorer.exe', ['/select,', file.path]);
      } else if (!await launchUrl(
        folder ? Uri.directory(p.dirname(file.path)) : Uri.file(file.path),
        mode: LaunchMode.externalApplication,
      )) {
        throw const FormatException('无法打开已保存的文件');
      }
    } catch (_) {
      if (_active) setState(() => _message = '无法打开已保存的文件或目录');
    }
  }

  String _shareAccountHint(Uri link, PublicationProblem problem) {
    if (isBaiduTokenRefusal(link, problem)) {
      return '\n可打开官方分享页验证或转存。转存后可用「下载百度账号文件」。';
    }
    if (PublicationShareProvider.of(link) == PublicationShareProvider.quark &&
        (problem == PublicationProblem.guestLimit ||
            problem == PublicationProblem.login)) {
      return '\n请打开夸克分享页登录并转存，随后选择「下载夸克账号文件」。';
    }
    return '';
  }

  void _progress(CloudBatchProgress progress) {
    if (!_active) return;
    final (
      index: index,
      count: count,
      name: name,
      received: received,
      total: total,
    ) = progress;
    if (received != 0 &&
        received != total &&
        _progressClock.elapsedMilliseconds < 100) {
      return;
    }
    _progressClock.reset();
    setState(() {
      final stage = received == 0 && total < 0
          ? '正在准备'
          : received == total
          ? '正在保存'
          : '正在下载';
      _operation = '$stage ${index + 1} / $count · $name';
      _received = received;
      _total = total < 0 ? null : total;
    });
  }

  Future<void> _select(Uri link, [String? code]) async {
    if (!_active || _busy) return;
    setState(() {
      _tab = 0;
      _linkField.text = link.toString();
      _codeField.text = code ?? '';
      _invalidate();
    });
    await _inspect();
  }

  Future<void> _pasteSearchShare() async {
    if (!_active || _busy) return;
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim();
    if (!mounted || !_active || _busy) return;
    if (text == null || text.isEmpty || text.length > 16384) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('请先复制一条网盘分享链接或分享文本')));
      return;
    }
    setState(() {
      _tab = 0;
      _linkField.text = text;
      _codeField.clear();
      _invalidate();
    });
    await _inspect();
  }

  PublicationShareInput _readInput() =>
      publicationShareInputs(_linkField.text).singleOrNull ??
      (throw const FormatException('请一次输入一个分享链接'));

  Future<void> _openSharePage() async {
    if (!_active) return;
    try {
      final parsed = _readInput();
      if (isBaiduPublicationShare(parsed.link)) {
        final share = _requestedShare();
        await _open(baiduPublicationSharePage(share.link, share.code), '百度网盘');
        return;
      }
      if (PublicationShareProvider.of(parsed.link) ==
          PublicationShareProvider.quark) {
        final share = _requestedShare();
        final code = share.code;
        await _open(
          code == null
              ? share.link
              : share.link.replace(
                  queryParameters: {...share.link.queryParameters, 'pwd': code},
                ),
          '夸克网盘',
        );
        return;
      }
      final original = Uri.tryParse(_linkField.text.trim());
      final link =
          original != null &&
              original.scheme == parsed.link.scheme &&
              original.host == parsed.link.host &&
              original.port == parsed.link.port &&
              original.path == parsed.link.path
          ? original
          : parsed.link;
      await _open(link, '分享页');
    } on FormatException catch (error) {
      if (_active) setState(() => _message = error.message);
    }
  }

  Future<void> _open(Uri link, String name) async {
    if (!_active) return;
    try {
      _module.requireCloudAccess('$name ${link.host}');
      validatePublicationAddress(link);
      _module.cloudShares.http.authorize(link);
      if (await launchUrl(link, mode: LaunchMode.externalApplication)) return;
      throw const FormatException('无法打开浏览器');
    } catch (error) {
      if (mounted && _active) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(_errorMessage(error))));
      }
    }
  }

  bool _allowed(String text) => _active && _module.policy.textAllowed(text);

  bool _shareGuideAllowed(String text) {
    if (!_active) return false;
    try {
      _module.requireCloudAccess(text);
      return true;
    } on Exception {
      return false;
    }
  }

  Future<CloudResourceCatalog> _mergedCatalog() async {
    final (builtin, nav, shared) = await (
      CloudResourceCatalog.load(),
      _module.cloudNavHub.load().then<CloudResourceEntry?>(
        (value) => value,
        onError: (Object _) => null,
      ),
      Future.wait(CloudSharedCatalog.values.map(_module.cloudCatalogs.load)),
    ).wait;
    return CloudResourceCatalog(builtin.source, [
      ...builtin.categories,
      ...shared,
      nav ?? CloudResourceEntry('导航森林', navHubHome, const []),
    ]);
  }

  Future<void> _refreshCatalog(String name) async {
    if (!_active || _refreshingCatalogs.contains(name)) return;
    setState(() {
      _refreshingCatalogs.add(name);
      _catalogErrors.remove(name);
    });
    try {
      _module.requireCloudAccess(name);
      final shared = CloudSharedCatalog.named(name);
      final entry = shared == null
          ? await _module.cloudNavHub.refresh()
          : await _module.cloudCatalogs.refresh(shared);
      if (!_active) return;
      setState(() => _catalogUpdates[name] = entry);
    } on Exception catch (error) {
      if (!_active) return;
      setState(() => _catalogErrors[name] = _errorMessage(error));
    } finally {
      if (_active) setState(() => _refreshingCatalogs.remove(name));
    }
  }

  void _selectTab(int tab) {
    if (!_active) return;
    setState(() {
      _tab = tab;
      if (tab == 1) _searchOpened = true;
    });
    if (tab == 2 && !_catalogOpened) {
      _catalogOpened = true;
      unawaited(_syncMissingCatalogs());
    }
  }

  void _focusSearch() {
    if (_busy || !_canManageAccounts) return;
    if (_tab != 1) _selectTab(1);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_active && _tab == 1) _search.currentState?.focusSearch();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _syncMissingCatalogs() async {
    try {
      final catalog = await _catalogData;
      if (!_active) return;
      for (final entry in catalog.categories) {
        if (entry.name == '导航森林' ||
            (entry.rows.isEmpty &&
                CloudSharedCatalog.named(entry.name) != null)) {
          unawaited(_refreshCatalog(entry.name));
        }
      }
    } on Exception {
      // The resource library shows initial load failures in its own view.
    }
  }

  @override
  Widget build(BuildContext context) => !_active
      ? const SizedBox.shrink()
      : ModuleSearchTarget(
          path: '/cloud-resources',
          onSearch: _focusSearch,
          child: _body(),
        );

  Widget _body() => ListenableBuilder(
    listenable: _module.policy,
    builder: (context, _) {
      final supervision = _module.policy.supervision;
      if (supervision.enabled || supervision.corrupted) {
        return const Center(child: Text('当前内容策略限制此操作'));
      }
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: SegmentedButton<int>(
              segments: const [
                ButtonSegment(
                  value: 0,
                  icon: Icon(Icons.cloud_download_outlined),
                  label: Text('链接下载'),
                ),
                ButtonSegment(value: 1, label: Text('搜索发现')),
                ButtonSegment(
                  value: 2,
                  icon: Icon(Icons.folder_outlined),
                  label: Text('资源库'),
                ),
              ],
              selected: {_tab},
              onSelectionChanged: _busy
                  ? null
                  : (selection) => _selectTab(selection.single),
            ),
          ),
          Expanded(
            child: IndexedStack(
              index: _tab,
              children: [
                _segment(0, _downloadView()),
                _segment(
                  1,
                  _searchOpened
                      ? CloudResourceSearchView(
                          key: _search,
                          search: _module.cloudSearch,
                          store: _module.store,
                          access: _access,
                          wrapOverlay: _guardOverlay,
                          allowed: _allowed,
                          open: _open,
                          parse: _select,
                          pasteShare: _pasteSearchShare,
                          inspect: _previewShare,
                          manageAccounts: _manageAccounts,
                        )
                      : const SizedBox.shrink(),
                ),
                _segment(
                  2,
                  _catalogOpened
                      ? CloudResourceCatalogView(
                          catalog: _catalogData,
                          onRetry: () {
                            setState(() => _catalogData = _mergedCatalog());
                            unawaited(_syncMissingCatalogs());
                          },
                          allowed: _allowed,
                          open: _open,
                          parse: _select,
                          updates: Map.unmodifiable(_catalogUpdates),
                          refreshing: _refreshingCatalogs,
                          errors: _catalogErrors,
                          onRefresh: _refreshCatalog,
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          ),
        ],
      );
    },
  );

  Widget _segment(int index, Widget child) => TickerMode(
    enabled: _tab == index,
    child: ExcludeFocus(
      excluding: _tab != index,
      child: widget.wrapList?.call(child) ?? child,
    ),
  );

  Widget _downloadView() {
    final provider = PublicationShareProvider.of(_share?.link ?? Uri());
    final browserOnly = provider.previewsFiles && !provider.listsFiles;
    final allowed = _files
        .where(
          (item) => _allowed(item.file.name) && item.folders.every(_allowed),
        )
        .toList();
    final inside = allowed.where((item) => item.inside(_folder)).toList();
    final selected = allowed.where(_selected.contains).toList();
    final folders = <String, List<CloudShareItem>>{};
    final files = <CloudShareItem>[];
    for (final item in inside) {
      if (item.folders.length == _folder.length) {
        files.add(item);
      } else {
        (folders[item.folders[_folder.length]] ??= []).add(item);
      }
    }
    final rows = folders.entries.toList(growable: false);
    return ListView.builder(
      key: ValueKey(_folder.join('/')),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
      itemCount: rows.length + files.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _downloadControls(),
              if (_truncated) const Text('目录较大，已显示部分文件。'),
              if (browserOnly) const Text('下载请打开原分享。'),
              if (allowed.isNotEmpty)
                _selectionControls(inside, selected, canDownload: !browserOnly),
            ],
          );
        }
        if (index <= rows.length) {
          final folder = rows[index - 1];
          return _folderTile(
            folder.key,
            folder.value,
            canDownload: !browserOnly,
          );
        }
        final item = files[index - rows.length - 1];
        return browserOnly
            ? ListTile(title: Text(item.file.name))
            : _fileTile(item);
      },
    );
  }

  Widget _selectionControls(
    List<CloudShareItem> inside,
    List<CloudShareItem> selected, {
    required bool canDownload,
  }) {
    final books = selected
        .where((item) => sharedPublication(item.file) != null)
        .toList();
    final all = inside.isNotEmpty && inside.every(_selected.contains);
    return Wrap(
      spacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (_folder.isNotEmpty)
          TextButton.icon(
            onPressed: _busy
                ? null
                : () => setState(
                    () => _folder = _folder.sublist(0, _folder.length - 1),
                  ),
            icon: const Icon(Icons.arrow_upward),
            label: const Text('上一级'),
          ),
        if (_folder.isNotEmpty)
          PopupMenuButton<int>(
            tooltip: '跳转到上层目录',
            onSelected: (depth) =>
                setState(() => _folder = _folder.sublist(0, depth)),
            enabled: !_busy,
            itemBuilder: (_) => [
              const PopupMenuItem(value: 0, child: Text('分享根目录')),
              for (var index = 0; index < _folder.length - 1; index++)
                PopupMenuItem(value: index + 1, child: Text(_folder[index])),
            ],
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Text(
                _folder.join(' / '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        if (canDownload)
          TextButton(
            onPressed: _busy || inside.isEmpty || _truncated && !all
                ? null
                : () => _mark(inside, !all),
            child: Text(all ? '取消全选当前目录' : '全选当前目录'),
          ),
        if (canDownload && selected.isNotEmpty) ...[
          FilledButton.tonalIcon(
            onPressed: _canDownload ? () => _save(selected) : null,
            icon: const Icon(Icons.download_outlined),
            label: Text('下载所选（${selected.length}）'),
          ),
          if (widget.onOpenTasks != null && books.isNotEmpty)
            FilledButton.tonalIcon(
              onPressed: _canDownload ? () => _addToLibrary(books) : null,
              icon: const Icon(Icons.library_add_outlined),
              label: Text('下载并入库（${books.length} 本）'),
            ),
          TextButton(
            onPressed: _busy ? null : () => setState(_selected.clear),
            child: const Text('清空选择'),
          ),
        ],
      ],
    );
  }

  void _mark(List<CloudShareItem> files, bool selected) => setState(() {
    if (selected) {
      _selected.addAll(files);
    } else {
      _selected.removeAll(files);
    }
  });

  Widget _folderTile(
    String name,
    List<CloudShareItem> files, {
    required bool canDownload,
  }) {
    final marked = files.where(_selected.contains).length;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: !canDownload
          ? const Icon(Icons.folder_outlined)
          : Checkbox(
              value: marked == 0
                  ? false
                  : marked == files.length
                  ? true
                  : null,
              tristate: true,
              semanticLabel: '选择文件夹 $name',
              onChanged: _busy || _truncated
                  ? null
                  : (_) => _mark(files, marked != files.length),
            ),
      title: Text(name),
      subtitle: Text('${files.length} 个文件'),
      trailing: !canDownload
          ? null
          : IconButton(
              tooltip: '下载文件夹',
              onPressed: _canDownload && !_truncated
                  ? () => _save(files)
                  : null,
              icon: const Icon(Icons.folder_copy_outlined),
            ),
      onTap: _busy ? null : () => setState(() => _folder = [..._folder, name]),
    );
  }

  Widget _downloadControls() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      TextField(
        controller: _linkField,
        decoration: const InputDecoration(
          labelText: '网盘分享链接',
          hintText: '粘贴网盘链接或含提取码的分享文本',
        ),
        enabled: !_busy,
        keyboardType: TextInputType.url,
        maxLines: 2,
        onChanged: (_) => setState(_invalidate),
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _codeField,
        decoration: const InputDecoration(labelText: '提取码（如需要）'),
        enabled: !_busy,
        obscureText: true,
        autocorrect: false,
        enableSuggestions: false,
        textInputAction: TextInputAction.go,
        onChanged: (_) => setState(() => _message = null),
        onSubmitted: (_) => _inspect(),
      ),
      const SizedBox(height: 12),
      Wrap(
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          FilledButton.icon(
            onPressed: _busy ? null : _inspect,
            icon: const Icon(Icons.link),
            label: const Text('解析分享'),
          ),
          if (!_busy && _linkField.text.trim().isNotEmpty)
            TextButton.icon(
              onPressed: _openSharePage,
              icon: const Icon(Icons.open_in_new),
              label: const Text('打开分享页'),
            ),
          if (!_busy && _canManageAccounts)
            TextButton.icon(
              onPressed: _manageAccounts,
              icon: const Icon(Icons.manage_accounts_outlined),
              label: const Text('网盘账号'),
            ),
          if (!_busy && _canManageAccounts)
            TextButton.icon(
              onPressed: _saveAccountFile,
              icon: const Icon(Icons.cloud_download_outlined),
              label: const Text('下载百度账号文件'),
            ),
          if (!_busy && _canManageAccounts)
            TextButton.icon(
              onPressed: () => _saveAccountFile(quark: true),
              icon: const Icon(Icons.cloud_download_outlined),
              label: const Text('下载夸克账号文件'),
            ),
          if (_busy)
            TextButton(onPressed: _cancelOperation, child: const Text('取消')),
        ],
      ),
      if (_codeChanged) const Text('提取码已修改，重新解析后可继续下载。'),
      if (_busy) ...[
        const SizedBox(height: 12),
        Text(_allowed(_operation!) ? _operation! : '正在处理网盘文件'),
        Text(
          _libraryBatch == null
              ? '关闭此页会取消当前操作，已保存的文件会保留。'
              : '取消后不再提交新任务，已提交的图书可在下载任务中管理。',
        ),
        if (_total case final int total)
          Text(
            '${_bytes(_received)} / ${_bytes(total)}'
            '${total > 0 ? ' · ${(_received * 100 ~/ total).clamp(0, 100)}%' : ''}',
          )
        else if (_received > 0)
          Text('已接收 ${_bytes(_received)}'),
        LinearProgressIndicator(
          value: _total == null
              ? null
              : _total == 0
              ? 1
              : _received / _total!,
        ),
      ],
      if (_message case final String message) ...[
        const SizedBox(height: 12),
        Text(
          _allowed(message) ? message : '网盘操作未完成',
          style: Theme.of(context).textTheme.bodyLarge,
        ),
      ],
      if (_savedPath case final String path when _savedFiles.isNotEmpty) ...[
        if (!Platform.isAndroid) SelectableText(path),
        Wrap(
          spacing: 8,
          children: [
            TextButton.icon(
              onPressed: () => _openSaved(path),
              icon: const Icon(Icons.open_in_new),
              label: const Text('打开文件'),
            ),
            if (!Platform.isAndroid)
              TextButton.icon(
                onPressed: () => _openSaved(path, folder: true),
                icon: const Icon(Icons.folder_open_outlined),
                label: const Text('打开文件夹'),
              ),
          ],
        ),
      ],
      if ((_share?.link ?? _attemptedShareLink) case final Uri link
          when widget.onOpenLibrary != null &&
              _message != null &&
              _savedPath == null &&
              isBaiduPublicationShare(link))
        TextButton.icon(
          onPressed: _busy ? null : widget.onOpenLibrary,
          icon: const Icon(Icons.library_books_outlined),
          label: const Text('前往书库导入已下载的图书'),
        ),
    ],
  );

  Widget _fileTile(CloudShareItem item) {
    final file = item.file;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Checkbox(
        value: _selected.contains(item),
        semanticLabel: '选择文件 ${file.name}',
        onChanged: _busy ? null : (value) => _mark([item], value == true),
      ),
      title: Text(file.name),
      subtitle: Text(file.bytes == null ? '下载前获取大小' : _bytes(file.bytes!)),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (sharedPublication(file) != null && widget.onOpenTasks != null)
            IconButton(
              tooltip: '下载并加入书库',
              icon: const Icon(Icons.library_add_outlined),
              onPressed: _canDownload ? () => _addToLibrary([item]) : null,
            ),
          IconButton(
            tooltip: '选择目录并下载',
            icon: const Icon(Icons.download_outlined),
            onPressed: _canDownload ? () => _save([item]) : null,
          ),
        ],
      ),
    );
  }

  String _errorMessage(Object error) => switch (error) {
    PublicationFailure(
      problem: PublicationProblem.diskFull,
      spaceShortfall: final space?,
    ) =>
      '剩余空间不足，需要 ${_bytes(space.requiredBytes)}，可用 ${_bytes(space.availableBytes)}',
    PublicationFailure(:final problem) => problem.label,
    RequestCancelled() => '已取消',
    FormatException(:final message, source: null) => message,
    FormatException() => '分享内容格式不正确，请检查链接或稍后重试',
    PlatformException(code: 'publication_directory_permission') =>
      PublicationProblem.directoryPermission.label,
    PlatformException(code: 'publication_destination_conflict') =>
      PublicationProblem.destinationConflict.label,
    PlatformException(code: 'publication_disk_full') =>
      PublicationProblem.diskFull.label,
    FileSystemException() ||
    PlatformException() => PublicationProblem.storage.label,
    _ => '网盘操作未完成，请重试',
  };

  String _bytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1 << 20) return '${(bytes / 1024).toStringAsFixed(1)} KiB';
    if (bytes < 1 << 30) return '${(bytes / (1 << 20)).toStringAsFixed(1)} MiB';
    return '${(bytes / (1 << 30)).toStringAsFixed(1)} GiB';
  }
}
