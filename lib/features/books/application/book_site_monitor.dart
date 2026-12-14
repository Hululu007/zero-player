import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/network/cancellation_token.dart';
import '../../settings/application/settings_controller.dart';
import '../data/book_store.dart' show BookSourceEntry;
import '../data/books_repository.dart';
import '../domain/book.dart';
import 'book_site_checks.dart';
import '../../../core/platform/foreground_workload.dart';

/// Runs only while the app process is alive, not as an OS background service.
final class BookSiteMonitor {
  BookSiteMonitor(
    this.checks,
    this.settings, {
    this.startDelay = const Duration(seconds: 30),
    this.interval = const Duration(minutes: 30),
    Iterable<BookKind> activeKinds = BookKind.values,
  }) : _activeKinds = Set.unmodifiable(activeKinds) {
    checks.books.sourceConfigurationChanges.addListener(_sourceRiskChanged);
  }
  final BookSiteChecks checks;
  final SettingsController settings;
  final Duration startDelay, interval;
  Timer? _initial, _periodic;
  CancellationToken? _token;
  Future<void>? _pending;
  int? _configurationAtStart;
  Set<BookKind> _activeKinds;
  bool _started = false, _closed = false;
  int _managementViews = 0;

  /// A management view holds this lease until disposal. Policy checks remain
  /// active; only automatic network sampling is suspended.
  VoidCallback pauseForManagement() {
    _managementViews++;
    _token?.cancel();
    var released = false;
    return () {
      if (released) return;
      released = true;
      _managementViews--;
    };
  }

  final _manual =
      <CancellationToken, ({BookKind? kind, Completer<void> done})>{};
  late String _policySnapshot;

  bool get _hasAutomaticScope =>
      _activeKinds.isNotEmpty &&
      (!checks.books.policy.supervision.enabled ||
          _activeKinds.contains(BookKind.text));

  bool get _allowed =>
      !_closed &&
      _hasAutomaticScope &&
      ForegroundWorkload.instance.maintenanceAllowed &&
      _manual.isEmpty &&
      _managementViews == 0 &&
      !checks.books.sourceRisksSuspended &&
      !checks.books.sourceConfigurationChanging &&
      settings.value.backgroundProbe &&
      settings.value.bookSiteAutoCheck &&
      !checks.books.policy.supervision.corrupted;

  void start() {
    if (_started || _closed) return;
    _started = true;
    if (_hasAutomaticScope) {
      unawaited(
        checks.books.ensureSiteObservations().catchError((
          Object error,
          StackTrace stack,
        ) {
          if (error is! RequestCancelled) {
            debugPrint('书源抽查版本初始化未完成: ${error.runtimeType}');
          }
        }),
      );
    }
    _policySnapshot = bookSitePolicySnapshot(checks.books.policy);
    ForegroundWorkload.instance.addListener(_policyChanged);
    settings.addListener(_policyChanged);
    checks.books.policy.addListener(_policyChanged);
    _updateSchedule();
  }

  /// Narrow the monitor's scope immediately, and wait for revoked scans.
  Future<void> setActiveKinds(Set<BookKind> kinds) async {
    final scopeReduced = !kinds.containsAll(_activeKinds);
    _activeKinds = Set.unmodifiable(kinds);
    if (_started && !_closed) _updateSchedule();
    final cancelled = _manual.entries
        .where((operation) => !_manualScopeAllowed(operation.value.kind))
        .toList();
    for (final operation in cancelled) {
      operation.key.cancel();
    }
    if (scopeReduced) await cancelCurrent();
    await Future.wait(
      cancelled.map((operation) => operation.value.done.future),
    );
  }

  void _updateSchedule() {
    if (!_hasAutomaticScope ||
        !settings.value.backgroundProbe ||
        !settings.value.bookSiteAutoCheck) {
      _initial?.cancel();
      _periodic?.cancel();
      _initial = _periodic = null;
      return;
    }
    if (_periodic != null) return;
    _initial = Timer(startDelay, () => unawaited(check()));
    _periodic = Timer.periodic(interval, (_) => unawaited(check()));
  }

