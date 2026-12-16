import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../../core/network/cancellation_token.dart';
import '../../../core/network/request_scheduler.dart';
import '../../../core/persistence/app_database.dart' show isSqliteDiskFull;
import '../../supervision/domain/supervision_rules.dart';
import '../../settings/domain/book_parallelism.dart';
import '../domain/book.dart';
import '../domain/book_chapter_alignment.dart';
import '../domain/book_download_plan.dart';
import 'books_repository.dart';
import 'book_chapter_policy.dart';
import 'book_latest_aggregation.dart';
import 'book_catalog_window.dart';
import 'book_download_source_health.dart';
import 'book_download_retry.dart';
import 'book_download_slots.dart';
import 'book_resource_limits.dart';
import 'book_site_check.dart';
import 'book_vault.dart';

enum BookDownloadStatus { running, completed, partial, paused, failed }

final class BookDownloadTask extends ChangeNotifier {
  BookDownloadTask(
    this.book,
    this.token,
    this.chapters, {
    this.otherSourcesOnly = false,
    this.selectedChapter,
  });
  final bool otherSourcesOnly;
  final BookChapter? selectedChapter;

  final Book book;
  final CancellationToken token;
  final List<BookChapter> chapters;
  late final Future<void> done;
  BookDownloadStatus status = BookDownloadStatus.running;
  int finished = 0;
  int total = 0;
  int failures = 0;
  final Map<String, ChapterContentBlocked> blockedChapters = {};
  final Map<String, String> failedChapters = {};
  final Set<String> missingChapterIds = {};
  bool _stoppedByPolicy = false;
  bool _stoppedByModule = false;
  final _sourceHealth = BookDownloadSourceHealth();
  BookDownloadSourceUnavailable? _sourcePause;
  final Set<String> savedChapterIds = {};
  String? error;
  String? preparation = '正在准备下载';
  bool aggregationLimited = false;
  int _freshChapterCount = 0;
  bool get fetchedCatalog => _freshChapterCount > 0;
  String? aggregationProgress;
  ({int scheduled, int eligible})? aggregationScope;

  String? get aggregationNotice {
    final scope = aggregationScope;
    final notices = [
      if (scope != null && scope.eligible > scope.scheduled)
        '可检查 ${scope.eligible} 个渠道，本次最多检查 ${scope.scheduled} 个',
      if (scope != null &&
          scope.eligible == scope.scheduled &&
          scope.eligible > 8)
        '渠道较多，本次限时检查 ${scope.scheduled} 个',
      if (aggregationLimited) '部分渠道检测超时，继续下载已核验章节',
    ];
    return notices.isEmpty ? null : notices.join('。');
  }

  Timer? _progress;

  CancellationToken? _textTransfer;
  bool get canSwitchToChapters =>
      !token.isCancelled && _textTransfer?.isCancelled == false;

  /// Only interrupt the file requests. Already verified volumes can finish
  /// committing while the remaining requests drain before chapter fallback.
  void switchToChapters() {
    if (!canSwitchToChapters) return;
    preparation = '正在停止 TXT 请求，已保存的章节会保留';
    _textTransfer!.cancel();
    changed();
  }

  void pause() {
    if (token.isCancelled || status != BookDownloadStatus.running) return;
    token.cancel();
    preparation = '正在暂停下载';
    changed();
  }

  // Memory-backed stores and cached responses can otherwise keep replenishing
  // the microtask queue without letting a frame or a pause gesture through.
  final _slice = Stopwatch()..start();
  Future<void>? _yielding;
  Future<void> _yieldIfBusy() async {
    if (_slice.elapsedMilliseconds >= 10) {
      await (_yielding ??= Future<void>.delayed(Duration.zero).whenComplete(() {
        _slice.reset();
        _yielding = null;
      }));
    }
    token.check();
  }

  void changed() {
    _progress?.cancel();
    _progress = null;
    notifyListeners();
  }

  void _progressChanged() {
    _progress ??= Timer(const Duration(milliseconds: 150), changed);
  }
}

/// Owns downloads for the lifetime of the repository, independently of routes.
final class BookDownloadCoordinator extends ChangeNotifier {
  BookDownloadCoordinator(
    this.repository, {
    this.downloadChapter,
    this.maxConcurrency,
    this.loadLatestEditions,
    this.aggregationTimeLimit = const Duration(seconds: 40),
    this.aggregationSourceLimit = 24,
    Iterable<BookKind> activeKinds = BookKind.values,
  }) : _activeKinds = Set.unmodifiable(activeKinds) {
    _policySnapshot = bookSitePolicySnapshot(repository.policy);
    repository.policy.addListener(_policyChanged);
    repository.sourceRiskChanges.addListener(_policyChanged);
    repository.store.vault.addListener(_vaultChanged);
  }

  final BooksRepository repository;
  final Future<void> Function(Book, BookChapter, CancellationToken)?
  downloadChapter;

  /// Optional cap on parallel chapter fetches; defaults are tuned per kind.
  final int? maxConcurrency;

  @visibleForTesting
  final Future<List<BookEdition>> Function(Book, CancellationToken)?
  loadLatestEditions;
  @visibleForTesting
  final Duration aggregationTimeLimit;
  @visibleForTesting
  final int aggregationSourceLimit;

  int _concurrencyFor(Book book, int chapters) {
    final pool = switch (book.kind) {
      BookKind.text => BookPool.text,
      BookKind.comic => BookPool.comic,
      BookKind.audio => BookPool.audio,
    };
    final cap = maxConcurrency ?? repository.parallelism[pool];
    return math.max(1, math.min(cap, chapters));
  }

