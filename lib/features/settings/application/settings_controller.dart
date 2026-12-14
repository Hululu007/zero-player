import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../../core/network/cancellation_token.dart';
import '../../../core/persistence/app_database.dart';
import '../../../core/persistence/installation_metadata.dart';
import '../domain/app_fonts.dart';
import '../domain/book_parallelism.dart';
import '../domain/task_pool.dart';
import '../domain/settings_validation.dart';

final class UserSettings {
  const UserSettings({
    this.theme = 'system',
    this.font = 'xiaolai',
    this.startFullscreen = true,
    this.navigationGuideSeen = false,
    this.appHome = '/discover',
    this.cinemaEnabled = true,
    this.liveEnabled = true,
    this.radioEnabled = true,
    this.musicEnabled = true,
    this.cloudResourcesEnabled = true,
    this.localVideoEnabled = true,
    this.networkNovelsEnabled = true,
    this.networkComicsEnabled = true,
    this.networkAudiobooksEnabled = true,
    this.manualLoadCount = 48,
    this.mode = 'auto',
    this.autoplay = true,
    this.cache = true,
    this.cacheMiB = 512,
    this.taskLimits = const {},
    this.bookParallelism = const BookParallelism(),
    this.bookCoverCacheMiB = 32,
    this.episodeCacheMiB = 256,
    this.prefetchSegments = 3,
    this.cacheWhilePaused = false,
    this.downloadMiB = 4096,
    this.skip = true,
    this.adFilter = false,
    this.contentFilter = false,
    this.filterOcr = false,
    this.filterAsr = false,
    this.filterKeywords = true,
    this.filterSkipSeconds = 20,
    this.filterStrategy = 'conservative',
    this.filterAdult = true,
    this.recommendation = 'douban',
    this.homeChannel = '',
    this.homeLayout = 'single',
    this.allowMetered = false,
    this.searchConcurrency = 8,
    this.probeConcurrency = 8,
    this.lineProbeConcurrency = 8,
    this.radioAutoRefresh = false,
    this.liveAutoRefresh = false,
    this.subscriptionAutoRefresh = false,
    this.publicationAutoCheckEnabled = false,
    this.cinemaPickerAutoCheck = false,
    this.backgroundProbe = false,
    this.bookSiteAutoCheck = false,
    this.publicationAutomaticImport = true,
    this.publicationsEnabled = true,
    this.bookAggregateCertificateExceptions = false,
    this.autoDownloadFallback = true,
    this.multiSourceDownload = false,
    this.downloadConcurrency = 2,
    this.gestures = true,
    this.playerOrientation = 'system',
    this.musicAggregate = true,
    this.musicAutoFallback = true,
    this.musicSourceStrategy = 'balanced',
  });
  final String theme;
  final String font;
  final bool startFullscreen;
  final bool navigationGuideSeen;
  final String appHome;
  final bool cinemaEnabled, liveEnabled, radioEnabled, musicEnabled;
  final bool cloudResourcesEnabled;
  final bool localVideoEnabled;
  final bool networkNovelsEnabled,
      networkComicsEnabled,
      networkAudiobooksEnabled;
  final int manualLoadCount;
  final String mode;
  final bool autoplay;
  final bool cache;
  final int cacheMiB;
  final BookParallelism bookParallelism;
  final Map<TaskPool, int> taskLimits;
  int limit(TaskPool pool) => switch (pool) {
    TaskPool.searchConcurrency => searchConcurrency,
    TaskPool.probeConcurrency => probeConcurrency,
    TaskPool.lineProbeConcurrency => lineProbeConcurrency,
    TaskPool.downloadConcurrency => downloadConcurrency,
    _ => taskLimits[pool] ?? pool.initial,
  };
  final int bookCoverCacheMiB;
  final int episodeCacheMiB;
  final int prefetchSegments;
  final bool cacheWhilePaused;
  final int downloadMiB;
  final bool skip;
  final bool adFilter;
  final bool contentFilter;
  final bool filterOcr, filterAsr;
  final bool filterKeywords;
  final int filterSkipSeconds;
  final String filterStrategy;
  final bool filterAdult;
  final String recommendation;
  final String homeChannel;
  final String homeLayout;
  final bool allowMetered;
  final int searchConcurrency;
  final int probeConcurrency;
  final int lineProbeConcurrency;
  final bool radioAutoRefresh;
  final bool liveAutoRefresh;
  final bool subscriptionAutoRefresh;
  final bool publicationAutoCheckEnabled;
  final bool cinemaPickerAutoCheck;
  final bool backgroundProbe;
  final bool bookSiteAutoCheck;
  final bool publicationAutomaticImport;
  final bool publicationsEnabled;
  final bool bookAggregateCertificateExceptions;
  final bool autoDownloadFallback;
  final bool multiSourceDownload;
  final int downloadConcurrency;
  final bool gestures;
  final String playerOrientation;
  final bool musicAggregate, musicAutoFallback;
  final String musicSourceStrategy;

