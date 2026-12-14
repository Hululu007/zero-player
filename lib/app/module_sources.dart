import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'app_services.dart';
import 'media_module_dialog.dart';
import '../features/books/domain/book.dart';
import '../features/books/presentation/book_page_route.dart';
import '../features/books/presentation/book_sources_page.dart';
import '../features/live/presentation/live_subscriptions_dialog.dart';
import '../features/radio/presentation/radio_subscriptions_dialog.dart';
import '../features/music/presentation/lx_sources_dialog.dart';

Future<void> showModuleSources(
  BuildContext context,
  AppServices services,
  String location,
) async {
  var module = location;
  const kinds = {
    '/': '影院',
    '/live': '直播',
    '/radio': '广播',
    '/music': '音乐',
    '/reading': '网络小说',
    '/comics': '网络漫画',
    '/audiobooks': '听书',
  };
  if (!kinds.containsKey(module)) {
    module =
        await showDialog<String>(
          context: context,
          builder: (context) => SimpleDialog(
            title: const Text('选择渠道类型'),
            children: [
              for (final item in kinds.entries)
                if (services.moduleEnabled(item.key))
                  SimpleDialogOption(
                    onPressed: () => Navigator.pop(context, item.key),
                    child: Text(item.value),
                  ),
            ],
          ),
        ) ??
        '';
    if (!context.mounted || module.isEmpty) return;
  }
  if (!services.moduleEnabled(module)) return;
  switch (module) {
    case '/reading':
    case '/audiobooks':
    case '/comics':
      await Navigator.of(context, rootNavigator: true).push(
        BookPageRoute<void>(
          builder: (_) => BookSourcesPage(
            services: services,
            kind: switch (module) {
              '/reading' => BookKind.text,
              '/comics' => BookKind.comic,
              _ => BookKind.audio,
            },
          ),
        ),
      );
    case '/live':
      await showMediaModuleDialog<void>(
        context: context,
        access: services.mediaModuleAccess('/live'),
        builder: (_) => LiveSubscriptionsDialog(services: services),
      );
    case '/radio':
      await showMediaModuleDialog<void>(
        context: context,
        access: services.mediaModuleAccess('/radio'),
        builder: (_) => RadioSubscriptionsDialog(repository: services.radio),
      );
    case '/music':
      await showLxSources(context, services);
    default:
      await context.push('/sources');
  }
}