  late final _textSlots = BookDownloadSlots(
    () => math.max(1, maxConcurrency ?? repository.parallelism[BookPool.text]),
  );
  final Map<String, BookDownloadTask> _tasks = {};
  Set<BookKind> _activeKinds;
  bool _closed = false;
  late String _policySnapshot;

  BookDownloadTask? active(Book book) => _tasks[book.id];
  List<BookDownloadTask> get activeTasks => List.unmodifiable(_tasks.values);

  /// Fence new work immediately and drain the disabled kinds' checkpoints.
  Future<void> setActiveKinds(Set<BookKind> kinds) async {
    _activeKinds = Set.unmodifiable(kinds);
    final paused = _tasks.values
        .where((task) => !kinds.contains(task.book.kind))
        .toList();
    for (final task in paused) {
      if (task.status == BookDownloadStatus.running &&
          !task.token.isCancelled) {
        task._stoppedByModule = true;
        task.pause();
      }
    }
    await Future.wait(paused.map((task) => task.done));
  }

  BookDownloadTask start(
    Book book,
    List<BookChapter> catalog,
    BookDownloadPlan plan, {
    bool keepPlan = true,
    bool otherSourcesOnly = false,
    BookChapter? selectedChapter,
  }) {
    if (_closed) throw StateError('下载服务已关闭');
    if (!_activeKinds.contains(book.kind)) {
      throw const FormatException('该阅读模块已停用');
    }
    final running = _tasks[book.id];
    if (running != null &&
        (running.token.isCancelled ||
            running.status != BookDownloadStatus.running)) {
      throw const FormatException('下载正在暂停，请稍后继续');
    }
    if (running != null) return running;
    if (otherSourcesOnly &&
        (!plan.fallback || keepPlan || book.kind == BookKind.comic)) {
      throw const FormatException('仅换源适用于所选失败章节');
    }
    if (selectedChapter != null &&
        (plan.chapterIds?.length != 1 ||
            plan.chapterIds!.single != selectedChapter.id ||
            plan.fullBook ||
            keepPlan)) {
      throw const FormatException('请重新选择要下载的章节');
    }
    final task = BookDownloadTask(
      book,
      CancellationToken(),
      List.of(catalog),
      otherSourcesOnly: otherSourcesOnly,
      selectedChapter: selectedChapter,
    );
    _tasks[book.id] = task;
    task.addListener(notifyListeners);
    task.done = _run(task, List.of(catalog), plan, keepPlan).whenComplete(() {
      task.removeListener(notifyListeners);
      notifyListeners();
    });
    notifyListeners();
    return task;
  }

  Future<void> pause(Book book) async {
    final task = active(book);
    if (task == null) return;
    task.pause();
    await task.done;
  }

  Future<void> removePlan(Book book) async {
    final task = active(book);
    if (task != null) {
      task.pause();
      await task.done;
    }
    final store = repository.store;
    await store.vault.ensureLoaded();
    await store.db.atomic(() async {
      await store.writeBookValue(book, 'books_download:${book.id}', null);
      await store.writeBookValue(
        book,
        'books_download_blocked:${book.id}',
        null,
      );
      await store.writeBookValue(
        book,
        'books_download_failures:${book.id}',
        null,
      );
    }, tables: {'app_meta'});
    notifyListeners();
  }

  Future<void> _run(
    BookDownloadTask task,
    List<BookChapter> catalog,
    BookDownloadPlan plan,
    bool keepPlan,
  ) async {
    final book = task.book;
    final token = task.token;
    final blockedReasons = <String, String>{};
    final failedReasons = <String, String>{};
    var reasonsLoaded = false;
    _BookAggregateScan? scan;
    try {
      if (await repository.store.isPrivateBook(book.id) &&
          !repository.store.vault.unlocked) {
        throw const VaultLockedException();
      }
      catalog = await _resolveCatalog(task, catalog, plan, keepPlan);
      await _loadReasons(task.book, catalog, blockedReasons, failedReasons);
      reasonsLoaded = true;
      if (plan.chapterIds case final ids?) {
        task.missingChapterIds.addAll(ids);
        task.missingChapterIds.removeAll(catalog.map((chapter) => chapter.id));
      }
      final (range, needsScan) = await _prepareDownload(
        task,
        catalog,
        plan,
        keepPlan,
      );
      if (needsScan) {
        token.check();
        scan = _startAggregateScan(task);
      }
      final selected = await _downloadBatches(
        task,
        plan,
        range,
        blockedReasons,
        failedReasons,
        scan,
        keepPlan,
      );
      token.check();
      task.missingChapterIds.removeAll(selected.map((chapter) => chapter.id));
      if (task._sourcePause case final refusal?) {
        task.status = BookDownloadStatus.paused;
        task.error = refusal.pauseMessage;
        return;
      }
      final missing = task.missingChapterIds.length;
      if (scan != null && keepPlan && (task.failures != 0 || missing != 0)) {
        await _savePlan(task.book, plan, selected, aggregationPending: false);
      }
      token.check();
      task.status = task.failures == 0 && missing == 0
          ? BookDownloadStatus.completed
          : selected.isEmpty
          ? BookDownloadStatus.failed
          : BookDownloadStatus.partial;
      final messages = [
        if (missing != 0) '目录缺少 $missing 个目标章节，已保留原下载范围',
        if (task.failedChapters.isNotEmpty)
          '${task.failedChapters.length} 章下载失败，可继续下载重试',
      ];
      if (messages.isNotEmpty) task.error = messages.join('；');
    } on BookStorageFull catch (error) {
      task.status = BookDownloadStatus.paused;
      task.error = '${error.message}，请清理空间后继续下载';
    } on RequestCancelled {
      task.status = BookDownloadStatus.paused;
      task.error = task._sourcePause?.pauseMessage ?? task.error;
      if (task._stoppedByPolicy) task.error = '内容策略已改变，下载已暂停';
      if (task._stoppedByModule) task.error = '阅读模块已停用，下载已暂停';
    } on VaultLockedException {
      task.status = BookDownloadStatus.paused;
      task.error = '私密书架已锁定，解锁后可继续下载';
    } on ContentBlocked {
      task.status = BookDownloadStatus.paused;
      task.error = '内容策略已改变，下载已暂停';
    } on Exception catch (error) {
      if (isSqliteDiskFull(error)) {
        task.status = BookDownloadStatus.paused;
        task.error = '设备存储空间已满，请清理后重新下载';
        return;
      }
      task.status = BookDownloadStatus.failed;
      task.error = error is FormatException
          ? error.message
          : error is BookCatalogCapacityExceeded
          ? error.toString()
          : '下载未完成，请检查来源或网络';
    } finally {
      await scan?.close();
      if (reasonsLoaded) {
        final clearPlan =
            keepPlan ||
            await _finishedExistingPlan(task, blockedReasons, failedReasons);
        await _saveResult(task, blockedReasons, failedReasons, clearPlan);
      }
      if (identical(_tasks[book.id], task)) _tasks.remove(book.id);
      task.changed();
    }
  }