  Map<String, Object> toMap() => {
    'theme': theme,
    'font': font,
    'startFullscreen': startFullscreen,
    'navigationGuideSeen': navigationGuideSeen,
    'appHome': appHome,
    'cinemaEnabled': cinemaEnabled,
    'liveEnabled': liveEnabled,
    'radioEnabled': radioEnabled,
    'musicEnabled': musicEnabled,
    'cloudResourcesEnabled': cloudResourcesEnabled,
    'localVideoEnabled': localVideoEnabled,
    'networkNovelsEnabled': networkNovelsEnabled,
    'networkComicsEnabled': networkComicsEnabled,
    'networkAudiobooksEnabled': networkAudiobooksEnabled,
    'manualLoadCount': manualLoadCount,
    'mode': mode,
    'autoplay': autoplay,
    'cache': cache,
    'cacheMiB': cacheMiB,
    'bookParallelism': bookParallelism.toJson(),
    for (final entry in taskLimits.entries) entry.key.name: entry.value,
    'bookCoverCacheMiB': bookCoverCacheMiB,
    'episodeCacheMiB': episodeCacheMiB,
    'prefetchSegments': prefetchSegments,
    'cacheWhilePaused': cacheWhilePaused,
    'downloadMiB': downloadMiB,
    'skip': skip,
    'adFilter': adFilter,
    'contentFilter': contentFilter,
    'filterOcr': filterOcr,
    'filterAsr': filterAsr,
    'filterKeywords': filterKeywords,
    'filterSkipSeconds': filterSkipSeconds,
    'filterStrategy': filterStrategy,
    'filterAdult': filterAdult,
    'recommendation': recommendation,
    'homeChannel': homeChannel,
    'homeLayout': homeLayout,
    'allowMetered': allowMetered,
    'searchConcurrency': searchConcurrency,
    'probeConcurrency': probeConcurrency,
    'lineProbeConcurrency': lineProbeConcurrency,
    'radioAutoRefresh': radioAutoRefresh,
    'liveAutoRefresh': liveAutoRefresh,
    'subscriptionAutoRefresh': subscriptionAutoRefresh,
    'publicationAutoCheckEnabled': publicationAutoCheckEnabled,
    'cinemaPickerAutoCheck': cinemaPickerAutoCheck,
    'backgroundProbe': backgroundProbe,
    'bookSiteAutoCheck': bookSiteAutoCheck,
    'publicationAutomaticImport': publicationAutomaticImport,
    'publicationsEnabled': publicationsEnabled,
    'bookAggregateCertificateExceptions': bookAggregateCertificateExceptions,
    'autoDownloadFallback': autoDownloadFallback,
    'multiSourceDownload': multiSourceDownload,
    'downloadConcurrency': downloadConcurrency,
    'gestures': gestures,
    'playerOrientation': playerOrientation,
    'musicAggregate': musicAggregate,
    'musicAutoFallback': musicAutoFallback,
    'musicSourceStrategy': musicSourceStrategy,
  };

