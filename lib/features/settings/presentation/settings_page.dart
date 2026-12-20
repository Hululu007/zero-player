import '../../supervision/presentation/sensitive_action.dart';
import 'backup_restore.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'book_parallelism_dialog.dart';
import '../domain/task_pool.dart';
import '../domain/settings_validation.dart';
import 'package:flutter/services.dart';
import '../../../core/diagnostics/local_error_log.dart';
import '../../playback/application/playback_journal.dart';
import 'package:go_router/go_router.dart';
import '../../../app/app_services.dart';
import '../../../core/app_version.dart';
import '../../../app/app_layout.dart';
import '../../../app/app_destinations.dart';
import '../../../app/list_keyboard_navigation.dart';
import '../../../app/module_sources.dart';
import '../../../app/widgets.dart';
import '../../../core/platform/file_transfer.dart';
import 'home_preferences.dart';
import 'app_home_preference.dart';
import 'offline_speech_setting.dart';
import 'model_services_page.dart';
import '../domain/app_fonts.dart';
import '../../../app/navigation_guide.dart';
import 'disclaimer_dialog.dart';
import 'adult_filter_setting.dart';
import 'content_filter_setting.dart';
import 'lan_access_dialog.dart';
import '../../music/domain/music_match.dart';
import 'book_cover_cache_setting.dart';
import '../../books/application/book_prompt_templates.dart';
import '../../books/presentation/book_prompt_templates_page.dart';
import '../../books/presentation/book_text_policy_dialog.dart';
import '../../books/presentation/reader_speech_cache_dialog.dart';
import '../../books/presentation/reader_style.dart';

enum SettingsModule {
  cinema('/'),
  live('/live'),
  radio('/radio'),
  music('/music'),
  reading('/reading'),
  comics('/comics'),
  audiobooks('/audiobooks'),
  publications('/publications'),
  cloud('/cloud-resources'),
  local('/local');

  const SettingsModule(this.path);

  final String path;

  static SettingsModule? forPath(String path) =>
      values.where((module) => module.path == path).firstOrNull;

  String get label =>
      appDestinations.firstWhere((entry) => entry.$1 == path).$2;

  IconData get icon =>
      appDestinations.firstWhere((entry) => entry.$1 == path).$3;
}

Future<void> showModuleSettings(
  BuildContext context,
  AppServices services,
  SettingsModule module,
) {
  final page = SettingsPage(services: services);
  return page._open(
    context,
    '${module.label}设置',
    (context) => page._moduleOptions(context, module),
  );
}