  Future<bool> _finishedExistingPlan(
    BookDownloadTask task,
    Map<String, String> blockedReasons,
    Map<String, String> failedReasons,
  ) async {
    final book = task.book;
    final token = task.token;
    if (task.status == BookDownloadStatus.completed &&
        !token.isCancelled &&
        task.savedChapterIds.isNotEmpty) {
      try {
        final existing = BookDownloadPlan.fromJson(
          await repository.store.readBookValue(
            book,
            'books_download:${book.id}',
          ),
        );
        final ids = existing?.chapterIds?.toSet();
        if (ids != null &&
            ids.isNotEmpty &&
            !existing!.aggregationPending &&
            ids.any(task.savedChapterIds.contains) &&
            !ids.any(failedReasons.containsKey) &&
            !ids.any(blockedReasons.containsKey)) {
          final previous = await repository.reusableDownloads(
            book,
            task.chapters.where((c) => ids.contains(c.id)),
            token,
          );
          return previous.containsAll(ids);
        }
      } on Exception {
        // Keep the original plan whenever its completion cannot be verified.
      }
    }
    return false;
  }

  void _verifySelection(BookDownloadTask task, List<BookChapter> chapters) {
    final target = task.selectedChapter;
    if (target == null) return;
    final matches = chapters.where((c) => c.id == target.id);
    if (matches.length != 1 ||
        matches.single.title != target.title ||
        matches.single.uri != target.uri) {
      throw const FormatException('所选章节已变化，请刷新目录后重新选择');
    }
  }

  // Resume by stable IDs even when a caller only has a single visible page.
  // An incomplete fresh directory must never replace an existing plan.
  Future<List<BookChapter>> _resolveCatalog(
    BookDownloadTask task,
    List<BookChapter> supplied,
    BookDownloadPlan plan,
    bool keepPlan,
  ) async {
    final book = task.book;
    _verifySelection(task, supplied);
    if (book.sourceId == 'local' || book.kind != BookKind.text) return supplied;
    final ids = plan.chapterIds?.toSet();
    final existing =
        await repository.store.entry(book) ??
        await repository.store.detachedEntry(book);
    final current = existing?.chapters ?? const <BookChapter>[];
    var catalog = supplied;
    if (current.isNotEmpty &&
        (supplied.isEmpty ||
            current.length > supplied.length &&
                (plan.fullBook || plan.last > supplied.length) ||
            ids != null &&
                !supplied.map((c) => c.id).toSet().containsAll(ids))) {
      final known = {for (final c in current) c.id: c};
      if (ids != null || supplied.every((c) => known.containsKey(c.id))) {
        catalog = {...known, for (final c in supplied) c.id: c}.values.toList();
      }
    }
    final absent =
        ids != null && !catalog.map((c) => c.id).toSet().containsAll(ids);
    final refresh =
        (ids == null || task.selectedChapter != null) &&
        (catalog.isEmpty ||
            plan.last > catalog.length ||
            (existing?.catalogOmitted ?? 0) > 0);
    final checkWhole = ids == null && plan.fullBook;
    if ((refresh ||
            absent ||
            checkWhole ||
            plan.preferDirect &&
                (!repository.hasDirectText(book) ||
                    plan.fullBook && repository.hasVolumeText(book))) &&
        repository.canRefreshDownloadCatalog &&
        downloadChapter == null &&
        loadLatestEditions == null) {
      // Persist the requested range while discovering the directory. Do not
      // replace a previous resumable task until the new range is verified.
      if (keepPlan && ids == null && existing != null) {
        final key = 'books_download:${book.id}';
        final store = repository.store;
        await store.db.atomic(() async {
          if (await store.readBookValue(book, key) == null) {
            await store.writeBookValue(book, key, plan.toJson());
          }
        });
      }
      // Never resolve an unverified numeric range against a truncated
      // window just because Pause won the race with catalog discovery.
      task.token.check();
      task.preparation = '正在获取完整下载目录';
      task.changed();
      try {
        final fresh = await repository.chapters(
          book,
          task.token,
          refresh: true,
          persistCatalog: false,
        );
        if (fresh.isEmpty || (ids == null && fresh.length < plan.last)) {
          throw const FormatException('书源目录不完整，请核对后重试');
        }
        _verifySelection(task, fresh);
        final merged = {for (final c in fresh) c.id: c};
        task._freshChapterCount = merged.length;
        if (ids != null) {
          for (final c in catalog) {
            if (ids.contains(c.id)) merged.putIfAbsent(c.id, () => c);
          }
        }
        catalog = merged.values.toList();
      } on ContentBlocked {
        rethrow;
      } on Exception {
        task.token.check();
        if (refresh || checkWhole && !plan.aggregateLatest) rethrow;
      }
    }
    if (ids == null && plan.last > catalog.length && !plan.fullBook) {
      throw const FormatException('目录未覆盖所选范围，请刷新目录后重试');
    }
    if (catalog.length > bookTransferCatalogLimit) {
      throw const BookCatalogCapacityExceeded();
    }
    if (!identical(catalog, supplied)) {
      _verifySelection(task, catalog);
      task.chapters
        ..clear()
        ..addAll(catalog);
    }
    return catalog;
  }