  factory UserSettings.fromMap(Map<String, Object?> map) => UserSettings(
    font: appFontPreference(map['font']),
    startFullscreen: map['startFullscreen'] != false,
    navigationGuideSeen: map['navigationGuideSeen'] == true,
    appHome: stringSettingChoice('appHome', map['appHome'], '/discover'),
    cinemaEnabled: map['cinemaEnabled'] != false,
    liveEnabled: map['liveEnabled'] != false,
    radioEnabled: map['radioEnabled'] != false,
    musicEnabled: map['musicEnabled'] != false,
    cloudResourcesEnabled: map['cloudResourcesEnabled'] != false,
    localVideoEnabled: map['localVideoEnabled'] != false,
    networkNovelsEnabled: map['networkNovelsEnabled'] != false,
    networkComicsEnabled: map['networkComicsEnabled'] != false,
    networkAudiobooksEnabled: map['networkAudiobooksEnabled'] != false,
    manualLoadCount: ((map['manualLoadCount'] as num?)?.toInt() ?? 48).clamp(
      12,
      240,
    ),
    theme: stringSettingChoice('theme', map['theme'], 'system'),
    mode: stringSettingChoice('mode', map['mode'], 'auto'),
    autoplay: map['autoplay'] != false,
    cache: map['cache'] != false,
    cacheMiB: ((map['cacheMiB'] as num?)?.toInt() ?? 512).clamp(64, 16384),
    taskLimits: Map.unmodifiable({
      for (final pool in TaskPool.values)
        if (!TaskPool.existing.contains(pool))
          if ((map[pool.name] ?? map[TaskPool.inherited[pool]?.name])
              case final int n)
            pool: n.clamp(1, pool.maximum),
    }),
    bookParallelism: BookParallelism.from(map['bookParallelism']),
    bookCoverCacheMiB: ((map['bookCoverCacheMiB'] as num?)?.toInt() ?? 32)
        .clamp(0, 128),
    episodeCacheMiB: ((map['episodeCacheMiB'] as num?)?.toInt() ?? 256).clamp(
      64,
      2048,
    ),
    prefetchSegments: ((map['prefetchSegments'] as num?)?.toInt() ?? 3).clamp(
      0,
      10,
    ),
    cacheWhilePaused: map['cacheWhilePaused'] == true,
    downloadMiB: ((map['downloadMiB'] as num?)?.toInt() ?? 4096).clamp(
      128,
      1048576,
    ),
    skip: map['skip'] != false,
    adFilter: map['adFilter'] == true,
    contentFilter: map['contentFilter'] == true,
    filterOcr: map['filterOcr'] == true,
    filterAsr: map['filterAsr'] == true,
    filterKeywords: map['filterKeywords'] != false,
    filterSkipSeconds: ((map['filterSkipSeconds'] as num?)?.toInt() ?? 20)
        .clamp(1, 120),
    filterStrategy: stringSettingChoice(
      'filterStrategy',
      map['filterStrategy'],
      'conservative',
    ),
    filterAdult: map['filterAdult'] != false,
    recommendation: stringSettingChoice(
      'recommendation',
      map['recommendation'],
      'douban',
    ),
    allowMetered: map['allowMetered'] == true,
    homeChannel:
        map['homeChannel'] is String &&
            (map['homeChannel'] as String).length <= 128
        ? map['homeChannel'] as String
        : '',
    homeLayout: stringSettingChoice('homeLayout', map['homeLayout'], 'single'),
    searchConcurrency: ((map['searchConcurrency'] as num?)?.toInt() ?? 8).clamp(
      1,
      16,
    ),
    probeConcurrency: ((map['probeConcurrency'] as num?)?.toInt() ?? 8).clamp(
      1,
      16,
    ),
    lineProbeConcurrency: ((map['lineProbeConcurrency'] as num?)?.toInt() ?? 8)
        .clamp(1, 16),
    radioAutoRefresh: map['radioAutoRefresh'] == true,
    liveAutoRefresh: map['liveAutoRefresh'] == true,
    subscriptionAutoRefresh: map['subscriptionAutoRefresh'] == true,
    publicationAutoCheckEnabled: map['publicationAutoCheckEnabled'] == true,
    cinemaPickerAutoCheck: map['cinemaPickerAutoCheck'] == true,
    backgroundProbe: map['backgroundProbe'] == true,
    bookSiteAutoCheck: map['bookSiteAutoCheck'] == true,
    publicationAutomaticImport: map['publicationAutomaticImport'] != false,
    publicationsEnabled: map['publicationsEnabled'] != false,
    bookAggregateCertificateExceptions:
        map['bookAggregateCertificateExceptions'] == true,
    autoDownloadFallback: map['autoDownloadFallback'] != false,
    multiSourceDownload: map['multiSourceDownload'] == true,
    downloadConcurrency: ((map['downloadConcurrency'] as num?)?.toInt() ?? 2)
        .clamp(1, 4),
    gestures: map['gestures'] != false,
    musicAggregate: map['musicAggregate'] != false,
    musicAutoFallback: map['musicAutoFallback'] != false,
    musicSourceStrategy: stringSettingChoice(
      'musicSourceStrategy',
      map['musicSourceStrategy'],
      'balanced',
    ),
    playerOrientation: stringSettingChoice(
      'playerOrientation',
      map['playerOrientation'],
      'system',
    ),
  );
}

final class SettingsController extends ChangeNotifier {
  SettingsController(
    this.db, {
    this.authorize,
    this.adultFilterRequired,
    this.authorizeAdultDisable,
    this.authorizeContentFilter,
    this.prepareAuthorization,
  });
  final AppDatabase db;
  final void Function()? authorize;
  final bool Function()? adultFilterRequired;
  final void Function()? authorizeAdultDisable, authorizeContentFilter;
  final Future<void> Function()? prepareAuthorization;
  UserSettings value = const UserSettings();
  late Future<void> _pending = Future.value();
  Future<void>? _closing;
  bool _disposed = false;
  Future<void> load() {
    if (_disposed || _closing != null) {
      return Future.error(StateError('Settings are closed'));
    }
    final operation = _pending.then((_) => _load());
    _pending = operation.catchError((Object _) {});
    return operation;
  }