  void _policyChanged() {
    _updateSchedule();
    final next = bookSitePolicySnapshot(checks.books.policy);
    if (next != _policySnapshot || !_allowed) _token?.cancel();
    _policySnapshot = next;
  }

  void _sourceRiskChanged() {
    if (checks.books.sourceRisksSuspended ||
        (_configurationAtStart != null &&
            _configurationAtStart !=
                checks.books.sourceConfigurationRevision)) {
      _token?.cancel();
    }
    if (checks.books.sourceRisksSuspended) {
      for (final token in _manual.keys.toList()) {
        token.cancel();
      }
    }
  }

  Future<void> check() {
    if (!_allowed) return Future.value();
    return _pending ??= _run()
        .catchError((Object error, StackTrace stack) {
          if (error is! RequestCancelled) {
            debugPrint('书源网页后台抽查未完成: ${error.runtimeType}');
          }
        })
        .whenComplete(() => _pending = null);
  }

  Future<void> _run() async {
    final token = _token = CancellationToken();
    _configurationAtStart = checks.books.sourceConfigurationRevision;
    try {
      if (checks.books.policy.supervision.enabled) {
        await checks.books.checkSupervisedBuiltinSites(token);
        return;
      }
      final entries = <BookSourceEntry>[];
      for (final kind in _activeKinds) {
        token.check();
        entries.addAll(await checks.books.sources(kind, enabledOnly: true));
      }
      token.check();
      if (!_allowed) return;
      final saved = await checks.load(entries);
      token.check();
      if (!_allowed) return;
      final now = DateTime.now();
      final due =
          entries.where((entry) {
            final check = saved[entry.source.id];
            return check == null || check.isDue(now);
          }).toList()..sort(
            (a, b) => (saved[a.source.id]?.nextDue.millisecondsSinceEpoch ?? 0)
                .compareTo(
                  saved[b.source.id]?.nextDue.millisecondsSinceEpoch ?? 0,
                ),
          );
      await checks.run(
        due.take(20).toList(),
        token,
        enabledOnly: true,
        background: true,
      );
    } finally {
      if (identical(_token, token)) {
        _token = null;
        _configurationAtStart = null;
      }
    }
  }

  /// Manual checks take priority and wait for any background I/O to stop.
  Future<void> cancelCurrent() async {
    _token?.cancel();
    await _pending;
  }

  bool _manualScopeAllowed(BookKind? kind) => kind == null
      ? _activeKinds.length == BookKind.values.length
      : _activeKinds.contains(kind);

  Future<T> whileManual<T>(
    CancellationToken token,
    Future<T> Function() action, {
    BookKind? kind,
  }) async {
    if (_closed) throw const FormatException('应用正在退出');
    if (!_manualScopeAllowed(kind)) {
      throw const FormatException('该阅读模块已停用');
    }
    if (checks.books.sourceRisksSuspended) {
      throw const FormatException('书源策略正在恢复，请稍后重试');
    }
    if (_manual.isNotEmpty) {
      throw const FormatException('书源网页抽查正在进行，请稍后再试');
    }
    final done = Completer<void>();
    _manual[token] = (kind: kind, done: done);
    try {
      await cancelCurrent();
      if (_closed) throw const FormatException('应用正在退出');
      token.check();
      final result = await action();
      token.check();
      return result;
    } finally {
      _manual.remove(token);
      done.complete();
    }
  }

  Future<void> close() async {
    _closed = true;
    _initial?.cancel();
    _periodic?.cancel();
    if (_started) {
      ForegroundWorkload.instance.removeListener(_policyChanged);
      settings.removeListener(_policyChanged);
      checks.books.policy.removeListener(_policyChanged);
    }
    checks.books.sourceConfigurationChanges.removeListener(_sourceRiskChanged);
    for (final token in _manual.keys.toList()) {
      token.cancel();
    }
    await cancelCurrent();
    await Future.wait(_manual.values.map((operation) => operation.done.future));
  }
}