  Future<void> _saveResult(
    BookDownloadTask task,
    Map<String, String> blocked,
    Map<String, String> failed,
    bool keepPlan,
  ) async {
    try {
      await repository.store.db.atomic(() async {
        await repository.store.writeBookValue(
          task.book,
          'books_download_blocked:${task.book.id}',
          blocked,
        );
        await repository.store.writeBookValue(
          task.book,
          'books_download_failures:${task.book.id}',
          failed,
        );
        if (task.status == BookDownloadStatus.completed && keepPlan) {
          await repository.store.writeBookValue(
            task.book,
            'books_download:${task.book.id}',
            null,
          );
        }
      });
    } on VaultLockedException {
      task.status = BookDownloadStatus.paused;
      task.error = '私密书架已锁定，解锁后将重新核对已下载章节';
    } on Exception catch (error) {
      if (isSqliteDiskFull(error)) {
        task.status = BookDownloadStatus.paused;
        task.error = '设备存储空间已满，下载状态未保存，请清理后重试';
        return;
      }
      if (task.status == BookDownloadStatus.completed ||
          task.status == BookDownloadStatus.partial) {
        task.status = BookDownloadStatus.failed;
      }
      task.error = [
        if (task.error != null) task.error,
        '下载状态未保存，请继续下载检查',
      ].join('；');
    }
  }

  Future<void> _loadReasons(
    Book book,
    List<BookChapter> catalog,
    Map<String, String> blocked,
    Map<String, String> failed,
  ) async {
    final previous = await repository.store.readBookValue(
      book,
      'books_download_blocked:${book.id}',
    );
    final previousFailures = await repository.store.readBookValue(
      book,
      'books_download_failures:${book.id}',
    );
    for (final chapter in catalog) {
      final reason = previous is Map ? previous[chapter.id] : null;
      if (reason == '成人正文规则命中' || reason == '监管关键词命中') {
        blocked[chapter.id] = reason as String;
      }
      if (previousFailures is Map && previousFailures.containsKey(chapter.id)) {
        failed[chapter.id] = bookDownloadFailureReason(
          previousFailures[chapter.id],
        );
      }
    }
  }

  Future<(List<BookChapter>, bool)> _prepareDownload(
    BookDownloadTask task,
    List<BookChapter> catalog,
    BookDownloadPlan plan,
    bool keepPlan,
  ) async {
    final aggregate =
        plan.fullBook &&
        plan.aggregateLatest &&
        task.book.kind == BookKind.text;
    final ids = plan.chapterIds?.toSet();
    final selected = ids == null
        ? null
        : catalog.where((chapter) => ids.contains(chapter.id)).toList();
    final prepared =
        aggregate &&
        (selected?.isNotEmpty ?? false) &&
        selected!.length == ids!.length;
    final needsScan = aggregate && (!prepared || plan.aggregationPending);
    final range = needsScan
        ? catalog
        : selected ??
              (plan.fullBook
                  ? catalog
                  : catalog
                        .skip(plan.first - 1)
                        .take(plan.last - plan.first + 1)
                        .toList());
    if (range.isEmpty && !needsScan && (ids == null || ids.isEmpty)) {
      throw const FormatException('目录中已找不到所选章节');
    }
    await _saveCatalog(
      task,
      catalog,
      plan,
      range,
      keepPlan,
      aggregationPending: needsScan,
    );
    return (range, needsScan);
  }

  Future<void> _saveCatalog(
    BookDownloadTask task,
    List<BookChapter> catalog,
    BookDownloadPlan plan,
    List<BookChapter> selected,
    bool keepPlan, {
    required bool aggregationPending,
  }) => repository.store.db.atomic(() async {
    if (aggregationPending) {
      task.token.check();
      repository.store.db.beforeCommit(task.token.check);
    }
    if (keepPlan) {
      await _savePlan(
        task.book,
        plan,
        selected,
        aggregationPending: aggregationPending,
      );
    }
    await repository.store.saveBook(
      task.book,
      chapters: catalog,
      preserveCatalog: true,
      completeCatalog:
          task.fetchedCatalog || plan.fullBook && plan.chapterIds == null,
    );
  }, tables: {'app_meta'});

