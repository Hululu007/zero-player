import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'app_services.dart';
import 'reading_navigation.dart';
import '../features/books/application/book_configured_chapter_translation.dart';
import '../features/books/domain/book.dart';
import '../features/books/domain/book_assistant.dart';
import '../features/books/presentation/books_page.dart';
import '../features/books/presentation/book_download_management_page.dart';
import '../features/books/presentation/book_translation_tasks_page.dart';
import '../features/downloads/presentation/downloads_page.dart';
import '../features/library/presentation/history_page.dart';
import '../features/music/presentation/music_library_panel.dart';

final class MediaLibraryHub extends StatelessWidget {
  const MediaLibraryHub({
    super.key,
    required this.services,
    required this.downloads,
  });
  final AppServices services;
  final bool downloads;

  bool get _hasTranslationTasks =>
      services.bookModuleEnabled(BookKind.text) &&
      (BookConfiguredChapterTranslation.available(services.books) ||
          services.books.readingAssistant?.supports(
                BookAssistantPurpose.translation,
              ) ==
              true);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: services.settings,
    builder: (context, _) => _tabs(context),
  );

  Widget _tabs(BuildContext context) {
    final tabs = [
      if (services.moduleEnabled('/') ||
          (!downloads && services.moduleEnabled('/local')))
        (
          '影音',
          downloads
              ? DownloadsPage(services: services)
              : HistoryPage(services: services),
        ),
      if (services.moduleEnabled('/music'))
        (
          '音乐',
          MusicLibraryPanel(
            services: services,
            view: downloads ? 'downloads' : 'history',
          ),
        ),
      for (final kind in BookKind.values.where(services.bookModuleEnabled))
        (
          switch (kind) {
            BookKind.text => '网络小说',
            BookKind.comic => '漫画',
            BookKind.audio => '听书',
          },
          downloads
              ? BookDownloadManagementPage(
                  services: services,
                  inline: true,
                  initialKind: kind,
                )
              : BooksPage(
                  services: services,
                  kind: kind,
                  initialTab: 1,
                  libraryMode: 'history',
                ),
        ),
    ];
    return Column(
      children: [
        if (downloads)
          Wrap(
            spacing: 8,
            children: [
              if (_hasTranslationTasks)
                TextButton.icon(
                  onPressed: () =>
                      Navigator.of(context, rootNavigator: true).push<void>(
                        MaterialPageRoute(
                          builder: (_) =>
                              BookTranslationTasksPage(services: services),
                        ),
                      ),
                  icon: const Icon(Icons.translate),
                  label: const Text('阅读助手任务'),
                ),
              if (services.availableDestination(publicationReadingPath))
                TextButton.icon(
                  onPressed: () {
                    if (services.availableDestination(publicationReadingPath)) {
                      context.go('$publicationReadingPath?tab=tasks');
                    }
                  },
                  icon: const Icon(Icons.menu_book_outlined),
                  label: const Text('出版图书任务'),
                ),
              if (services.availableDestination('/cloud-resources'))
                TextButton.icon(
                  onPressed: () => context.go('/cloud-resources'),
                  icon: const Icon(Icons.cloud_download_outlined),
                  label: const Text('网盘资源下载'),
                ),
            ],
          ),
        Expanded(
          child: tabs.isEmpty
              ? const Center(child: Text('没有可显示的记录'))
              : DefaultTabController(
                  key: ValueKey(tabs.map((tab) => tab.$1).join('/')),
                  length: tabs.length,
                  child: Column(
                    children: [
                      TabBar(
                        isScrollable: tabs.length > 4,
                        tabs: [for (final (name, _) in tabs) Tab(text: name)],
                      ),
                      Expanded(
                        child: TabBarView(
                          children: [for (final (_, view) in tabs) view],
                        ),
                      ),
                    ],
                  ),
                ),
        ),
      ],
    );
  }
}
