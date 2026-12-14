import 'dart:io';

import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/diagnostics/performance_counters.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/core/platform/foreground_workload.dart';
import 'package:zero_player/features/settings/application/settings_controller.dart';

const phaseTwoModes = {'all', 'novels', 'off'};

Future<void> seedPhaseTwoSample(Directory root, String mode) async {
  final db = AppDatabase(File('${root.path}/zero-player.sqlite'));
  final settings = SettingsController(db);
  try {
    await settings.load();
    final all = mode == 'all';
    await settings.update({
      'appHome': '/discover',
      'navigationGuideSeen': true,
      'startFullscreen': false,
      'recommendation': 'off',
      'backgroundProbe': false,
      'bookSiteAutoCheck': false,
      'cinemaEnabled': all,
      'liveEnabled': all,
      'musicEnabled': all,
      'radioEnabled': all,
      'cloudResourcesEnabled': all,
      'publicationsEnabled': all,
      'localVideoEnabled': all,
      'networkNovelsEnabled': mode != 'off',
      'networkComicsEnabled': all,
      'networkAudiobooksEnabled': all,
    });
  } finally {
    settings.dispose();
    await db.close();
  }
}

Map<String, Object?> phaseTwoSnapshot(AppServices services, Stopwatch clock) {
  final settings = services.settings.value;
  return {
    'milliseconds': clock.elapsedMicroseconds / 1000,
    'rssBytes': ProcessInfo.currentRss,
    'maxRssBytes': ProcessInfo.maxRss,
    'foregroundMaintenance': ForegroundWorkload.instance.maintenanceAllowed,
    'modules': {
      'cinema': settings.cinemaEnabled,
      'live': settings.liveEnabled,
      'music': settings.musicEnabled,
      'radio': settings.radioEnabled,
      'cloud': settings.cloudResourcesEnabled,
      'publications': settings.publicationsEnabled,
      'localVideo': settings.localVideoEnabled,
      'novels': settings.networkNovelsEnabled,
      'comics': settings.networkComicsEnabled,
      'audiobooks': settings.networkAudiobooksEnabled,
    },
    'initializedAudioControllers': {
      'radio': services.radioPlayerIfCreated != null,
      'music': services.musicPlayerIfCreated != null,
      'audiobook': services.audiobookPlayerIfCreated != null,
    },
    'counters': PerformanceCounters.snapshot(),
  };
}
