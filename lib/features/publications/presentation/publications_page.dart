import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/module_search.dart';
import '../../../app/reading_navigation.dart';
import '../../../core/network/cancellation_token.dart';
import '../../../core/platform/platform_services.dart';
import '../../../core/platform/protected_book_export.dart';
import '../../books/data/books_repository.dart';
import '../../books/data/local_book.dart' show maxLocalBookBytes;
import '../../books/domain/rich_document_access.dart';
import '../../books/presentation/book_page_route.dart';
import '../../books/presentation/rich_reader_page.dart';
import '../application/publication_collections.dart';
import '../application/publication_discovery.dart';
import '../application/publication_library.dart';
import '../application/publication_module.dart';
import '../application/publication_output.dart';
import '../application/publication_workflow.dart';
import '../data/publication_documents.dart';
import '../data/publication_bookstack_reader.dart';
import '../data/publication_http.dart';
import '../data/publication_kgbook_rows.dart';
import '../data/publication_share.dart';
import '../data/publication_share_provider.dart';
import '../data/publication_sources.dart';
import '../data/publication_website_target.dart';
import '../data/publication_work_file.dart';
import '../data/publication_zip.dart';
import '../data/publication_zlibrary_catalogue.dart';
import '../domain/acquisition_task.dart';
import '../domain/publication.dart';
import '../domain/publication_library.dart';
import '../domain/share_text.dart';
import 'baidu_token_guide.dart';
import 'cloud_drive_accounts_dialog.dart';
import 'publication_book_lists_page.dart';
import 'publication_bookstack_page.dart';
import 'publication_catalog_view.dart';
import 'publication_channel_picker.dart';
import 'publication_rule_editor.dart';
import 'publication_dialogs.dart';
import 'publication_edition_dialogs.dart';
import 'publication_management_view.dart';
import 'publication_sources_view.dart';
import 'publication_website_panel.dart';
import 'publication_zlibrary_login.dart';

part 'publication_reader_flow.dart';
part 'publication_acquisition_flow.dart';

enum PublicationPageEntry {
  library(1),
  tasks(2),
  sources(3);

  const PublicationPageEntry(this.tab);
  final int tab;
}

class PublicationsPage extends StatefulWidget {
  const PublicationsPage({
    super.key,
    required this.module,
    required this.books,
    required this.platform,
    this.visible = true,
    this.onBack,
    this.entry,
  });
  final PublicationModule module;
  final BooksRepository books;
  final PlatformServices platform;
  final bool visible;
  final VoidCallback? onBack;
  final PublicationPageEntry? entry;
  @override
  State<PublicationsPage> createState() => _PublicationsPageState();
}