final class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.services});
  final AppServices services;

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(20),
    children: [
      _section(context, '通用', Icons.tune, _generalOptions),
      _section(context, '监管', Icons.shield_outlined, _supervisionOptions),
      _section(context, '模块设置', Icons.apps_outlined, _moduleList),
    ],
  );

  Future<void> _open(
    BuildContext context,
    String title,
    List<Widget> Function(BuildContext) options,
  ) => Navigator.of(context, rootNavigator: true).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => Scaffold(
        appBar: AppBar(title: Text(title)),
        body: SafeArea(
          child: PageListNavigation(
            child: ListenableBuilder(
              listenable: Listenable.merge([
                services.settings,
                services.supervision,
              ]),
              builder: (context, _) => ListView(
                padding: const EdgeInsets.all(20),
                children: options(context),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _section(
    BuildContext context,
    String title,
    IconData icon,
    List<Widget> Function(BuildContext) options,
  ) => ListTile(
    leading: Icon(icon),
    title: Text(title),
    trailing: const Icon(Icons.chevron_right),
    onTap: () => _open(context, title, options),
  );

  List<Widget> _generalOptions(BuildContext context) => [
    _section(context, '启动与模块', Icons.home_outlined, _startupOptions),
    _section(context, '外观与输入', Icons.palette_outlined, _appearanceOptions),
    _section(context, '网络与存储', Icons.storage_outlined, _networkOptions),
    if (services.platform.android || Platform.isWindows)
      ListTile(
        leading: const Icon(Icons.settings_ethernet),
        title: const Text('模型服务'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.of(context, rootNavigator: true).push<void>(
          MaterialPageRoute(
            builder: (_) => ModelServicesPage(
              store: services.modelServices,
              supervision: services.supervision,
            ),
          ),
        ),
      ),
    ListTile(
      leading: const Icon(Icons.notes_outlined),
      title: const Text('阅读提示词'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.of(context, rootNavigator: true).push<void>(
        MaterialPageRoute(
          builder: (_) => BookPromptTemplatesPage(
            templates: BookPromptTemplates.global(
              services.db,
              authorizeChange: () =>
                  services.supervision.require(SensitiveOperation.settings),
            ),
            authorize: (context, change) => runSensitive(
              context,
              services.supervision,
              SensitiveOperation.settings,
              change,
            ),
            textAllowed: services.contentPolicy.textAllowed,
            accessChanges: services.contentPolicy,
            assistantUsesTemplates:
                services.bookReadingAssistant?.supportsCustomPrompts == true,
          ),
        ),
      ),
    ),
    _section(context, '备份与诊断', Icons.monitor_heart_outlined, _backupOptions),
    _section(context, '帮助', Icons.help_outline, _helpActions),
  ];

  List<Widget> _startupOptions(BuildContext context) => [
    AppHomePreference(services: services),
    for (final module in SettingsModule.values)
      if (module != SettingsModule.publications ||
          !services.platform.television)
        _moduleEnabled(context, module),
    if (!usesCompactNavigation(context, services.platform))
      _toggle(
        context,
        '启动时沉浸全屏',
        'startFullscreen',
        services.settings.value.startFullscreen,
        subtitle: '下次启动生效；当前会话可用 Esc、F11 或顶部按钮退出全屏',
      ),
  ];

  List<Widget> _supervisionOptions(BuildContext context) => [
    ListTile(
      leading: const Icon(Icons.admin_panel_settings_outlined),
      title: const Text('监管模式'),
      subtitle: const Text('密码保护、屏蔽频道和关键词、恢复码'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => context.push('/supervision'),
    ),
    AdultFilterSetting(
      policy: services.contentPolicy,
      access: services.installationAccess,
    ),
    ContentFilterSetting(services: services),
    ListTile(
      leading: const Icon(Icons.find_replace),
      title: const Text('小说文本敏感替换'),
      subtitle: const Text('验证监管密码后管理关键词或整段替换，保留原文'),
      onTap: () => showBookTextReplacements(context, services.books),
    ),
  ];

  List<Widget> _moduleList(BuildContext context) => [
    for (final module in SettingsModule.values)
      ListTile(
        leading: Icon(module.icon),
        title: Text(module.label),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => showModuleSettings(context, services, module),
      ),
  ];

  List<Widget> _moduleOptions(BuildContext context, SettingsModule module) {
    final options = switch (module) {
      SettingsModule.cinema => [
        _moduleEnabled(context, module),
        ..._cinemaOptions(context),
      ],
      SettingsModule.music => [
        _moduleEnabled(context, module),
        _moduleSourcesEntry(context, module),
        ..._musicOptions(context),
      ],
      SettingsModule.reading => [
        _moduleEnabled(context, module),
        _moduleSourcesEntry(context, module),
        _readerStyleEntry(context),
        if (services.platform.android || Platform.isWindows)
          const OfflineSpeechSetting(),
        if (services.platform.android || Platform.isWindows)
          ListTile(
            title: const Text('朗读缓存'),
            trailing: const Icon(Icons.chevron_right),
            enabled: services.settings.value.networkNovelsEnabled,
            onTap: () => _showSpeechCache(context),
          ),
        _readingSourcesEntry(context),
      ],
      SettingsModule.comics => [
        _moduleEnabled(context, module),
        _moduleSourcesEntry(context, module),
        _readerStyleEntry(context, comic: true),
        _readingSourcesEntry(context),
      ],
      SettingsModule.audiobooks => [
        _moduleEnabled(context, module),
        _moduleSourcesEntry(context, module),
        _readingSourcesEntry(context),
      ],
      SettingsModule.publications => [
        if (services.platform.television)
          const ListTile(title: Text('电视端暂不提供出版图书'))
        else ...[
          _moduleEnabled(context, module),
          _readerStyleEntry(context, rich: true),
          if (services.platform.android || Platform.isWindows)
            const OfflineSpeechSetting(),
          _toggle(
            context,
            '自动将出版下载任务入库',
            'publicationAutomaticImport',
            services.settings.value.publicationAutomaticImport,
            subtitle: services.settings.value.publicationsEnabled
                ? '关闭后，已下载文件保留在任务中，可手动入库。正在入库的文件会继续处理完成。'
                : '出版图书已停用，重新启用后将应用这里保存的偏好。',
            enabled: services.settings.value.publicationsEnabled,
          ),
        ],
        _networkEntry(context),
      ],
      SettingsModule.local => [
        _moduleEnabled(context, module),
        _videoGestures(context),
        _networkEntry(context),
      ],
      SettingsModule.live || SettingsModule.radio => [
        _moduleEnabled(context, module),
        _moduleSourcesEntry(context, module),
        _networkEntry(context),
      ],
      SettingsModule.cloud => [
        _moduleEnabled(context, module),
        _networkEntry(context),
      ],
    };
    if (module != SettingsModule.local &&
        !(module == SettingsModule.publications &&
            services.platform.television)) {
      final group = TaskGroup.values.byName(module.name);
      options.insert(1, parallelismEntry(context, services.settings, group));
    }
    return options;
  }

  Future<void> _showSpeechCache(BuildContext context) async {
    bool allowed() => services.settings.value.networkNovelsEnabled;
    if (!allowed()) return;
    await showReaderSpeechCache(
      context,
      cache: services.books.speechCache,
      allowed: allowed,
      changes: services.settings,
    );
  }

  Widget _moduleSourcesEntry(BuildContext context, SettingsModule module) =>
      ListTile(
        leading: const Icon(Icons.dns_outlined),
        title: const Text('渠道管理'),
        trailing: const Icon(Icons.chevron_right),
        onTap: services.availableDestination(module.path)
            ? () => showModuleSources(context, services, module.path)
            : null,
      );

  Widget _networkEntry(BuildContext context) =>
      _section(context, '网络与存储', Icons.storage_outlined, _networkOptions);

  Widget _readingSourcesEntry(BuildContext context) =>
      _section(context, '阅读来源', Icons.source_outlined, _readingSourceOptions);

  Widget _moduleEnabled(BuildContext context, SettingsModule module) {
    final settings = services.settings.value;
    const readingEffect = '关闭后拦截模块入口并暂停下载，已保存的阅读进度会保留。';
    final (key, enabled, effect) = switch (module) {
      SettingsModule.cinema => (
        'cinemaEnabled',
        settings.cinemaEnabled,
        '关闭后暂停点播、下载和渠道检测，保留已保存的进度。',
      ),
      SettingsModule.live => (
        'liveEnabled',
        settings.liveEnabled,
        '关闭后停止直播播放和直播频道更新。',
      ),
      SettingsModule.radio => (
        'radioEnabled',
        settings.radioEnabled,
        '关闭后停止广播播放和频道更新，保留收藏。',
      ),
      SettingsModule.music => (
        'musicEnabled',
        settings.musicEnabled,
        '关闭后停止播放并暂停下载，保留播放记录和文件。',
      ),
      SettingsModule.cloud => (
        'cloudResourcesEnabled',
        settings.cloudResourcesEnabled,
        '关闭后取消网盘搜索和下载，保留已保存文件和适用的续传分片。',
      ),
      SettingsModule.reading => (
        'networkNovelsEnabled',
        settings.networkNovelsEnabled,
        readingEffect,
      ),
      SettingsModule.comics => (
        'networkComicsEnabled',
        settings.networkComicsEnabled,
        readingEffect,
      ),
      SettingsModule.audiobooks => (
        'networkAudiobooksEnabled',
        settings.networkAudiobooksEnabled,
        '关闭后拦截模块入口并暂停下载，当前听书进度会保留。',
      ),
      SettingsModule.publications => (
        'publicationsEnabled',
        settings.publicationsEnabled,
        '关闭后暂停出版图书任务，保留已下载文件及阅读进度。网盘可继续浏览和直接保存。',
      ),
      SettingsModule.local => (
        'localVideoEnabled',
        settings.localVideoEnabled,
        '关闭后暂停本地播放并保留进度，也会拦截系统打开文件。',
      ),
    };
    return _toggle(
      context,
      '启用${module.label}',
      key,
      enabled,
      subtitle: effect,
    );
  }

  Widget _readerStyleEntry(
    BuildContext context, {
    bool rich = false,
    bool comic = false,
  }) => ListTile(
    leading: const Icon(Icons.text_fields),
    title: const Text('默认阅读样式'),
    subtitle: const Text('与阅读器共用设置，保存后在下次打开的阅读器中生效'),
    trailing: const Icon(Icons.chevron_right),
    onTap: () => perform(context, () async {
      final books = services.books;
      var initial = const ReaderPreferences();
      try {
        final data = await books.store.read(readerPreferencesKey);
        if (data is Map) initial = ReaderPreferences.fromJson(data);
      } on FormatException {
        // A malformed record can be replaced after the reader changes a value.
      }
      if (!context.mounted) return;
      var selected = initial;
      await showReaderSettings(
        context,
        initial,
        (value) => selected = value,
        rich: rich,
        comic: comic,
        fontStore: books.readerFonts,
      );
      if (!identical(initial, selected)) {
        await books.store.write(readerPreferencesKey, selected.toJson());
      }
    }),
  );

  List<Widget> _cinemaOptions(BuildContext context) {
    final settings = services.settings.value;
    return [
      ListTile(
        leading: const Icon(Icons.dns_outlined),
        title: const Text('视频源与订阅'),
        subtitle: const Text('候选、手动接口、导入、健康状态'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => context.push('/sources'),
      ),
      _choice(
        context,
        '影院推荐',
        'recommendation',
        settings.recommendation,
        const {'douban': '豆瓣', 'off': '关闭'},
      ),
      HomePreferences(services: services),
      _toggle(context, '自动播放下一集', 'autoplay', settings.autoplay),
      _toggle(
        context,
        '片段自动跳过',
        'skip',
        settings.skip,
        subtitle: '仅适用于同一来源、线路与接近的剧集时长',
      ),
      _toggle(
        context,
        '过滤显式广告分片',
        'adFilter',
        settings.adFilter,
        subtitle: '实验功能：只处理无加密静态 TS 单清单的成对 CUE 标记；不支持时保留原视频。离线文件保留完整原片。',
      ),
      _toggle(context, '边播边缓存 HLS 分片', 'cache', settings.cache),
      ..._cacheOptions(context),
      ..._videoDownloadOptions(context),
      _videoGestures(context),
    ];
  }

  List<Widget> _networkOptions(BuildContext context) {
    final settings = services.settings.value;
    return [
      ListTile(
        leading: const Icon(Icons.lan_outlined),
        title: const Text('局域网访问授权'),
        subtitle: const Text('仅允许明确授权的局域网媒体服务'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => showLanAccess(context, services),
      ),
      _section(context, '自动刷新与检测', Icons.sync, _automaticOptions),
      _section(
        context,
        '分模块并发设置',
        Icons.tune,
        (context) => [
          for (final group in TaskGroup.values)
            if (group != TaskGroup.publications ||
                !services.platform.television)
              parallelismEntry(context, services.settings, group),
        ],
      ),
      ..._performanceOptions(context),
      _downloadLimit(context, settings.downloadMiB),
      _toggle(
        context,
        '允许计费网络下载',
        'allowMetered',
        settings.allowMetered,
        subtitle: 'Android 离开前台会暂停下载，返回后可手动恢复',
      ),
      _choice(context, '可淘汰缓存容量', 'cacheMiB', '${settings.cacheMiB}', {
        for (final value in {128, 256, 512, 1024, 2048, settings.cacheMiB})
          '$value': '$value MiB',
      }, numeric: true),
      ..._bookCoverCacheOptions(context),
      ListTile(
        title: const Text('清理可淘汰缓存'),
        subtitle: const Text('包含书籍封面；保留下载任务和正在使用的媒体。清理 Android 本地视频副本后需重新选择'),
        trailing: const Icon(Icons.cleaning_services_outlined),
        onTap: () => perform(context, _clearCache, success: '缓存已清理'),
      ),
    ];
  }

  List<Widget> _backupOptions(BuildContext context) => [
    ..._dataActions(context),
    ..._runtimeOptions(context),
  ];

  List<Widget> _runtimeOptions(BuildContext context) => [
    if (services.platform.android)
      ListTile(
        leading: const Icon(Icons.notifications_outlined),
        title: const Text('下载与音乐通知'),
        onTap: () =>
            perform(context, services.platform.requestStatusNotifications),
      ),
    ListTile(
      leading: const Icon(Icons.monitor_heart_outlined),
      title: const Text('运行诊断'),
      subtitle: const Text('本机错误、应用退出原因和内存信息'),
      onTap: () => _showRuntimeDiagnostics(context),
    ),
  ];

  Future<void> _showRuntimeDiagnostics(BuildContext context) async {
    final previous = await PlaybackJournal(
      services.root,
    ).latestUnclosedReport();
    Map<String, Object?> device = const {};
    try {
      device = await services.platform.playbackDeviceSnapshot();
    } on Exception {
      // The local journal remains available if the Android bridge is absent.
    }
    if (!context.mounted) return;
    final report = [
      'Zero Player $appVersion',
      '当前进程 RSS：${(ProcessInfo.currentRss / (1024 * 1024)).round()} MiB',
      if (device.isNotEmpty)
        'Android 内存与退出记录\n${const JsonEncoder.withIndent('  ').convert(device)}',
      if (previous != null) '未正常关闭的播放会话\n$previous',
      'Flutter / Dart 记录\n${LocalErrorLog.report()}',
    ].join('\n\n');
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('运行诊断'),
        content: SingleChildScrollView(child: SelectableText(report)),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: report));
              if (context.mounted) Navigator.pop(context);
            },
            child: const Text('复制诊断'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Widget _downloadLimit(BuildContext context, int limit) =>
      _choice(context, '离线下载及本地副本容量（分别计算）', 'downloadMiB', '$limit', {
        for (final value in {1024, 4096, 8192, 16384, limit})
          '$value': '$value MiB',
      }, numeric: true);

  List<Widget> _bookCoverCacheOptions(BuildContext context) {
    final limit = services.settings.value.bookCoverCacheMiB;
    return [
      _choice(context, '书籍封面缓存容量', 'bookCoverCacheMiB', '$limit', {
        for (final value in {0, 16, 32, 64, 128, limit})
          '$value': value == 0 ? '关闭' : '$value MiB',
      }, numeric: true),
      BookCoverCacheSetting(services: services, limitMiB: limit),
    ];
  }

  List<Widget> _readingSourceOptions(BuildContext context) {
    final settings = services.settings.value;
    final supervision = services.supervision;
    final certificatesRequired = supervision.enabled || supervision.corrupted;
    return [
      _toggle(
        context,
        '书源自动网页抽查',
        'bookSiteAutoCheck',
        settings.bookSiteAutoCheck,
        subtitle: !settings.backgroundProbe
            ? '已保存的偏好。请先在「网络与存储 → 自动刷新与检测」开启后台检测源可用性。'
            : '定期检查已启用书源的首页；管理书源期间暂停。',
      ),
      _toggle(
        context,
        '阅读聚合使用已确认的证书',
        'bookAggregateCertificateExceptions',
        settings.bookAggregateCertificateExceptions && !certificatesRequired,
        subtitle: certificatesRequired
            ? '当前监管策略强制校验证书。'
            : '证书失效时默认跳过。可在单个渠道记住证书后开启。',
        enabled: !certificatesRequired,
      ),
    ];
  }

  List<Widget> _musicOptions(BuildContext context) {
    final settings = services.settings.value;
    return [
      _toggle(
        context,
        '聚合相同歌曲',
        'musicAggregate',
        settings.musicAggregate,
        subtitle: '歌名和歌手完全相同的结果合为一条',
      ),
      _toggle(
        context,
        '音乐预检与自动换源',
        'musicAutoFallback',
        settings.musicAutoFallback,
        subtitle: '预检即将播放的歌曲，遇到长时间卡顿或失败时尝试其他渠道',
      ),
      if (settings.musicAggregate || settings.musicAutoFallback)
        _choice(
          context,
          '音乐选源策略',
          'musicSourceStrategy',
          settings.musicSourceStrategy,
          musicSourceStrategies,
        ),
    ];
  }

  List<Widget> _appearanceOptions(BuildContext context) {
    final settings = services.settings.value;
    return [
      _choice(context, '主题', 'theme', settings.theme, const {
        'cinema': '影院 · 沉浸黑金',
        'dark': '深色 · 青灰',
        'light': '明亮 · 柔和暖白',
        'system': '跟随系统（默认）',
      }),
      _choice(context, '显示模式', 'mode', settings.mode, const {
        'auto': '自动 / 桌面 / 手机',
        'television': '电视大屏',
      }),
      _choice(context, '界面字体', 'font', settings.font, appFontLabels),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Text(
          '字形预览 · 发现好故事 0123456789',
          style: Theme.of(context).textTheme.titleMedium,
        ),
      ),
      if (usesCompactNavigation(context, services.platform))
        const ListTile(
          leading: Icon(Icons.phone_android),
          title: Text('手机导航'),
          subtitle: Text('浏览时保留系统栏；向下浏览隐藏底栏，向上浏览恢复。视频播放仍可全屏。'),
        ),
      _choice(
        context,
        '每次手动加载条目',
        'manualLoadCount',
        settings.manualLoadCount.toString(),
        {
          for (final count in {
            12,
            24,
            48,
            96,
            120,
            240,
            settings.manualLoadCount,
          })
            '$count': '$count 部（不足时显示剩余内容）',
        },
        numeric: true,
      ),
      const ListTile(
        title: Text('操作提示'),
        subtitle: Text(
          'Home / End 跳到当前列表首尾；PageUp / PageDown 翻页；Ctrl+K 搜索；Esc 取消搜索/返回；Ctrl+M 导航；F11 全屏。输入框内保留文本编辑快捷键。',
        ),
      ),
    ];
  }

  Future<void> _clearCache() async {
    await services.store.clearUnused();
    await services.offline.clearLocalCopies();
    services.posters.clear();
    await services.books.coverCache.clear();
    PaintingBinding.instance.imageCache.clear();
  }

  List<Widget> _helpActions(BuildContext context) => [
    ListTile(
      leading: const Icon(Icons.help_outline),
      title: const Text('查看导航引导'),
      subtitle: const Text('菜单、搜索和全屏操作提示'),
      onTap: () => showNavigationGuide(
        context,
        services.settings,
        platform: services.platform,
      ),
    ),
    ListTile(
      leading: const Icon(Icons.policy_outlined),
      title: const Text('免责声明与版权说明'),
      subtitle: const Text('项目定位、第三方资源及版权反馈渠道'),
      onTap: () => showResourceDisclaimer(context),
    ),
    ListTile(
      title: const Text('Zero Player $appVersion'),
      subtitle: const Text('AGPL-3.0-or-later · 本地数据 · 无需独立后端'),
      onTap: () => showLicensePage(
        context: context,
        applicationName: 'Zero Player',
        applicationVersion: appBuildVersion,
        applicationLegalese: 'AGPL-3.0-or-later\n媒体依赖许可见源码 NOTICE.md',
      ),
    ),
  ];

  List<Widget> _automaticOptions(BuildContext context) {
    final s = services.settings.value;
    return [
      const ListTile(
        title: Text('关闭后仍可手动刷新和检测'),
        subtitle: Text('刷新广播或直播列表时会逐条检测需要复查的线路，可能产生较多网络请求。'),
      ),
      _toggle(
        context,
        '自动刷新广播列表',
        'radioAutoRefresh',
        s.radioAutoRefresh,
        subtitle: '打开广播时，更新缺少本地列表或超过 24 小时的订阅。',
      ),
      _toggle(
        context,
        '自动刷新内置直播列表',
        'liveAutoRefresh',
        s.liveAutoRefresh,
        subtitle: '打开直播时，更新缺少本地列表或超过 24 小时的内置订阅。',
      ),
      _toggle(
        context,
        '自动刷新点播订阅',
        'subscriptionAutoRefresh',
        s.subscriptionAutoRefresh,
        subtitle: '启动或启用影院时，按订阅周期更新到期的来源。其中的直播列表仅在开启直播自动刷新后更新。',
      ),
      _toggle(
        context,
        '后台检测源可用性',
        'backgroundProbe',
        s.backgroundProbe,
        subtitle: '定期复检影院渠道，包括暂未启用的渠道。书源首页抽查还需在「阅读来源」中开启。',
      ),
      _toggle(
        context,
        '选源时自动测速',
        'cinemaPickerAutoCheck',
        s.cinemaPickerAutoCheck,
        subtitle: '选择影片来源时，检测候选渠道的接口延迟。',
      ),
      if (!services.platform.television)
        _toggle(
          context,
          '自动检测出版图书渠道',
          'publicationAutoCheckEnabled',
          s.publicationAutoCheckEnabled,
          subtitle: '打开出版图书的渠道页时，检查超过 24 小时未检测的已启用渠道。',
        ),
    ];
  }

  List<Widget> _performanceOptions(BuildContext context) {
    final s = services.settings.value;
    return [
      const ListTile(
        leading: Icon(Icons.info_outline),
        title: Text('网络传输安全'),
        subtitle: Text(
          '当前允许 HTTP 来源及 HTTPS 降级为 HTTP 的跳转。观看内容、搜索词和为同源配置的凭据可能明文传输；请优先选择可信的 HTTPS 来源。跨源跳转不会转发源站凭据。',
        ),
      ),
      _choice(
        context,
        '影院搜索并发数',
        'searchConcurrency',
        '${s.searchConcurrency}',
        {for (var i = 1; i <= 16; i++) '$i': '$i 路'},
        numeric: true,
      ),

      _choice(
        context,
        '影院手动渠道检测并发数',
        'probeConcurrency',
        '${s.probeConcurrency}',
        {for (var i = 1; i <= 16; i++) '$i': '$i 路'},
        numeric: true,
      ),
      _choice(
        context,
        '影院片内线路检测并发数',
        'lineProbeConcurrency',
        '${s.lineProbeConcurrency}',
        {for (var i = 1; i <= 16; i++) '$i': '$i 路'},
        numeric: true,
      ),
    ];
  }

  Widget _videoGestures(BuildContext context) => _toggle(
    context,
    '播放屏幕手势',
    'gestures',
    services.settings.value.gestures,
    subtitle: '在线与本地视频共用；横滑快进，竖滑调节音量或亮度，长按倍速。',
  );

  List<Widget> _videoDownloadOptions(BuildContext context) {
    final s = services.settings.value;
    return [
      _toggle(
        context,
        '下载失败自动换源',
        'autoDownloadFallback',
        s.autoDownloadFallback,
        subtitle: '匹配同作品、年份和剧集；换源后整集重新下载',
      ),
      _toggle(
        context,
        '允许多源并发下载',
        'multiSourceDownload',
        s.multiSourceDownload,
        subtitle: '显式开启后按整集分配来源，不混拼不同源的视频分片',
      ),
      if (s.multiSourceDownload)
        _choice(
          context,
          '同时下载剧集数',
          'downloadConcurrency',
          '${s.downloadConcurrency}',
          {for (var i = 1; i <= 4; i++) '$i': '$i 集'},
          numeric: true,
        ),
    ];
  }

  List<Widget> _cacheOptions(BuildContext context) {
    final settings = services.settings.value;
    return [
      _choice(
        context,
        '单集缓存上限',
        'episodeCacheMiB',
        '${settings.episodeCacheMiB}',
        {
          for (final value in {
            64,
            128,
            256,
            512,
            1024,
            settings.episodeCacheMiB,
          })
            '$value': '$value MiB',
        },
        numeric: true,
      ),
      _choice(
        context,
        '向前预取分片',
        'prefetchSegments',
        '${settings.prefetchSegments}',
        {for (var value = 0; value <= 10; value++) '$value': '$value 个'},
        numeric: true,
      ),
      _toggle(
        context,
        '暂停播放时继续预取',
        'cacheWhilePaused',
        settings.cacheWhilePaused,
      ),
    ];
  }

  List<Widget> _dataActions(BuildContext context) => [
    ListTile(
      title: const Text('导出本地数据备份'),
      subtitle: const Text('包含设置、源请求头、历史和直播；不含离线视频、监管凭据和规则'),
      onTap: () => _backup(context),
    ),
    ListTile(
      title: const Text('从备份恢复'),
      subtitle: const Text('先校验预览，再替换本地配置；下载文件保留'),
      onTap: () => _restore(context),
    ),
  ];
  Widget _choice(
    BuildContext context,
    String title,
    String key,
    String value,
    Map<String, String> values, {
    bool numeric = false,
  }) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
    child: InputDecorator(
      decoration: InputDecoration(labelText: title),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          key: ValueKey('$key/$value'),
          value: value,
          isExpanded: true,
          items: [
            for (final entry in values.entries)
              DropdownMenuItem(
                value: entry.key,
                child: Text(entry.value, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (next) {
            if (next != null) {
              perform(
                context,
                () => services.settings.update({
                  key: numeric ? int.parse(next) : next,
                }),
              );
            }
          },
        ),
      ),
    ),
  );
  Widget _toggle(
    BuildContext context,
    String title,
    String key,
    bool value, {
    String? subtitle,
    bool enabled = true,
  }) => SwitchListTile(
    title: Text(title),
    subtitle: subtitle == null ? null : Text(subtitle),
    value: value,
    onChanged: !enabled
        ? null
        : (v) => perform(
            context,
            () => runSensitive(
              context,
              services.supervision,
              SensitiveOperation.settings,
              () => services.settings.update({key: v}),
              needed:
                  key == 'filterAdult' && !v ||
                  automaticCheckSettings.contains(key) ||
                  key == 'bookAggregateCertificateExceptions',
            ),
          ),
  );
  Future<void> _backup(BuildContext context) => perform(context, () async {
    if (!await confirm(
      context,
      '保存个人备份',
      '备份含源请求头与完整 URL，可能含凭据。请选择自己的存储位置，不要作为公开源分享文件。',
    )) {
      return;
    }
    if (!context.mounted) return;
    await runSensitive(
      context,
      services.supervision,
      SensitiveOperation.export,
      () async => FileTransfer.saveText(
        'zero-player-backup.json',
        await services.backup.export(),
      ),
    );
  });
  Future<void> _restore(BuildContext context) => perform(context, () async {
    final text = await FileTransfer.readText();
    if (text == null) return;
    final preview = await services.backup.preview(text);
    if (!context.mounted) return;
    await confirmBackupRestore(context, services, preview);
  });
}
