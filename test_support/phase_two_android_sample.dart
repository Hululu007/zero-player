import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/app/application_bootstrap.dart';
import 'package:zero_player/core/platform/foreground_workload.dart';
import 'package:zero_player/features/publications/application/publication_android_worker.dart';

import 'phase_two_sample_state.dart';

@pragma('vm:entry-point')
Future<void> publicationBackgroundMain() => runPublicationAndroidWorker();

Future<void> main() async {
  if (!Platform.isAndroid) return;
  final clock = Stopwatch()..start();
  final binding = WidgetsFlutterBinding.ensureInitialized();
  final files = await getApplicationSupportDirectory();
  final control = File('${files.path}/phase-two-startup-control.json');
  if (!await control.exists()) return;
  final command = jsonDecode(await control.readAsString());
  if (command
      case {
        'run': final String run,
        'sample': final String sample,
        'mode': final String mode,
        'seconds': final int seconds,
      }
      when RegExp(r'^[a-f0-9]{10}$').hasMatch(run) &&
          RegExp(r'^[a-z0-9-]{1,48}$').hasMatch(sample) &&
          phaseTwoModes.contains(mode) &&
          seconds >= 0 &&
          seconds <= 1800) {
    final root = Directory('${files.path}/phase-two-startup/$run/$mode');
    final report = File('${root.parent.path}/$sample.json');
    final seed = File('${root.path}/test-workspace');
    await root.create(recursive: true);
    final state = <String, Object?>{'mode': mode, 'pid': pid};
    Future<void> save() async {
      final pending = await File(
        '${report.path}.incoming',
      ).writeAsString(jsonEncode(state), flush: true);
      await pending.rename(report.path);
    }

    try {
      if (sample == '$mode-seed') {
        runApp(const SizedBox.shrink());
        await seedPhaseTwoSample(root, mode);
        await seed.create();
        state['seeded'] = true;
        await save();
      } else {
        if (!await seed.exists()) {
          throw StateError('Sample database is unseeded');
        }
        await _sample(
          binding,
          root,
          clock,
          Duration(seconds: seconds),
          state,
          save,
        );
      }
    } catch (error, stack) {
      state['error'] = '$error';
      state['stack'] = '$stack';
      await save();
    }
  }
}

Future<void> _sample(
  WidgetsBinding binding,
  Directory root,
  Stopwatch clock,
  Duration duration,
  Map<String, Object?> state,
  Future<void> Function() save,
) async {
  MediaKit.ensureInitialized();
  final ready = Completer<AppServices>();
  runApp(
    ApplicationBootstrap(
      createServices: () async {
        try {
          final services = await AppServices.create(dataDirectory: root);
          ready.complete(services);
          return services;
        } catch (error, stack) {
          ready.completeError(error, stack);
          rethrow;
        }
      },
    ),
  );
  final services = await ready.future.timeout(const Duration(seconds: 25));
  await binding.endOfFrame;
  await binding.endOfFrame;
  await binding.waitUntilFirstFrameRasterized;
  await _waitForState(binding, foreground: true);
  state['startup'] = phaseTwoSnapshot(services, clock);
  await save();
  if (duration == Duration.zero) return;

  state['foreground'] = await _observe(
    services,
    binding,
    clock,
    duration,
    foreground: true,
  );
  await save();
  await _waitForState(binding, foreground: false);
  state['background'] = await _observe(
    services,
    binding,
    clock,
    duration,
    foreground: false,
  );
  await save();
}

bool _expected(WidgetsBinding binding, bool foreground) => foreground
    ? binding.lifecycleState == AppLifecycleState.resumed &&
          ForegroundWorkload.instance.maintenanceAllowed
    : binding.lifecycleState == AppLifecycleState.paused &&
          !ForegroundWorkload.instance.maintenanceAllowed;

Future<void> _waitForState(
  WidgetsBinding binding, {
  required bool foreground,
}) async {
  for (var attempt = 0; attempt < 300; attempt++) {
    if (_expected(binding, foreground)) return;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  throw StateError('The Android sample did not enter the requested state');
}

Future<List<Map<String, Object?>>> _observe(
  AppServices services,
  WidgetsBinding binding,
  Stopwatch clock,
  Duration duration, {
  required bool foreground,
}) async {
  final end = clock.elapsed + duration;
  var unexpected = false;
  final listener = AppLifecycleListener(
    onStateChange: (_) {
      if (!_expected(binding, foreground)) unexpected = true;
    },
  );
  final snapshots = [phaseTwoSnapshot(services, clock)];
  try {
    while (clock.elapsed < end) {
      final remaining = end - clock.elapsed;
      const interval = Duration(minutes: 1);
      await Future<void>.delayed(remaining < interval ? remaining : interval);
      if (unexpected || !_expected(binding, foreground)) {
        throw StateError(
          'The Android sample switched state during measurement',
        );
      }
      snapshots.add(phaseTwoSnapshot(services, clock));
    }
    return snapshots;
  } finally {
    listener.dispose();
  }
}