  Future<void> _savePlan(
    Book book,
    BookDownloadPlan plan,
    List<BookChapter> selected, {
    required bool aggregationPending,
  }) {
    final ids = {
      ...?plan.chapterIds,
      for (final chapter in selected) chapter.id,
    };
    if (ids.length > bookTransferCatalogLimit) {
      throw const FormatException('目录更新后超出下载范围上限，已保留原计划');
    }
    return repository.store.writeBookValue(
      book,
      'books_download:${book.id}',
      BookDownloadPlan(
        plan.first,
        plan.fullBook ? math.max(plan.first, ids.length) : plan.last,
        plan.fallback && book.kind != BookKind.comic,
        fullBook: plan.fullBook,
        preferDirect: plan.preferDirect,
        aggregateLatest: plan.aggregateLatest,
        aggregationPending: aggregationPending,
        retryCount: plan.retryCount,
        chapterIds: ids.toList(),
      ).toJson(),
    );
  }

  _BookAggregateScan _startAggregateScan(
    BookDownloadTask task, {
    bool aggregate = true,
  }) {
    task.aggregationProgress = aggregate ? '正在后台检查当前目录和其他渠道' : '正在查找可用的替代书源';
    task.changed();
    return _BookAggregateScan(
      task.token,
      (scan) async {
        if (loadLatestEditions case final loader? when aggregate) {
          final editions = await loader(task.book, scan.token).timeout(
            aggregationTimeLimit,
            onTimeout: () {
              if (scan.token.isCancelled) return [];
              task.aggregationLimited = true;
              scan.token.cancel();
              return [];
            },
          );
          if (task.aggregationLimited) return;
          scan.token.check();
          for (final edition in editions) {
            scan.publish((
              edition: edition,
              isCurrent: () => repository.bookAllowed(edition.book),
            ));
          }
          return;
        }
        await withRequestPriority(
          RequestPriority.background,
          () => repository.alternatives(
            task.book,
            scan.token,
            pool: aggregate
                ? BookPool.aggregate
                : task.book.kind == BookKind.audio
                ? BookPool.audioFallback
                : BookPool.fallback,
            refresh: aggregate,
            includeCurrent: aggregate,
            timeLimit: aggregationTimeLimit,
            maxSources: aggregationSourceLimit,
            onVerified: scan.publish,
            onTimeLimit: () => task.aggregationLimited = true,
            onProgress: (update) {
              task.aggregationScope = (
                scheduled: update.total,
                eligible: update.eligible,
              );
              task.aggregationProgress = aggregate
                  ? '后台检查最新章节 ${update.completed}/${update.total}'
                  : '查找替代书源 ${update.completed}/${update.total}';
              task._progressChanged();
            },
          ),
        );
      },
      () {
        task.aggregationProgress = null;
        task._progressChanged();
      },
    );
  }

  Future<List<BookChapter>> _downloadBatches(
    BookDownloadTask task,
    BookDownloadPlan plan,
    List<BookChapter> initial,
    Map<String, String> blockedReasons,
    Map<String, String> failedReasons,
    _BookAggregateScan? scan,
    bool keepPlan,
  ) async {
    final selected = [...initial];
    var batch = initial;
    while (true) {
      if (batch.isNotEmpty) {
        await _downloadBatch(
          task,
          plan,
          batch,
          blockedReasons,
          failedReasons,
          scan,
          initial: identical(batch, initial),
        );
      }
      task.token.check();
      if (scan == null || task._sourcePause != null) return selected;
      final next = await _nextCatalog(
        task,
        scan,
        (catalog) => _saveCatalog(
          task,
          catalog,
          plan,
          [...selected, ...catalog.skip(task.chapters.length)],
          keepPlan,
          aggregationPending: true,
        ),
      );
      if (next.length == task.chapters.length) {
        if (selected.isEmpty && task.missingChapterIds.isEmpty) {
          throw const FormatException('目录中未找到可下载章节');
        }
        return selected;
      }
      batch = next.sublist(task.chapters.length);
      selected.addAll(batch);
      task.chapters
        ..clear()
        ..addAll(next);
    }
  }

  Future<List<BookChapter>> _nextCatalog(
    BookDownloadTask task,
    _BookAggregateScan scan,
    Future<void> Function(List<BookChapter>) saveCatalog,
  ) async {
    final aggregation = BookLatestAggregation(
      repository.store,
      repository.downloadGuard,
    );
    while (true) {
      task.token.check();
      final revision = scan.revision;
      final candidates = scan.current;
      final next = await aggregation.prepareNext(
        task.book,
        task.chapters,
        candidates.values.map((candidate) => candidate.edition),
        task.token,
        (book) => candidates[book.id]?.isCurrent() == true,
        saveCatalog,
      );
      if (next.length > task.chapters.length) return next;
      if (scan.finished && revision == scan.revision) {
        await scan.done;
        return next;
      }
      task.preparation = '等待已在检查的渠道返回目录';
      task.changed();
      await scan.waitForChange(revision);
    }
  }

  Future<void> _downloadBatch(
    BookDownloadTask task,
    BookDownloadPlan plan,
    List<BookChapter> range,
    Map<String, String> blockedReasons,
    Map<String, String> failedReasons,
    _BookAggregateScan? scan, {
    required bool initial,
  }) async {
    task.preparation = '正在核对已下载章节';
    task.changed();
    final saved = plan.refreshText && task.book.kind == BookKind.text
        ? const <String>{}
        : await repository.reusableDownloads(
            task.book,
            range,
            task.token,
            onProgress: (checked, total) {
              task.preparation = '核对已下载章节 $checked/$total';
              task._progressChanged();
            },
          );
    task.token.check();
    blockedReasons.removeWhere((id, _) => saved.contains(id));
    failedReasons.removeWhere((id, _) => saved.contains(id));
    final chapters = range
        .where((chapter) => !saved.contains(chapter.id))
        .toList();
    task.total += chapters.length;
    task.preparation = null;
    task.changed();
    if (chapters.isEmpty) return;
    await _downloadRange(
      task,
      chapters,
      plan,
      blockedReasons,
      failedReasons,
      scan,
      initial: initial,
    );
  }

