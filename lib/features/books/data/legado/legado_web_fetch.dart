import 'dart:convert';

import '../../../../core/network/cancellation_token.dart';
import '../../../../core/network/document_client.dart';
import '../../domain/book.dart';
import '../../domain/legado_web_options.dart';
import '../book_request_guard.dart';
import 'legado_encoding.dart';
import 'legado_script.dart';
import 'legado_rate.dart';
import 'legado_web_dom.dart';
import 'legado_worker.dart';

/// Render only an already authorized response. Subresources go back through
/// DocumentClient and can never supply headers, cookies, redirects or POSTs.
Future<Document> renderLegadoDocument(
  DocumentClient network,
  BookSource source,
  Document input,
  LegadoWebOptions options,
  CancellationToken token, {
  required int maxBytes,
  required bool allowResources,
  required bool Function(BookSource, Uri) allowed,
  required BookRequestGuard? requestGuard,
  String? contentScript,
  bool chapterPage = false,
}) async {
  final base = input.uri;
  void check() {
    token.check();
    if (!allowed(source, base)) throw const RequestCancelled();
  }

  check();
  if (base.origin != source.endpoint.origin ||
      !source.hasLegadoWeb ||
      input.bytes.length > 2 * 1024 * 1024 ||
      input.contentType?.startsWith('image/') == true) {
    return input;
  }
  var script = options.script.isEmpty ? contentScript ?? '' : options.script;
  final pattern = chapterPage ? source.legado!.chapterResourcePattern : '';
  final raw = input.legadoText;
  if (pattern.isEmpty &&
      script.isEmpty &&
      !RegExp(r'<script\b|\bonload\s*=', caseSensitive: false).hasMatch(raw)) {
    return input;
  }
  if (script.startsWith('<js>') && script.endsWith('</js>')) {
    script = script.substring(4, script.length - 5);
  } else if (script.startsWith('@js:')) {
    script = script.substring(4);
  }
  final task = LegadoJob(
    source,
    base,
    LegadoOperation.renderPage,
    input: raw,
    // Cache-busting query parameters must agree when pending resources
    // cause the same HTML and scripts to run again in a new isolate.
    renderEpochMs: DateTime.now().millisecondsSinceEpoch,
    web: LegadoWebOptions(script, options.delayMs, sourceRegex: pattern),
  );
  final resources = <String, String>{};
  var bytesLeft = 2 * 1024 * 1024;
  for (;;) {
    check();
    try {
      final result = await runLegadoJob(task.withDocuments(resources), token);
      check();
      if (result.links.isNotEmpty) {
        final target = legadoUserPage(
          source.endpoint,
          base,
          result.links.single,
        );
        if (pattern.isEmpty ||
            !allowResources ||
            target == null ||
            !allowed(source, target)) {
          throw const FormatException('章节资源地址未获确认');
        }
        requestGuard?.call(target, null);
        check();
        return Document(
          base,
          utf8.encode(target.toString()),
          contentType: 'text/plain; charset=utf-8',
        );
      }
      if (result.content == raw) return input;
      final data = utf8.encode(result.content);
      if (data.length > maxBytes) throw const FormatException('动态页面超过大小限制');
      return Document(base, data, contentType: 'text/html; charset=utf-8');
    } on LegadoNeedsDocument catch (pending) {
      check();
      if (resources.length >= LegadoPageDom.maxResources ||
          resources.containsKey(pending.address)) {
        throw const FormatException('动态页面请求超过限制');
      }
      final target = Uri.tryParse(pending.address);
      // A denied resource is absent, like a failed script in the browser.
      if (!allowResources ||
          target == null ||
          target.scheme != 'https' ||
          !target.hasAuthority ||
          target.userInfo.isNotEmpty ||
          target.origin != base.origin ||
          !allowed(source, target) ||
          bytesLeft <= 0) {
        resources[pending.address] = '';
        continue;
      }
      final safe = source.requestTarget(target);
      if (source.legado?.concurrentRate != null) {
        await waitForLegadoRate(network, source, token);
        check();
        if (!allowed(source, safe)) throw const RequestCancelled();
      }
      requestGuard?.call(safe, null);
      try {
        final fetched = await network.get(
          safe,
          cancellation: token,
          maxBytes: bytesLeft.clamp(1, 768 * 1024),
          networkTimeout: const Duration(seconds: 8),
          validateTarget: (next) {
            check();
            if (next != safe || !allowed(source, next)) {
              throw const RequestCancelled();
            }
            requestGuard?.call(next, null);
          },
          mapRedirect: (_) => throw const FormatException('动态页面的附加请求不允许跳转'),
        );
        check();
        if (fetched.uri != safe || !allowed(source, safe)) {
          throw const RequestCancelled();
        }
        bytesLeft -= fetched.bytes.length;
        resources[pending.address] = fetched.legadoText;
      } on RemoteFailure catch (error) {
        check();
        if (error.status != 404 && error.status != 410) rethrow;
        resources[pending.address] = '';
      }
    }
  }
}
