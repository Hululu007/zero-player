import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:window_manager/window_manager.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/app/application_bootstrap.dart';
import 'package:zero_player/core/platform/foreground_workload.dart';

import 'phase_two_sample_state.dart';

enum _ObservationState { both, foreground, background }

/// Entry point for isolated Windows startup measurements.
Future<void> main(List<String> args) async {
  if (!Platform.isWindows || args.length != 4) exit(2);
  final [mode, action, rootPath, reportPath] = args;
  if (!phaseTwoModes.contains(mode)) exit(2);
  final root = Directory(rootPath);
  final report = File(reportPath);
  if (report.absolute.parent.path.toLowerCase() !=
      root.absolute.parent.path.toLowerCase()) {
    exit(2);
  }
  try {
    if (!await File('${root.path}/test-workspace').exists()) exit(2);
    if (action == 'seed') {
      WidgetsFlutterBinding.ensureInitialized();
      await seedPhaseTwoSample(root, mode);
      await _write(report, {'mode': mode, 'seeded': true});
      exit(0);
    }
    final (state, duration) = switch (action.split(':')) {
      [final value] => (_ObservationState.both, value),
      ['foreground', final value] => (_ObservationState.foreground, value),
      ['background', final value] => (_ObservationState.background, value),
      _ => throw const FormatException('Unexpected observation state'),
    };
    final seconds = int.tryParse(duration);
    if (seconds == null || seconds < 0 || seconds > 1800) exit(2);
    await _sample(root, report, mode, Duration(seconds: seconds), state);
    exit(0);
  } catch (error, stack) {
    await _write(report, {'error': '$error', 'stack': '$stack'});
    exit(1);
  }
}

Future<void> _sample(
  Directory root,
  File report,
  String mode,
  Duration observation,
  _ObservationState state,
) async {
  final stopwatch = Stopwatch()..start();
  final binding = WidgetsFlutterBinding.ensureInitialized();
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
  try {
    await binding.endOfFrame;
    await binding.endOfFrame;
    await binding.waitUntilFirstFrameRasterized;
    final result = {
      'mode': mode,
      'startup': phaseTwoSnapshot(services, stopwatch),
    };
    await _write(report, result);
    if (observation == Duration.zero) return;
    if (state != _ObservationState.background) {
      await windowManager.focus();
      await _awaitWindow(true);
      result['foreground'] = await _observe(services, stopwatch, observation);
      await _write(report, result);
    }
    if (state != _ObservationState.foreground) {
      await windowManager.minimize();
      await _awaitWindow(false);
      result['background'] = await _observe(services, stopwatch, observation);
      await _write(report, result);
    }
  } finally {
    await services.close();
  }
}

Future<void> _awaitWindow(bool foreground) async {
  for (var index = 0; index < 50; index++) {
    final minimized = await windowManager.isMinimized();
    if (minimized != foreground &&
        ForegroundWorkload.instance.maintenanceAllowed == foreground) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  throw StateError('The measured window did not enter the requested state');
}

Future<List<Map<String, Object?>>> _observe(
  AppServices services,
  Stopwatch clock,
  Duration duration,
) async {
  final start = clock.elapsed;
  final samples = [phaseTwoSnapshot(services, clock)];
  while (clock.elapsed - start < duration) {
    final remaining = duration - (clock.elapsed - start);
    final wait = remaining < const Duration(minutes: 1)
        ? remaining
        : const Duration(minutes: 1);
    await Future<void>.delayed(wait);
    samples.add(phaseTwoSnapshot(services, clock));
  }
  return samples;
}

Future<void> _write(File report, Map<String, Object?> data) =>
    report.writeAsString(jsonEncode(data), flush: true);