  Future<T?> _tryDirectText<T>(
    BookDownloadTask task,
    CancellationToken transfer,
    BookDownloadPlan plan,
    Future<T?> Function() load,
  ) async {
    task.token.check();
    if (transfer.isCancelled) return null;
    try {
      return await load();
    } on ContentBlocked {
      if (!task.token.isCancelled) task._stoppedByPolicy = true;
      task.token.cancel();
      rethrow;
    } on Exception catch (error) {
      task.token.check();
      if (transfer.isCancelled) return null;
      final refusal = task._sourceHealth.failed(task.book.sourceId, error);
      // Direct requests have no automatic retries. Even a short Retry-After
      // must not turn into an immediate burst of chapter requests.
      if (refusal == null || !plan.fallback) {
        task._sourcePause ??=
            refusal ?? BookDownloadSourceUnavailable.fromThrottle(error);
        if (task._sourcePause != null) transfer.cancel();
      }
      return null;
    }
  }

  /// Only one phase owns the network at a time. A rejected volume leaves
  /// its IDs pending for the ordinary, shared chapter pool.
  Future<List<BookChapter>> _downloadDirect(
    BookDownloadTask task,
    BookDownloadPlan plan,
    List<BookChapter> chapters,
    Future<void> Function(List<BookChapter>, DirectBookText) save,
  ) async {
    final book = task.book;
    final token = task.token;
    final segmented = repository.hasVolumeText(book);
    if (segmented
        ? !task.fetchedCatalog
        : chapters.length < 2 || chapters.length * 2 < task.chapters.length) {
      return chapters;
    }
    // A resumed plan may also contain chapters from supplementary sources.
    // They must not shift the site's volume boundaries.
    final catalog = segmented
        ? task.chapters.sublist(0, task._freshChapterCount)
        : task.chapters;
    final pending = {for (final c in chapters) c.id};
    final candidates = catalog.where((c) => pending.contains(c.id)).toList();
    if (candidates.isEmpty) return chapters;
    final transfer = CancellationToken();
    final detach = token.listen(transfer.cancel);
    task._textTransfer = transfer;
    task.preparation = '正在核对 TXT 下载目录';
    task.changed();
    try {
      final parts = await _tryDirectText(
        task,
        transfer,
        plan,
        () => _textSlots.run(
          transfer,
          () => repository.directTextParts(book, catalog, candidates, transfer),
        ),
      );
      if (parts == null || parts.isEmpty) return chapters;
      // Each worker can hold a 16 MiB file plus its decoded text. Never
      // multiply this pool by the chapter concurrency setting.
      final workers = math.min(
        math.min(
          BookDownloadSlots.maxVolumes,
          repository.parallelism[BookPool.origin],
        ),
        _concurrencyFor(book, parts.length),
      );
      var cursor = 0, completed = 0;
      final received = <int, int>{};
      var bytes = 0;
      final elapsed = Stopwatch()..start();
      void progress(int index, {bool immediate = false}) {
        if (transfer.isCancelled) return;
        final size = bytes < 1024 * 1024
            ? '${(bytes / 1024).ceil()} KiB'
            : '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MiB';
        final stage = workers == 1
            ? parts[index].progress
            : 'TXT 已处理 $completed/${parts.length} 卷 · 同时处理 ${received.length} 卷';
        final seconds = elapsed.elapsedMilliseconds / 1000;
        final speed = seconds < 1 || bytes == 0
            ? ''
            : ' · 平均 ${(bytes / 1024 / seconds).toStringAsFixed(1)} KiB/s';
        task.preparation = '$stage · 已接收 $size$speed';
        if (immediate) {
          task.changed();
        } else {
          task._progressChanged();
        }
      }

      Future<void> worker() async {
        while (!transfer.isCancelled &&
            cursor < parts.length &&
            task._sourcePause == null &&
            task._sourceHealth.unavailable(book.sourceId) == null) {
          token.check();
          final index = cursor++;
          final part = parts[index];
          try {
            await _textSlots.run(transfer, () async {
              received[index] = 0;
              progress(index, immediate: true);
              final direct = await _tryDirectText(
                task,
                transfer,
                plan,
                () => part.load((count) {
                  if (transfer.isCancelled || !received.containsKey(index)) {
                    return;
                  }
                  bytes += count - received[index]!;
                  received[index] = count;
                  progress(index);
                }),
              );
              token.check();
              if (direct != null) {
                task._sourceHealth.succeeded(book.sourceId);
                await save(part.pending, direct);
                // Includes filtered chapters. Never retry them over the network.
                pending.removeAll(part.pending.map((c) => c.id));
              }
              received.remove(index);
              completed++;
              progress(index);
            }, volume: true);
          } on RequestCancelled {
            token.check();
            if (!transfer.isCancelled) rethrow;
            return;
          }
        }
      }

      await Future.wait(List.generate(workers, (_) => worker()));
      token.check();
      return chapters.where((c) => pending.contains(c.id)).toList();
    } finally {
      detach();
      task._textTransfer = null;
      if (!token.isCancelled) task.preparation = null;
      task.changed();
    }
  }

