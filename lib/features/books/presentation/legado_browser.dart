import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/network/cancellation_token.dart';
import '../data/books_repository.dart';
import '../data/legado/legado_browser.dart';
import '../domain/book.dart';

Future<T> withBookPagePrompt<T>(
  BuildContext context,
  BooksRepository repository,
  String? sourceId,
  Future<T> Function() action,
) {
  if (sourceId == null) return action();
  return withLegadoBrowser(
    sourceId,
    (source, target, refetch, token) => confirmBookPage(
      context,
      repository,
      source,
      target,
      token,
      refetch: refetch,
    ),
    action,
  );
}

Future<bool> confirmBookPage(
  BuildContext context,
  BooksRepository repository,
  BookSource source,
  Uri target,
  CancellationToken token, {
  bool login = false,
  bool refetch = false,
  Future<bool> Function(Uri)? launch,
}) async {
  final lease = repository.downloadGuard.lease();
  bool allowed() =>
      context.mounted &&
      !token.isCancelled &&
      !repository.closing &&
      repository.downloadGuard.lease() == lease &&
      repository.canOpenLegadoPage(source, target, login: login);
  void notice(String message) {
    if (context.mounted && !token.isCancelled) {
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  if (!allowed()) {
    if (login) notice('请确认书源已启用，并检查当前访问限制');
    return false;
  }
  final navigator = Navigator.of(context, rootNavigator: true);
  Future<bool> ask({required bool finished}) async {
    if (!allowed() || ModalRoute.of(context)?.isCurrent == false) return false;
    final route = DialogRoute<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: Text(finished ? '重新读取公开网页？' : '在浏览器中打开书源网页？'),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(source.name),
            const SizedBox(height: 8),
            SelectableText(target.toString(), textDirection: TextDirection.ltr),
            const SizedBox(height: 12),
            Text(
              finished
                  ? '如果已在浏览器完成操作，可以再试一次。应用只能读取公开页面，依赖登录状态的内容可能仍无法获取。'
                  : '这是第三方网站，可能跳转到其他页面。请核对地址，谨慎输入个人信息。浏览器的登录状态不会同步给应用。',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(finished ? '已完成，重新读取' : '打开网页'),
          ),
        ],
      ),
    );
    final detach = token.listen(
      () => scheduleMicrotask(() {
        if (navigator.mounted && route.isActive) navigator.removeRoute(route);
      }),
    );
    try {
      return await navigator.push(route) == true && allowed();
    } finally {
      detach();
    }
  }

  if (!await ask(finished: false) || !allowed()) return false;
  try {
    if (!await (launch?.call(target) ??
        launchUrl(target, mode: LaunchMode.externalApplication))) {
      notice('无法打开网页，请检查系统浏览器');
      return false;
    }
  } on Exception {
    notice('无法打开网页，请检查系统浏览器');
    return false;
  }
  return allowed() && (!refetch || await ask(finished: true));
}