class _PublicationsPageState extends State<PublicationsPage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _tabs = TabController(
    length: 4,
    vsync: this,
    initialIndex: _tabIndex,
  );
  final _catalog = GlobalKey<PublicationCatalogViewState>();
  final _passwords = <String, ({String? zip, String? pdf})>{};
  List<PublicationHolding> _holdings = [];
  List<AcquisitionTask> _tasks = [];
  int _hiddenHoldings = 0, _hiddenTasks = 0;
  List<PublicationSourceStatus> _sources = [];
  List<PublicationGroup> _groups = [];
  PublicationChannelGroups _channelGroups = {};
  (String, int)? _channelRequest;
  (PublicationEdition, int)? _discoveryRequest;
  ({int used, int reserved, int limit})? _usage;
  Timer? _poll;
  late final StreamSubscription<void> _sourceChanges;
  late final StreamSubscription<void> _taskChanges;
  int _policyRevision = 0;
  int _publicationRevision = 0;
  int _discoverySearchSerial = 0;
  late int _tabIndex = widget.entry?.tab ?? 0;
  int? _returnTab;
  int _sourceRead = 0;
  String? _loadError;
  bool _loaded = false,
      _active = false,
      _refreshing = false,
      _refreshPending = false,
      _hasDirectory = false;
  bool _resumed = true;
  CancellationToken? _shareInspection;
  String? _activeLabel;
  ({String id, Uri? link, String? code})? _pendingCloudTask;
  PublicationModule get _module => widget.module;
  bool get _publicationAvailable => mounted && _module.publicationsEnabled;
  bool _publicationRequestCurrent(int revision) =>
      _publicationAvailable && revision == _publicationRevision;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _tabs.addListener(_tabChanged);
    _module.policy.addListener(_policyChanged);
    _module.publicationAccessChanges.addListener(_publicationAccessChanged);
    _module.legacy.vault.addListener(_policyChanged);
    _sourceChanges = _module.store.db
        .changesFor(const {'publication_source_settings'})
        .listen((_) => unawaited(_refreshSources().catchError((Object _) {})));
    _taskChanges = _module.store.db
        .changesFor({'publication_tasks', 'publication_shelf'})
        .listen((_) {
          if (_hasOngoingTasks) return;
          if (widget.visible && _resumed && !_refreshing) {
            unawaited(_refresh());
          } else if (widget.visible && _resumed) {
            _refreshPending = true;
          }
        });
    _visibility();
    unawaited(_refresh(initial: true));
  }

  @override
  void didUpdateWidget(covariant PublicationsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible &&
        (!oldWidget.visible || oldWidget.entry != widget.entry)) {
      if (widget.entry?.tab case final index?) {
        if (oldWidget.visible) {
          _openTab(index);
        } else {
          _returnTab = null;
          _tabs.animateTo(index);
        }
      }
    }
    if (oldWidget.visible != widget.visible) _visibility();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setState(() => _resumed = state == AppLifecycleState.resumed);
    _visibility();
  }

  void _tabChanged() {
    if (_tabIndex == _tabs.index) return;
    if (_tabs.index != 2) _pendingCloudTask = null;
    setState(() => _tabIndex = _tabs.index);
    if (_tabIndex == 3) _checkSources();
  }

  void _openTab(int index, {Duration? duration}) {
    if (_tabs.index == index) return;
    _returnTab = _tabs.index;
    _tabs.animateTo(index, duration: duration);
  }

  void _focusSearch() {
    if (!widget.visible || !_loaded || _loadError != null) return;
    _openTab(0, duration: Duration.zero);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.visible && _tabIndex == 0) {
        _catalog.currentState?.focusSearch();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _back() {
    FocusScope.of(context).unfocus();
    if (_tabs.index == 0 && _catalog.currentState?.goBack() == true) return;
    final previous = _returnTab;
    _returnTab = null;
    if (previous != null && previous != _tabs.index) {
      _tabs.animateTo(previous);
    } else if (widget.entry?.tab == _tabs.index && widget.onBack != null) {
      widget.onBack!();
    } else if (_tabs.index != 0) {
      _tabs.animateTo(0);
    } else {
      widget.onBack?.call();
    }
  }

  void _visibility() {
    _poll?.cancel();
    if (!_publicationAvailable || !widget.visible || !_resumed) {
      if (!_publicationAvailable || !widget.visible) _pendingCloudTask = null;
      _shareInspection?.cancel();
      return;
    }
    if (_loaded) {
      unawaited(_refresh());
      _checkSources();
    }
    _poll = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_hasOngoingTasks) {
        unawaited(_refresh());
      }
    });
  }

  bool get _hasOngoingTasks => _tasks.any(
    (task) => switch (task.state) {
      AcquisitionState.resolving ||
      AcquisitionState.downloading ||
      AcquisitionState.importing => true,
      AcquisitionState.waiting => task.problem == null,
      AcquisitionState.downloaded =>
        task.problem == null && task.candidate.format != PublicationFormat.zip,
      _ => false,
    },
  );

  void _checkSources() {
    if (!_publicationAvailable ||
        !_loaded ||
        !widget.visible ||
        !_resumed ||
        _tabIndex != 3) {
      return;
    }
    unawaited(
      _module.policy.settings
          .runAutomatic(
            (s) => s.publicationsEnabled && s.publicationAutoCheckEnabled,
            (token) => _module.discovery.checkDue(cancellation: token),
          )
          .catchError((Object _) {}),
    );
  }

  Future<void> _refreshSources() async {
    if (!_publicationAvailable) return;
    final read = ++_sourceRead;
    final sources = await _module.discovery.sources();
    if (!_publicationAvailable || read != _sourceRead) return;
    final previous = {for (final item in _sources) item.source.id: item};
    setState(() => _sources = sources);
    if (!_loaded || !widget.visible || !_resumed) return;
    final paused = sources
        .where(
          (item) => item.paused && previous[item.source.id]?.paused != true,
        )
        .firstOrNull;
    if (paused != null) {
      _notice(
        '${paused.source.name}已暂停检索 · '
        '${publicationSourceProblemLabel(paused.problem!)}',
      );
    }
  }

  void _policyChanged() {
    _pendingCloudTask = null;
    _shareInspection?.cancel();
    _passwords.clear();
    if (!mounted) return;
    setState(() {
      _policyRevision++;
      _holdings = [];
      _tasks = [];
      _hiddenHoldings = 0;
      _hiddenTasks = 0;
      _groups = [];
      _discoveryRequest = null;
      _channelRequest = null;
    });
    unawaited(_refresh());
  }

  void _publicationAccessChanged() {
    _publicationRevision++;
    _policyRevision++;
    _shareInspection?.cancel();
    _passwords.clear();
    _visibility();
  }

  Widget Function(Widget) _overlayGuard() {
    final revision = _publicationRevision;
    final module = _module;
    return (child) => ListenableBuilder(
      listenable: module.publicationAccessChanges,
      child: child,
      builder: (context, content) {
        if (module.publicationsEnabled && revision == _publicationRevision) {
          return content!;
        }
        final route = ModalRoute.of(context);
        if (route != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (route.isActive) route.navigator?.removeRoute(route);
          });
        }
        return const SizedBox.shrink();
      },
    );
  }

  Future<void> _refresh({bool initial = false}) async {
    if (!_publicationAvailable || _refreshing) return;
    _refreshing = true;
    final revision = _policyRevision;
    try {
      await _module.workflow.initialize();
      final (
        shelf,
        storedTasks,
        usage,
        directory,
        groups,
        channelGroups,
        _,
      ) = await (
        _module.library.shelfVisibility(),
        _module.store.tasks(),
        _module.space.usage(),
        _module.store.preference(PublicationOutput.directoryPreference),
        _module.collections.groups(),
        initial ? _readChannelGroups() : Future.value(null),
        initial ? _refreshSources() : Future<void>.value(),
      ).wait;
      final tasks = storedTasks
          .where(
            (task) =>
                !_module.policy.supervision.enabled &&
                !_module.policy.supervision.corrupted &&
                _module.policy.textAllowed(
                  '${task.edition.title} ${task.edition.author}',
                ),
          )
          .toList();
      if (!mounted || revision != _policyRevision) return;
      setState(() {
        _holdings = shelf.entries;
        _hiddenHoldings = shelf.hidden;
        _tasks = tasks;
        _hiddenTasks = storedTasks.length - tasks.length;
        _groups = groups;
        if (channelGroups != null) _channelGroups = channelGroups;
        _usage = usage;
        _hasDirectory = directory?.isNotEmpty == true;
        _loaded = true;
        _loadError = null;
      });
      if (initial) _checkSources();
      _offerCloudLogin(tasks);
      scheduleBaiduTaskTokenGuide(
        context,
        _module,
        tasks,
        () => widget.visible && _resumed && !_active && _tabIndex == 2,
      );
    } catch (error) {
      if (mounted && revision == _policyRevision) {
        setState(() => _loadError = _message(error));
      }
    } finally {
      _refreshing = false;
      if (mounted && (revision != _policyRevision || _refreshPending)) {
        _refreshPending = false;
        unawaited(_refresh(initial: !_loaded));
      }
    }
  }

  Future<PublicationChannelGroups> _readChannelGroups() async {
    final saved = await _module.store.preference(
      publicationChannelGroupsPreference,
    );
    if (saved == null) return {};
    try {
      final data = jsonDecode(saved);
      if (data is Map<String, dynamic>) {
        return {
          for (final entry in data.entries)
            if (entry.value is List)
              entry.key: (entry.value as List).whereType<String>().toSet(),
        };
      }
    } on FormatException {
      return {};
    }
    return {};
  }

  Future<void> _manageChannelGroups() async {
    final groups = await managePublicationChannelGroups(
      context,
      _channelGroups,
      _sources
          .where((item) => _module.discovery.manageable(item.source))
          .toList(),
    );
    if (groups == null || !mounted) return;
    await _module.store.setPreference(
      publicationChannelGroupsPreference,
      jsonEncode(groups.map((key, ids) => MapEntry(key, ids.toList()))),
    );
    if (mounted) setState(() => _channelGroups = groups);
  }

  void _enterChannel(String id) {
    if (!_publicationAvailable) return;
    setState(() {
      _discoveryRequest = null;
      _channelRequest = (id, ++_discoverySearchSerial);
    });
    _openTab(0);
  }

  Future<void> _run(Future<void> Function() action, {String? label}) async {
    if (!_publicationAvailable) return;
    if (_active) {
      _notice(_activeLabel ?? '正在处理上一项操作');
      return;
    }
    setState(() {
      _active = true;
      _activeLabel = label;
    });
    try {
      await action();
    } on BookExportCancelled {
      return;
    } on RequestCancelled {
      _notice('图书操作已中止');
    } catch (error) {
      _notice(_message(error));
    } finally {
      if (mounted) {
        setState(() {
          _active = false;
          _activeLabel = null;
        });
      }
      if (mounted) await _refresh();
    }
  }

  void _updateAcquisition(VoidCallback change) => setState(change);

  Future<void> _addLegacy() async {
    final items = await _module.library.legacyBooks();
    if (!mounted) return;
    if (items.isEmpty) {
      _notice('原书库没有可加入的 EPUB 或 PDF');
      return;
    }
    final book = await choosePublicationValue(
      context,
      '选择原书库图书',
      items,
      (item) => item.title,
    );
    if (book != null) await _module.library.attachLegacy(book);
  }

  Future<void> _shelfAction(PublicationHolding item, String action) async {
    switch (action) {
      case 'group':
        await _moveToGroup(item);
      case 'finished':
        await _module.collections.setFinished(item, !item.finished);
      case 'delete':
        if (await confirmPublicationDelete(context, '删除本地副本', '书目、进度和笔记会保留。')) {
          await _module.library.deleteFile(item);
        }
      case 'remove':
        if (!await confirmPublicationDelete(
              context,
              '从书库移除《${item.edition.title}》？',
              '本地文件、阅读进度和笔记会保留。',
              action: '移除书目',
            ) ||
            !mounted) {
          return;
        }
        await _module.library.remove(item);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text('已从书库移除'),
              action: SnackBarAction(
                label: '撤销',
                onPressed: () =>
                    _run(() => _module.library.restoreRemoved(item)),
              ),
            ),
          );
        }
      case 'keep':
        await _module.library.setKept(item, !item.kept);
      case 'export':
        await _withPdfPassword(
          (password) => _module.output.exportBook(item, password: password),
        );
      case 'readEdition':
        await _readPublicationEditions(item);
      case 'backupWork':
        final saved = await _withPdfPassword((password) async {
          await _module.output.exportWork(item, password: password);
          return true;
        });
        if (saved == true && mounted) _notice('已保存作品包');
      case 'exportWorkArchive':
        await _module.output.exportStoredArchive(item);
        _notice('已另存 ZIP 原包');
      case 'removeWorkArchive':
        if (await confirmPublicationDelete(
              context,
              '移除 ZIP 原包',
              '包内已入库的图书和阅读记录会保留。',
              wrap: _overlayGuard(),
            ) &&
            _publicationAvailable) {
          await _module.library.removeWorkArchive(item);
        }
      case 'save':
        if (!_hasDirectory && await _module.output.pickDirectory() == null) {
          return;
        }
        final saved = await _withPdfPassword(
          (password) =>
              _module.output.autoSave(item.digest, password: password),
        );
        if (saved != null) _notice('已保存到指定目录');
      case 'recover':
        final saved = _tasks
            .where((task) => task.result == item.digest)
            .firstOrNull;
        final choices = [if (saved != null) '重新下载', '关联本地文件'];
        final selection = await choosePublicationValue(
          context,
          '恢复图书副本',
          choices,
          (value) => value,
        );
        if (selection == '重新下载' && saved != null) {
          final edition = saved.edition.withCandidates(saved.candidates);
          await _buy(edition, saved.candidate.format);
        } else if (selection == '关联本地文件') {
          await _importLocal();
        }
    }
  }

  Future<void> _moveToGroup(PublicationHolding item) async {
    final group = await choosePublicationValue(
      context,
      '移动到分组',
      [(id: '', name: '未分组'), ..._groups],
      (group) => group.name,
      confirmSingle: true,
    );
    if (group != null) {
      await _module.collections.move(item, group.id.isEmpty ? null : group);
    }
  }

  Future<void> _manageGroups() async {
    final group = await choosePublicationValue(
      context,
      '管理书库分组',
      [(id: '', name: '新建分组'), ..._groups],
      (group) => group.name,
      confirmSingle: true,
    );
    if (!mounted || group == null) return;
    final existing = group.id.isNotEmpty;
    if (existing) {
      final action = await choosePublicationValue(context, group.name, [
        '重命名',
        '删除分组',
      ], (action) => action);
      if (!mounted || action == null) return;
      if (action == '删除分组') {
        if (await confirmPublicationDelete(
          context,
          '删除分组「${group.name}」？',
          '组内图书会移到未分组。',
        )) {
          await _module.collections.deleteGroup(group);
        }
        return;
      }
    }
    final name = await publicationPrompt(
      context,
      existing ? '重命名分组' : '新建分组',
      initial: existing ? group.name : '',
      limit: 100,
    );
    if (name != null) {
      await _module.collections.saveGroup(name, id: existing ? group.id : null);
    }
  }

  Future<void> _showBookLists() async {
    if (!_publicationAvailable) return;
    final wrap = _overlayGuard();
    final book = await Navigator.of(context, rootNavigator: true).push(
      BookPageRoute<PublicationEdition>(
        bothEdges: true,
        builder: (_) => wrap(
          PublicationBookListsPage(
            module: _module,
            onPage: (uri) async {
              try {
                await _origin(uri);
              } catch (error) {
                _notice(_message(error));
              }
            },
          ),
        ),
      ),
    );
    if (!_publicationAvailable || book == null) return;
    setState(() {
      _channelRequest = null;
      _discoveryRequest = (book, ++_discoverySearchSerial);
    });
    _openTab(0);
  }

  Future<void> _addToList(PublicationEdition book) async {
    final lists = await _module.collections.lists();
    if (!mounted) return;
    if (lists.isEmpty) {
      final name = await publicationPrompt(context, '新建书单并添加图书', limit: 100);
      if (name == null) return;
      await _module.collections.createList(name, books: [book]);
    } else {
      final list = await choosePublicationValue(
        context,
        '添加到书单',
        lists,
        (item) => item.name,
        confirmSingle: true,
      );
      if (list == null) return;
      await _module.collections.add(list, book);
    }
    _notice('已添加到书单');
  }

  Future<void> _unlistedCopies() async {
    final copies = await _module.library.unlistedCopies();
    if (!mounted) return;
    if (copies.isEmpty) {
      _notice('没有已移除的本地副本');
      return;
    }
    final copy = await choosePublicationValue(
      context,
      '书目移除后保留的副本',
      copies,
      (item) =>
          '${item.edition.title} · ${item.format.label} · ${publicationSize(item.bytes)}',
      confirmSingle: true,
    );
    if (copy == null || !mounted) return;
    final action = await choosePublicationValue(
      context,
      copy.edition.title,
      const ['恢复到书库', '删除本地副本'],
      (action) => action,
    );
    if (!mounted || action == null) return;
    if (action == '恢复到书库') {
      await _module.library.restoreRemoved(copy);
      _notice('已恢复到书库');
      return;
    }
    final approved = await confirmPublicationDelete(
      context,
      '删除《${copy.edition.title}》的本地副本？',
      '释放 ${publicationSize(copy.bytes)} 托管空间。阅读进度和笔记会保留。',
    );
    if (!approved || !mounted) return;
    await _module.library.deleteFile(copy, onlyUnlisted: true);
    _notice('已删除本地副本');
  }

  Future<void> _taskAction(
    AcquisitionTask task,
    String action, {
    String? shareCode,
  }) async {
    switch (action) {
      case 'pause':
        await _module.workflow.pause(task);
      case 'siteVerification':
        if (task.problem == PublicationProblem.challenge) {
          await _zlibraryVerification(
            task.candidate.source,
            title: '${task.edition.title} ${task.edition.author}',
          );
        }
      case 'retry':
        if (task.problem == PublicationProblem.login &&
            isZlibrarySource(task.candidate.source) &&
            !await _zlibraryLogin(task.candidate.source)) {
          return;
        }
        if (!mounted) return;
        if (canRetryCloudLogin(task.candidate.link, task.problem) &&
            _canUseCloudLogin &&
            !await _loginForShare(task.candidate.link)) {
          return;
        }
        if (!mounted) return;
        if (requiresPublicationFileChoice(task.candidate)) {
          await _chooseTaskShare(task);
          return;
        }
        await retryPublicationDownload(
          context,
          _module.workflow,
          task,
          shareCode: shareCode,
        );
      case 'chooseFile':
        await _chooseTaskShare(task);
      case 'replace':
        await _share(replacing: task);
      case 'import':
        await _finish(task);
      case 'importKeep':
        await _finish(task, retainArchive: true);
      case 'readArchive':
        await _importRetained(task);
      case 'exportArchive':
        await _module.workflow.exportRetainedArchive(task, _module.output);
        _notice('已另存下载原 ZIP');
      case 'backupArchiveWork':
        await _backupTaskArchive(task);
      case 'deleteArchive':
        if (await confirmPublicationDelete(
              context,
              '删除原 ZIP',
              '已入库的图书会保留。',
              wrap: _overlayGuard(),
            ) &&
            _publicationAvailable) {
          await _module.workflow.deleteRetainedArchive(task);
        }
      case 'remove':
        if (await confirmPublicationDelete(
          context,
          '移除下载任务',
          '任务的临时文件和失败记录会删除。',
        )) {
          await _module.workflow.removeTask(task);
        }
      case 'source':
        await _origin(task.candidate.page ?? task.candidate.link);
      case 'browserDownload':
        if (_kgbookBrowserPage(task) case final Uri page) {
          await _openPublishedLink(
            PublicationResource(
              source: kgbookSource,
              link: page,
              label: '苦瓜书盘',
            ),
            '${task.edition.title} ${task.edition.author} ${page.host}',
          );
        }
      case 'importBrowserDownload':
        if (_kgbookBrowserPage(task) != null) await _importLocal();
      case 'website':
        final website = _websiteTask(task);
        if (website != null) await _website(website);
      case 'browser':
        final candidate = task.candidate;
        await _openPublishedLink(
          PublicationResource(
            source: candidate.source,
            link: candidate.link,
            label: '网盘分享',
            code: candidate.publishedAccess?.code,
          ),
          '${task.edition.title} ${task.edition.author} ${candidate.link.host}',
        );
      case 'open':
        final item = _holdings
            .where((entry) => entry.digest == task.result && entry.resident)
            .firstOrNull;
        if (item != null) {
          await _read(item);
        } else {
          _notice('本地副本缺失，可从书库重新获取');
        }
    }
  }

  Future<void> _backupTaskArchive(AcquisitionTask task) async {
    final saved = await _withPdfPassword((password) async {
      await _module.workflow.exportRetainedWork(
        task,
        _module.output,
        password: password,
      );
      return true;
    });
    if (saved == true) _notice('已保存 ZIP 作品包');
  }

  Future<void> _chooseTaskShare(AcquisitionTask task) async {
    if (task.retryAt?.isAfter(DateTime.now()) == true) {
      throw PublicationFailure(
        PublicationProblem.rateLimit,
        retryAt: task.retryAt,
      );
    }
    final pending = [
      for (final (index, candidate) in task.candidates.indexed)
        if (requiresPublicationFileChoice(candidate) &&
            (index == task.selected ||
                task.failures.any(
                  (failure) =>
                      failure.candidate == index &&
                      failure.problem == PublicationProblem.shareFile,
                )))
          candidate,
    ];
    if (pending.isEmpty) return;
    final selected = await choosePublicationValue(
      context,
      '选择领取链接',
      pending,
      (item) => '${item.link.host}${item.link.path}',
    );
    if (!mounted || selected == null) return;
    final selection = await _selectSourceFile(selected);
    if (!mounted || selection == null) return;
    await _module.workflow.replaceTaskCandidate(
      task,
      selected.withSharedFile(selection.file),
      code: selection.code,
    );
    if (mounted) _watchCloudTask(task.id, selected.link, selection.code);
  }

  Future<void> _sourceAction(
    PublicationSourceStatus item,
    String action,
  ) async {
    switch (action) {
      case 'check':
        await _module.discovery.check(item.source);
      case 'favorite':
        await _module.discovery.setFavorite(item.source, !item.favorite);
      case 'siteLogin':
        await _zlibraryLogin(item.source.id, manage: true);
      case 'page':
        final page = item.source.website ?? item.source.endpoint;
        _module.library.requireImport('${item.source.name} ${page.host}');
        await _origin(page);
      case 'remove':
        if (!await confirmPublicationDelete(
              context,
              '移除书源「${item.source.name}」？',
              '自定义规则将被移除。可先取消并从书源菜单导出规则。',
              action: '移除书源',
            ) ||
            !mounted) {
          return;
        }
        await _module.discovery.remove(item.source);
      case 'edit':
        await _sourceConfig(item.source);
      case 'export':
        await _module.output.exportRule(item.source);
    }
  }

  Future<bool> _zlibraryLogin(String id, {bool manage = false}) async {
    try {
      final source = await _module.discovery.enabledSource(id);
      if (source == null || !isZlibrarySource(id)) {
        throw const PublicationFailure(PublicationProblem.blocked);
      }
      final catalogue = _module.discovery.catalogueFor(source);
      if (catalogue is! ZlibraryCatalogue) return false;
      _module.library.requireImport('${source.name} ${catalogue.origin.host}');
      _module.discovery.http.authorize(catalogue.origin);
      if (!mounted || !widget.visible || !_resumed) return false;
      if (!manage && catalogue.signedIn) return true;
      return showPublicationZlibraryLogin(
        context,
        catalogue,
        onVerification: () => unawaited(_zlibraryVerification(id)),
      );
    } on Exception catch (error) {
      _notice(_message(error));
      return false;
    }
  }

  Future<void> _zlibraryVerification(
    String id, {
    String query = '',
    String title = '',
  }) async {
    try {
      final preferTab =
          Platform.isAndroid &&
          await supportsLaunchMode(LaunchMode.inAppBrowserView);
      final source = await _module.discovery.enabledSource(id);
      if (source == null || !isZlibrarySource(id)) {
        throw const PublicationFailure(PublicationProblem.blocked);
      }
      final catalogue = _module.discovery.catalogueFor(source);
      if (catalogue is! ZlibraryCatalogue) return;
      final address = zlibraryWebsiteSearch(catalogue.origin, query);
      _module.library.requireImport(
        '$title $query ${source.name} ${address.host}',
      );
      _module.discovery.http.authorize(address);
      if (!mounted || !widget.visible || !_resumed) return;
      if (!await launchUrl(
        address,
        mode: preferTab
            ? LaunchMode.inAppBrowserView
            : LaunchMode.externalApplication,
        webViewConfiguration: const WebViewConfiguration(
          enableJavaScript: false,
          enableDomStorage: false,
        ),
      )) {
        _notice('无法打开网页验证');
      } else {
        _notice('验证状态保留在浏览器会话中');
      }
    } on Exception catch (error) {
      _notice(_message(error));
    }
  }

  Future<void> _manageSources(Future<void> Function() action) async {
    if (!_publicationAvailable) return;
    try {
      await action();
      if (mounted) await _refreshSources();
    } catch (error) {
      _notice(_message(error));
    }
  }

  Future<void> _toggleSources(List<PublicationSource> sources, bool enabled) =>
      _manageSources(() async {
        await _module.discovery.setEnabledBatch(sources, enabled);
        if (enabled) _checkSources();
      });

  Future<void> _origin(Uri url) async {
    if (!_publicationAvailable) return;
    final action = await choosePublicationValue(
      context,
      '来源链接',
      const ['复制链接', '在系统浏览器查看'],
      (value) => value,
      wrap: _overlayGuard(),
    );
    if (action == null || !_publicationAvailable) return;
    _module.library.requireImport(url.host);
    if (action == '复制链接') {
      await Clipboard.setData(ClipboardData(text: url.toString()));
      _notice('链接已复制');
    } else if (!await launchUrl(url, mode: LaunchMode.externalApplication)) {
      _notice('无法打开系统浏览器');
    }
  }

  Future<void> _quota() async {
    _module.library.requireImport('');
    final input = await publicationPrompt(
      context,
      '托管容量上限（MiB）',
      initial: '${(_usage?.limit ?? (2 << 30)) >> 20}',
      limit: 5,
    );
    if (input == null) return;
    final mib = int.tryParse(input);
    if (mib == null || mib < 64 || mib > 65536) {
      throw const FormatException('请输入 64 至 65536 之间的整数容量（MiB）');
    }
    _module.library.requireImport('');
    await _module.space.setLimit(mib << 20);
  }

  Future<void> _sourceConfig([PublicationSource? initial]) async {
    _module.library.requireImport('');
    final value = await editPublicationRule(
      context,
      _module.discovery,
      initial: initial,
      importFile: _importRuleFile,
    );
    if (!mounted || value == null) return;
    _module.library.requireImport('');
    await _module.discovery.saveConfig(value, id: initial?.id);
    if (initial == null) _notice('书源已保存，可在书源列表中启用');
  }

  Future<String?> _importRuleFile() async {
    _module.library.requireImport('');
    Future<String> read(File file) async {
      if (await file.length() > 32768) throw const FormatException('规则超过大小限制');
      _module.library.requireImport('');
      return file.readAsString();
    }

    if (_module.workflow.android) {
      return _module.workflow.withAndroidDocument(
        (document) => read(document.file),
        backup: true,
      );
    }
    final selected = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(
          label: '图书书源规则',
          extensions: ['json'],
          mimeTypes: ['application/json'],
        ),
      ],
    );
    return selected == null ? null : read(File(selected.path));
  }

  Future<void> _restoreBackup() async {
    final backupService = _module.output.backup;
    Future<void> restore(File file) async {
      final summary = await backupService.restoreWithSummary(file);
      _notice(
        '新增 ${summary.added} 条 · 已有 ${summary.existing} 条 · 缺少本地文件 ${summary.missing} 条',
      );
    }

    if (_module.workflow.android) {
      await _module.workflow.withAndroidDocument(
        (document) => restore(document.file),
        backup: true,
      );
      return;
    }
    final backup = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(
          label: '图书备份',
          extensions: ['json'],
          mimeTypes: ['application/json'],
        ),
      ],
    );
    if (backup == null) return;
    await restore(File(backup.path));
  }

  void _taskAdded(String id, Uri? link, String? code) {
    _watchCloudTask(id, link, code);
    _notice(
      '图书下载任务已创建',
      action: SnackBarAction(label: '查看任务', onPressed: () => _openTab(2)),
    );
  }

  void _watchCloudTask(String id, Uri? link, String? code) {
    _pendingCloudTask = (id: id, link: link, code: code);
  }

  // Prompt only for the download the user just requested, never for a
  // historical failure discovered by polling or on a later app launch.
  void _offerCloudLogin(List<AcquisitionTask> tasks) {
    final pending = _pendingCloudTask;
    if (pending == null || _active || !_resumed) return;
    final task = tasks.where((item) => item.id == pending.id).firstOrNull;
    if (task == null) {
      _pendingCloudTask = null;
      return;
    }
    if (task.state == AcquisitionState.resolving ||
        task.state == AcquisitionState.downloading ||
        (task.state == AcquisitionState.waiting && task.problem == null)) {
      return;
    }
    _pendingCloudTask = null;
    if (task.state != AcquisitionState.failed ||
        !canRetryCloudLogin(task.candidate.link, task.problem) ||
        !_canUseCloudLogin) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_canUseCloudLogin ||
          !widget.visible ||
          !_resumed ||
          _active ||
          ModalRoute.of(context)?.isCurrent != true ||
          !TickerMode.valuesOf(context).enabled) {
        return;
      }
      _openTab(2);
      final code = pending.link == task.candidate.link ? pending.code : null;
      unawaited(_run(() => _taskAction(task, 'retry', shareCode: code)));
    });
  }

  void _notice(String message, {SnackBarAction? action}) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message), action: action));
    }
  }

  String _message(Object error) => switch (error) {
    PublicationFailure(:final problem, spaceShortfall: final info?) =>
      '${problem.label}\n${publicationSpaceDetails(info)}',
    PublicationFailure(:final problem) => problem.label,
    FormatException(:final message) => message.toString(),
    BookExportCleanupFailure(:final message) => message,
    BookExportInterrupted(:final message) => message,
    TimeoutException() => PublicationProblem.timeout.label,
    SocketException() || HttpException() => PublicationProblem.network.label,
    FileSystemException() || PlatformException() => '文件或目录暂不可用',
    _ => '图书操作未完成，请重试',
  };

  @override
  Widget build(BuildContext context) => PopScope<Object?>(
    canPop:
        !widget.visible ||
        (widget.onBack == null &&
            _tabIndex == 0 &&
            _catalog.currentState?.hasHistory != true),
    onPopInvokedWithResult: (popped, _) {
      if (!popped && widget.visible) _back();
    },
    child: ModuleSearchTarget(
      path: publicationReadingPath,
      onSearch: _focusSearch,
      child: BookBackGesture(onBack: _back, child: _body()),
    ),
  );

  Widget _tabViews() => TabBarView(
    controller: _tabs,
    children: [
      _discoverTab(),
      PublicationShelfView(
        entries: _holdings,
        hiddenCount: _hiddenHoldings,
        open: (item) => _run(() => _read(item)),
        action: (item, action) => _run(() => _shelfAction(item, action)),
        onLocal: () => _run(_importLocal),
        onLegacy: () => _run(_addLegacy),
        onUnlisted: () => _run(_unlistedCopies),
        exportBackup: () => _run(_module.output.exportBackup),
        restoreBackup: () => _run(_restoreBackup),
        groups: _groups,
        onGroups: () => _run(_manageGroups),
        onLists: () => _run(_showBookLists),
      ),
      PublicationTasksView(
        tasks: _tasks,
        hiddenCount: _hiddenTasks,
        websiteAvailable: (task) => _websiteTask(task) != null,
        browserDownloadAvailable: (task) => _kgbookBrowserPage(task) != null,
        action: (task, action) {
          if (action == 'cancelImport') {
            if (!_module.workflow.cancelImport(task)) {
              unawaited(_refresh());
            }
            return;
          }
          unawaited(_run(() => _taskAction(task, action)));
        },
      ),
      PublicationSourcesView(
        sources: _sources,
        onGroups: () => _run(_manageChannelGroups),
        onBrowse: _enterChannel,
        onAccounts: _module.discovery.allowed('')
            ? () => _run(
                () => showPublicationWebsiteAccounts(
                  context,
                  _module.websites,
                  wrap: _overlayGuard(),
                ),
              )
            : null,
        manageable: _module.discovery.manageable,
        action: (item, action) =>
            _manageSources(() => _sourceAction(item, action)),
        toggle: (item, enabled) => _toggleSources([item.source], enabled),
        batchToggle: _toggleSources,
        batchCheck: (sources) =>
            _manageSources(() => _module.discovery.checkBatch(sources)),
        onAdd: () => _run(() => _sourceConfig()),
        onQuota: () => _run(_quota),
        onDirectory: () => _run(_module.output.pickDirectory),
        onClearDirectory: () => _run(_module.output.clearDirectory),
        usage: _usage,
        hasDirectory: _hasDirectory,
      ),
    ],
  );

  Widget _body() {
    if (_loadError case final error?) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(error),
            TextButton(
              onPressed: () => _refresh(initial: true),
              child: const Text('重试'),
            ),
          ],
        ),
      );
    }
    if (!_loaded) return const Center(child: CircularProgressIndicator());
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1040),
        child: Column(
          children: [
            Row(
              children: [
                if (widget.onBack != null)
                  IconButton(
                    tooltip: '返回上一级',
                    onPressed: _back,
                    icon: const BackButtonIcon(),
                  ),
                Expanded(
                  child: TabBar(
                    controller: _tabs,
                    tabs: const [
                      Tab(text: '发现'),
                      Tab(text: '书库'),
                      Tab(text: '任务'),
                      Tab(text: '书源'),
                    ],
                  ),
                ),
              ],
            ),
            if (_active) ...[
              const LinearProgressIndicator(minHeight: 2),
              if (_activeLabel case final label?)
                Row(
                  children: [
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Text(
                          label,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          semanticsLabel: label,
                        ),
                      ),
                    ),
                    if (_shareInspection case final token?)
                      TextButton(
                        onPressed: token.cancel,
                        child: const Text('取消'),
                      ),
                  ],
                ),
            ],
            Expanded(child: _tabViews()),
          ],
        ),
      ),
    );
  }

  Future<void> _readOnline(PublicationEdition book) async {
    if (!_publicationAvailable) return;
    final page = book.page;
    if (page == null || publicationBookStackId(page) == null) return;
    _module.library.requireImport('${book.title} ${book.author}');
    final wrap = _overlayGuard();
    await Navigator.of(context).push<void>(
      BookPageRoute<void>(
        builder: (_) => wrap(
          PublicationBookStackPage(
            module: _module,
            title: book.title,
            page: page,
            openOriginal: (uri) => unawaited(
              _origin(uri).catchError((Object error) {
                if (mounted) _notice(_message(error));
              }),
            ),
          ),
        ),
      ),
    );
  }

  Widget _discoverTab() => PublicationCatalogView(
    key: _catalog,
    module: _module,
    sources: _sources,
    visible: widget.visible && _resumed && _tabIndex == 0,
    policyRevision: _policyRevision,
    searchRequest: _discoveryRequest,
    channelRequest: _channelRequest,
    channelGroups: _channelGroups,
    onManageGroups: () => _run(_manageChannelGroups),
    onReadOnline: (book) => _run(() => _readOnline(book)),
    onSiteLogin: _zlibraryLogin,
    onSiteVerification: (id, query) =>
        unawaited(_zlibraryVerification(id, query: query)),
    isLocal: (book, format) => _localEdition(book, format) != null,
    onLists: () => _run(_showBookLists),
    onAddToList: (book) => _run(() => _addToList(book)),
    onManage: () => _openTab(3),
    onBuy: (book, format, alternatives) => _run(
      () => _buy(book, format, alternatives: alternatives),
      label: '正在准备 ${format.label}',
    ),
    onShare: () => _run(_share, label: '正在处理图书分享'),
    onResource: (book, resource, external) => _run(
      () => _openResource(book, resource, external),
      label: '正在处理 ${resource.label}',
    ),
    onLocal: () => _run(_importLocal),
    onPage: (uri) => _run(() => _origin(uri)),
  );

  @override
  void dispose() {
    _shareInspection?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _module.policy.removeListener(_policyChanged);
    _module.publicationAccessChanges.removeListener(_publicationAccessChanged);
    _module.legacy.vault.removeListener(_policyChanged);
    _poll?.cancel();
    unawaited(_sourceChanges.cancel());
    unawaited(_taskChanges.cancel());
    _tabs.removeListener(_tabChanged);
    _tabs.dispose();
    super.dispose();
  }
}