  Future<void> _downloadRange(
    BookDownloadTask task,
    List<BookChapter> chapters,
    BookDownloadPlan plan,
    Map<String, String> blockedReasons,
    Map<String, String> failedReasons,
    _BookAggregateScan? scan, {
    required bool initial,
  }) async {
    final book = task.book;
    final token = task.token;
    // All workers share a single lazy search. A matching verified result can
    // be used while the slower catalogues are still being fetched.
    _BookAggregateScan? lazyScan;
    _BookAggregateScan search() =>
        scan ?? (lazyScan ??= _startAggregateScan(task, aggregate: false));
    final fallback = _BookFallbackRoutes(repository, task);
    void saved(BookChapter chapter) {
      task.savedChapterIds.add(chapter.id);
      blockedReasons.remove(chapter.id);
      failedReasons.remove(chapter.id);
    }

    Future<void> process(
      List<BookChapter> chapters,
      DirectBookText? direct,
    ) async {
      var cursor = 0;
      final workers = _concurrencyFor(book, chapters.length);
      final probing =
          direct == null &&
          downloadChapter == null &&
          workers > 2 &&
          !task.otherSourcesOnly;
      final ready = probing ? Completer<void>() : null;
      var probesDone = 0;
      Future<void> worker(int end) async {
        while (cursor < end && (direct != null || task._sourcePause == null)) {
          final chapter = chapters[cursor++];
          token.check();
          try {
            if (direct != null) {
              await direct.saveBatch([chapter], token);
            } else {
              await _downloadOne(task, chapter, plan, fallback, search);
            }
            saved(chapter);
            if (ready != null && !ready.isCompleted) ready.complete();
          } on BookStorageFull catch (error) {
            task.error = '${error.message}，请清理空间后继续下载';
            task.pause();
            rethrow;
          } on ChapterContentBlocked catch (error) {
            token.check();
            task.failures++;
            task.blockedChapters[chapter.id] = error;
            failedReasons.remove(chapter.id);
            blockedReasons[chapter.id] = error.supervised
                ? '监管关键词命中'
                : '成人正文规则命中';
            task.error = '部分章节正文触发过滤，已跳过并继续下载其他章节；可验证复核或设置替换后续传';
          } on ContentBlocked {
            if (!token.isCancelled) task._stoppedByPolicy = true;
            token.cancel();
            rethrow;
          } on Exception catch (error) {
            token.check();
            task.failures++;
            final reason = bookDownloadFailureReason(error);
            task.failedChapters[chapter.id] = reason;
            failedReasons[chapter.id] = reason;
            task._sourcePause ??= error is BookDownloadSourceUnavailable
                ? error
                : BookDownloadSourceUnavailable.fromThrottle(error);
            // Stop assigning network work, but do not cancel successful peer
            // responses between validation and commit. Manual pause and
            // policy changes still cancel the entire task immediately.
          }
          task.finished++;
          if (task.finished == 1 && task.total > 1 && !token.isCancelled) {
            task.changed();
          } else {
            task._progressChanged();
          }
          if (ready != null && !ready.isCompleted) return;
          await task._yieldIfBusy();
        }
      }

      if (direct != null) {
        for (final batch in direct.batches(chapters)) {
          token.check();
          try {
            await direct.saveBatch(batch, token);
            batch.forEach(saved);
            task.finished += batch.length;
            cursor += batch.length;
            task._progressChanged();
            await task._yieldIfBusy();
          } on BookStorageFull catch (error) {
            task.error = '${error.message}，请清理空间后继续下载';
            task.pause();
            rethrow;
          } on Exception catch (error) {
            token.check();
            if (error is ContentBlocked && error is! ChapterContentBlocked) {
              task._stoppedByPolicy = true;
              token.cancel();
              rethrow;
            }
            // Isolate a filtered or malformed chapter without refetching.
            await worker(cursor + batch.length);
          }
        }
        return;
      }
      // Only two requests probe a new source. A single successful chapter
      // releases the rest of the pool, even if its peer is stalled or retrying.
      Future<void> run(int slot) async {
        if (ready != null) {
          if (slot < 2) {
            try {
              await worker(2);
            } finally {
              if (++probesDone == 2 && !ready.isCompleted) ready.complete();
            }
          }
          await ready.future;
        }
        await worker(chapters.length);
      }

      await Future.wait(List.generate(workers, run));
    }

    try {
      final preferDirect =
          initial &&
          plan.fullBook &&
          !task.otherSourcesOnly &&
          plan.preferDirect &&
          downloadChapter == null &&
          repository.hasDirectText(book);
      final remaining = preferDirect
          ? await _downloadDirect(task, plan, chapters, process)
          : chapters;
      if (task._sourcePause == null && remaining.isNotEmpty) {
        token.check();
        if (preferDirect) {
          task.preparation = '正在逐章补齐剩余 ${remaining.length} 章';
          task.changed();
        }
        await process(remaining, null);
        if (preferDirect && !token.isCancelled) task.preparation = null;
      }
    } finally {
      await lazyScan?.close();
    }
  }

