import '../../settings/domain/task_pool.dart';
import 'dart:async';
import '../../../core/platform/foreground_workload.dart';
import '../../settings/application/settings_controller.dart';
import 'source_probe.dart';
import '../../../core/network/request_scheduler.dart';

/// Background means asynchronous application work, not an Android OS service.
final class BackgroundSourceMonitor {
  BackgroundSourceMonitor(this.probe, this.settings);
  final SourceProbe probe;
  final SettingsController settings;
  Timer? _timer;
  Future<void>? _pending;
  bool _closed = false;
  bool _started = false;
  int _revision = 0;

  void start() {
    if (_started || _closed) return;
    _started = true;
    settings.addListener(_settingsChanged);
    ForegroundWorkload.instance.addListener(_workloadChanged);
    _settingsChanged();
  }

  void _settingsChanged() {
    if (!settings.value.cinemaEnabled || !settings.value.backgroundProbe) {
      _revision++;
      _timer?.cancel();
      _timer = null;
      probe.cancel();
    } else {
      _timer ??= Timer.periodic(const Duration(minutes: 30), (_) => check());
      check();
    }
  }

  void _workloadChanged() {
    if (!ForegroundWorkload.instance.maintenanceAllowed && _pending != null) {
      probe.cancel();
    }
  }

  void check() {
    if (_closed ||
        !settings.value.cinemaEnabled ||
        !settings.value.backgroundProbe ||
        _pending != null ||
        !ForegroundWorkload.instance.maintenanceAllowed) {
      return;
    }
    final revision = _revision;
    _pending = _run(revision).catchError((Object _) {}).whenComplete(() {
      _pending = null;
      if (revision != _revision && _timer != null) check();
    });
  }

  Future<void> _run(int revision) async {
    final now = DateTime.now();
    final all = await probe.repository.all();
    if (_closed ||
        revision != _revision ||
        !settings.value.cinemaEnabled ||
        !settings.value.backgroundProbe ||
        !ForegroundWorkload.instance.maintenanceAllowed) {
      return;
    }
    final due = all
        .where(
          (s) =>
              !s.suppressed &&
              (s.retryAfter == null || s.retryAfter!.isBefore(now)) &&
              (s.checkedAt == null ||
                  now.difference(s.checkedAt!) >
                      (s.enabled
                          ? const Duration(hours: 6)
                          : const Duration(minutes: 30))),
        )
        .toList();
    await probe.run(
      due,
      concurrency: settings.value.limit(TaskPool.cinemaBackgroundProbe),
      priority: RequestPriority.background,
      applyPolicy: true,
    );
  }

  Future<void> close() async {
    _closed = true;
    _timer?.cancel();
    if (_started) {
      settings.removeListener(_settingsChanged);
      ForegroundWorkload.instance.removeListener(_workloadChanged);
    }
    probe.cancel();
    await _pending;
    probe.dispose();
  }
}
