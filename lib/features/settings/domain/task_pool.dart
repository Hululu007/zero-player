enum TaskGroup {
  cinema('影院'),
  live('直播'),
  radio('广播'),
  music('音乐'),
  reading('网络小说'),
  comics('网络漫画'),
  audiobooks('网络听书'),
  publications('出版图书'),
  cloud('网盘资源'),
  shared('共用并发限制');

  const TaskGroup(this.label);
  final String label;
}

abstract interface class PoolOption {
  String get label;
  int get initial;
  int get maximum;
  TaskGroup get group;
}

enum TaskPool implements PoolOption {
  searchConcurrency(TaskGroup.cinema, '影片搜索', 8, 16),
  cinemaDiscovery(TaskGroup.cinema, '首页聚合加载', 2, 6),
  cinemaSwitch(TaskGroup.cinema, '播放换源搜索', 8, 16),
  probeConcurrency(TaskGroup.cinema, '手动渠道检测', 8, 16),
  cinemaPickerProbe(TaskGroup.cinema, '选源时检测渠道', 8, 16),
  cinemaBackgroundProbe(TaskGroup.cinema, '后台渠道检测', 8, 16),
  lineProbeConcurrency(TaskGroup.cinema, '片内线路检测', 8, 16),
  downloadConcurrency(TaskGroup.cinema, '同时下载剧集数', 2, 4),
  cinemaDownloadFallback(TaskGroup.cinema, '下载换源搜索', 4, 4),
  cinemaSynopsis(TaskGroup.cinema, '影片简介加载', 2, 2),
  liveManual(TaskGroup.live, '手动频道测活', 8, 16),
  liveRefresh(TaskGroup.live, '更新时检测频道', 8, 16),
  liveLists(TaskGroup.live, '内置订阅更新', 2, 4),
  liveGuide(TaskGroup.live, '节目单加载', 2, 4),
  radioManual(TaskGroup.radio, '手动电台测活', 8, 16),
  radioRefresh(TaskGroup.radio, '更新时检测电台', 8, 16),
  musicDownloads(TaskGroup.music, '同时下载歌曲数', 1, 4),
  musicSearch(TaskGroup.music, '歌曲聚合搜索', 3, 5),
  musicMatch(TaskGroup.music, '同曲换源搜索', 3, 5),
  musicSample(TaskGroup.music, '音源可用性检测', 12, 16),
  publicationSearch(TaskGroup.publications, '跨站搜索', 6, 12),
  publicationDetails(TaskGroup.publications, '每站详情加载', 8, 8),
  publicationCheck(TaskGroup.publications, '手动渠道检测', 3, 6),
  publicationAutoCheck(TaskGroup.publications, '后台渠道检测', 3, 6),
  publicationCovers(TaskGroup.publications, '图书封面加载', 6, 10),
  publicationJobs(TaskGroup.publications, '同时下载图书数', 2, 4),
  publicationRanges(TaskGroup.publications, '单文件分段下载', 3, 3),
  cloudSearch(TaskGroup.cloud, '跨渠道搜索', 5, 5),
  cloudRanges(TaskGroup.cloud, '单文件分段下载', 3, 3),
  subscriptionPreview(TaskGroup.shared, '追剧源同步时读取订阅', 5, 5),
  subscriptionVerify(TaskGroup.shared, '追剧源同步时验证点播', 4, 4),
  posters(TaskGroup.shared, '通用海报加载', 4, 8);

  const TaskPool(this.group, this.label, this.initial, this.maximum);
  @override
  final TaskGroup group;
  @override
  final String label;
  @override
  final int initial, maximum;

  static final byKey = values.asNameMap();
  static const existing = {
    searchConcurrency,
    probeConcurrency,
    lineProbeConcurrency,
    downloadConcurrency,
  };

  // Previously the player, fallback search and background monitor borrowed
  // the foreground values. Seed their independent limits on upgrade.
  static const inherited = {
    cinemaSwitch: searchConcurrency,
    cinemaDownloadFallback: searchConcurrency,
    cinemaBackgroundProbe: probeConcurrency,
    cinemaPickerProbe: probeConcurrency,
  };
}