  Future<void> _downloadOne(
    BookDownloadTask task,
    BookChapter chapter,
    BookDownloadPlan plan,
    _BookFallbackRoutes fallback,
    _BookAggregateScan Function() search,
  ) async {
    final book = task.book;
    final token = task.token;
    Future<void> attempt(Future<void> Function() load) =>
        retryBookChapter(token, plan.retryCount, () {
          Future<void> guarded() {
            if (task._sourcePause case final refusal?) throw refusal;
            return load();
          }

          return book.kind == BookKind.text
              ? _textSlots.run(token, guarded)
              : guarded();
        });
    Exception original = const BookDownloadChapterUnmatched();
    if (!task.otherSourcesOnly) {
      try {
        await attempt(() {
          if (downloadChapter case final callback?) {
            return callback(book, chapter, token);
          }
          return repository.download(
            book,
            chapter,
            token,
            sourceHealth: task._sourceHealth,
          );
        });
        return;
      } on BookStorageFull {
        rethrow;
      } on ContentBlocked {
        rethrow;
      } on Exception catch (error) {
        token.check();
        if (task._sourcePause != null ||
            !plan.fallback ||
            book.kind == BookKind.comic) {
          rethrow;
        }
        original = error;
      }
    }
    final scan = search();
    final attempted = <String>{};
    Object? lastFailure;
    while (true) {
      token.check();
      final revision = scan.revision;
      final editions = scan.current.values
          .map((candidate) => candidate.edition)
          .where((edition) => edition.book.sourceId != book.sourceId)
          .toList();
      final routes = [
        for (final edition in editions)
          if (!attempted.contains(edition.book.id))
            if (fallback.match(edition, chapter) case final match?)
              (edition.book, match),
      ];
      if (routes.isNotEmpty) {
        attempted.addAll(routes.map((route) => route.$1.id));
        try {
          await attempt(
            () => repository.download(
              book,
              chapter,
              token,
              matchedAlternatives: routes,
              tryOriginal: false,
              sourceHealth: task._sourceHealth,
            ),
          );
          return;
        } on BookStorageFull {
          rethrow;
        } on ContentBlocked {
          rethrow;
        } on Exception catch (failure) {
          token.check();
          lastFailure = failure;
          // Other sources might have arrived during the failed request.
          continue;
        }
      }
      if (scan.finished) {
        await scan.done;
        token.check();
        if (original is BookDownloadSourceUnavailable) {
          if (!editions.any(fallback.available)) throw original;
          if (lastFailure == null ||
              lastFailure is BookDownloadSourceUnavailable) {
            throw const BookDownloadChapterUnmatched();
          }
        }
        if (lastFailure != null &&
            lastFailure is! BookDownloadSourceUnavailable) {
          throw lastFailure;
        }
        throw original;
      }
      await scan.waitForChange(revision);
    }
  }

  void _policyChanged() {
    final next = bookSitePolicySnapshot(repository.policy);
    final changed = next != _policySnapshot;
    _policySnapshot = next;
    for (final task in _tasks.values) {
      if (!repository.closing &&
          !changed &&
          repository.bookAllowed(task.book)) {
        continue;
      }
      if (task.status == BookDownloadStatus.running &&
          !task.token.isCancelled) {
        if (!repository.closing) task._stoppedByPolicy = true;
        task.pause();
      }
    }
  }

  void _vaultChanged() {
    if (repository.store.vault.unlocked) return;
    for (final task in _tasks.values) {
      if (task.status == BookDownloadStatus.running &&
          !task.token.isCancelled &&
          repository.store.vault.isPrivate(task.book.id)) {
        task.pause();
      }
    }
  }

  Future<void> close() async {
    _closed = true;
    repository.policy.removeListener(_policyChanged);
    repository.sourceRiskChanges.removeListener(_policyChanged);
    repository.store.vault.removeListener(_vaultChanged);
    final tasks = _tasks.values.toList();
    for (final task in tasks) {
      task.pause();
    }
    await Future.wait(tasks.map((task) => task.done));
  }
}

final class _BookFallbackRoutes {
  _BookFallbackRoutes(this.repository, this.task);

  final BooksRepository repository;
  final BookDownloadTask task;
  late final _target = BookChapterFallbackIndex(task.chapters);
  final _indexes = <List<BookChapter>, BookChapterFallbackIndex>{};

  bool available(BookEdition edition) =>
      task._sourceHealth.unavailable(edition.book.sourceId) == null;

  BookChapter? match(BookEdition edition, BookChapter chapter) {
    if (!available(edition)) return null;
    if (task.book.kind != BookKind.text) {
      return repository.matchingChapter(edition.chapters, chapter);
    }
    final index = _indexes.putIfAbsent(
      edition.chapters,
      () => BookChapterFallbackIndex(edition.chapters),
    );
    return _target.match(chapter, index);
  }
}

/// Keeps verified results available while slower catalog requests are in flight.
final class _BookAggregateScan {
  _BookAggregateScan(
    CancellationToken parent,
    Future<void> Function(_BookAggregateScan) run,
    void Function() onFinished,
  ) {
    final unlink = parent.listen(stop);
    done =
        Future.any([
          Future<void>.sync(() {
            token.check();
            return run(this);
          }),
          _stopped.future,
        ]).whenComplete(() {
          unlink();
          finished = true;
          _signal();
          onFinished();
        });
    // The chapter workers can be busy when the scanner settles.
    unawaited(done.then<void>((_) {}, onError: (Object _, StackTrace _) {}));
  }

  final token = CancellationToken();
  final _stopped = Completer<void>();
  final _verified = <String, VerifiedBookEdition>{};
  var _change = Completer<void>();
  late final Future<void> done;
  int revision = 0;
  bool finished = false;

  Map<String, VerifiedBookEdition> get current => {
    for (final entry in _verified.entries)
      if (entry.value.isCurrent()) entry.key: entry.value,
  };

  void publish(VerifiedBookEdition candidate) {
    if (token.isCancelled) return;
    _verified[candidate.edition.book.id] = candidate;
    _signal();
  }

  Future<void> waitForChange(int previous) async {
    if (!finished && revision == previous) await _change.future;
  }

  void _signal() {
    revision++;
    _change.complete();
    _change = Completer<void>();
  }

  void stop() {
    if (_stopped.isCompleted) return;
    _stopped.complete();
    token.cancel();
  }

  Future<void> close() async {
    stop();
    await done.then<void>((_) {}, onError: (Object _, StackTrace _) {});
  }
}