  /// Revoking a preference stops only the automatic operation it authorized.
  Future<void> runAutomatic(
    bool Function(UserSettings) enabled,
    Future<void> Function(CancellationToken) action,
  ) async {
    if (_disposed || _closing != null || !enabled(value)) return;
    final token = CancellationToken();
    void onChanged() {
      if (!enabled(value)) token.cancel();
    }

    addListener(onChanged);
    try {
      await action(token);
    } on RequestCancelled {
      if (!token.isCancelled) rethrow;
    } finally {
      removeListener(onChanged);
    }
  }

  Future<void> _load() async {
    if (_disposed || _closing != null) throw StateError('Settings are closed');
    await prepareAuthorization?.call();
    final rows = await db.rows('SELECT key,value FROM settings');
    final values = <String, Object?>{};
    for (final row in rows) {
      final key = row['key'] as String;
      try {
        var decoded = jsonDecode(row['value'] as String);
        if (key == 'recommendation' && {'bangumi', 'hot'}.contains(decoded)) {
          decoded = 'douban';
          await db.write('UPDATE settings SET value=? WHERE key=?', [
            jsonEncode(decoded),
            key,
          ]);
        }
        validateSetting(key, decoded);
        values[key] = decoded;
      } on FormatException {
        debugPrint('Ignoring invalid setting: $key');
      }
    }
    // Fresh databases seed this key. Its absence identifies upgrades, including
    // existing installations that never changed any settings or cinema channel.
    final homePresent = rows.any((row) => row['key'] == 'appHome');
    if (!values.containsKey('appHome')) {
      final home = homePresent ? '/discover' : '/';
      await db.write('INSERT OR REPLACE INTO settings(key,value) VALUES(?,?)', [
        'appHome',
        jsonEncode(home),
      ]);
      values['appHome'] = home;
    }
    value = UserSettings.fromMap(values);
    if (!_disposed) notifyListeners();
  }

  Future<void> update(Map<String, Object> changes) {
    if (_disposed || _closing != null) {
      return Future.error(StateError('Settings are closed'));
    }
    final patch = Map<String, Object>.of(changes);
    final operation = _pending.then((_) => _update(patch));
    _pending = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  Future<void> _update(Map<String, Object> changes) async {
    await prepareAuthorization?.call();
    _checkAdultFilter(changes);
    for (final entry in changes.entries) {
      validateSetting(entry.key, entry.value);
    }
    for (final entry in TaskPool.inherited.entries) {
      if (changes.containsKey(entry.value.name)) {
        changes.putIfAbsent(entry.key.name, () => value.limit(entry.key));
      }
    }
    final next = UserSettings.fromMap({...value.toMap(), ...changes});
    await db.atomic(() async {
      _checkAdultFilter(changes);
      for (final entry in changes.entries) {
        await db.customStatement(
          'INSERT OR REPLACE INTO settings(key,value) VALUES(?,?)',
          [entry.key, jsonEncode(entry.value)],
        );
      }
      if (changes.containsKey('appHome')) {
        await db.customStatement('DELETE FROM app_meta WHERE key=?', [
          appHomeDefaultKey,
        ]);
      }
    }, tables: {'settings', if (changes.containsKey('appHome')) 'app_meta'});
    value = next;
    if (!_disposed) notifyListeners();
  }

  void _checkAdultFilter(Map<String, Object> changes) {
    if ([
      ...automaticCheckSettings,
      'bookAggregateCertificateExceptions',
    ].any(changes.containsKey)) {
      authorize?.call();
    }
    if ([
      'contentFilter',
      'filterOcr',
      'filterAsr',
      'filterKeywords',
    ].any((key) => changes[key] == false)) {
      authorizeContentFilter?.call();
    }
    if (changes.containsKey('filterSkipSeconds')) {
      authorizeContentFilter?.call();
    }
    if (changes.containsKey('filterStrategy')) authorizeContentFilter?.call();
    if (changes['filterAdult'] != false) return;
    if (adultFilterRequired?.call() == true) {
      throw const FormatException('监管模式强制开启成人过滤，请先验证密码关闭监管模式');
    }
    authorizeAdultDisable?.call();
    authorize?.call();
  }

  Future<void> close() => _closing ??= _pending.then((_) => dispose());

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    super.dispose();
  }
}
