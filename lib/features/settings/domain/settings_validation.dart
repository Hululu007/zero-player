import 'book_parallelism.dart';
import 'task_pool.dart';
import 'app_fonts.dart';
import '../../music/domain/music_match.dart';

const automaticCheckSettings = <String>{
  'backgroundProbe',
  'bookSiteAutoCheck',
  'radioAutoRefresh',
  'liveAutoRefresh',
  'subscriptionAutoRefresh',
  'publicationAutoCheckEnabled',
  'cinemaPickerAutoCheck',
};

const appHomePaths = <String>{
  '/discover',
  '/',
  '/live',
  '/radio',
  '/music',
  '/reading',
  '/comics',
  '/audiobooks',
  '/publications',
  '/cloud-resources',
  '/local',
};

final _choices = <String, Set<String>>{
  'appHome': appHomePaths,
  'theme': {'cinema', 'dark', 'light', 'system'},
  'mode': {'auto', 'television'},
  'playerOrientation': {'system', 'landscape', 'auto'},
  'recommendation': {'douban', 'off'},
  'homeLayout': {'single', 'aggregate'},
  'filterStrategy': {'conservative', 'aggressive', 'confirm'},
  'musicSourceStrategy': musicSourceStrategies.keys.toSet(),
};

String stringSettingChoice(String key, Object? value, String fallback) =>
    value is String && _choices[key]?.contains(value) == true
    ? value
    : fallback;

void validateSetting(String key, Object? value) {
  if (key == 'bookParallelism') return BookParallelism.validate(value);
  if (key == 'font') {
    if (!validAppFont(value)) throw const FormatException('设置选项无效');
    return;
  }
  if (_choices.containsKey(key)) {
    if (!_choices[key]!.contains(value)) throw const FormatException('设置选项无效');
  } else if (key == 'manualLoadCount') {
    if (value is! int || value < 12 || value > 240) {
      throw const FormatException('加载数量无效');
    }
  } else if (key == 'homeChannel') {
    if (value is! String || value.length > 128) {
      throw const FormatException('默认频道无效');
    }
  } else if (TaskPool.byKey[key] case final pool?) {
    if (value is! int || value < 1 || value > pool.maximum) {
      throw const FormatException('并发设置无效');
    }
  } else if (key == 'filterSkipSeconds') {
    if (value is! int || value < 1 || value > 120) {
      throw const FormatException('跳过步长应为 1–120 秒');
    }
  } else if (key == 'prefetchSegments') {
    if (value is! int || value < 0 || value > 10) {
      throw const FormatException('预取设置无效');
    }
  } else if ({
    'cacheMiB',
    'episodeCacheMiB',
    'downloadMiB',
    'bookCoverCacheMiB',
  }.contains(key)) {
    final minimum = key == 'bookCoverCacheMiB'
        ? 0
        : key == 'downloadMiB'
        ? 128
        : 64;
    final maximum = key == 'downloadMiB'
        ? 1048576
        : key == 'cacheMiB'
        ? 16384
        : key == 'bookCoverCacheMiB'
        ? 128
        : 2048;
    if (value is! int || value < minimum || value > maximum) {
      throw const FormatException('容量设置无效');
    }
  } else if ({
    ...automaticCheckSettings,
    'publicationAutomaticImport',
    'publicationsEnabled',
    'cinemaEnabled',
    'liveEnabled',
    'radioEnabled',
    'musicEnabled',
    'cloudResourcesEnabled',
    'bookAggregateCertificateExceptions',
    'startFullscreen',
    'localVideoEnabled',
    'networkNovelsEnabled',
    'networkComicsEnabled',
    'networkAudiobooksEnabled',
    'navigationGuideSeen',
    'autoDownloadFallback',
    'multiSourceDownload',
    'gestures',
    'autoplay',
    'cache',
    'skip',
    'adFilter',
    'contentFilter',
    'filterOcr',
    'filterAsr',
    'filterKeywords',
    'filterAdult',
    'allowMetered',
    'cacheWhilePaused',
    'musicAggregate',
    'musicAutoFallback',
  }.contains(key)) {
    if (value is! bool) throw const FormatException('开关设置无效');
  } else {
    throw const FormatException('未知设置字段');
  }
}
