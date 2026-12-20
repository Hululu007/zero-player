import 'dart:convert';

import '../../../../core/network/cancellation_token.dart';
import '../../../../core/network/document_client.dart';
import '../../domain/book.dart';
import '../../domain/legado_web_options.dart';
import '../book_request_guard.dart';
import '../book_request_limits.dart';
import 'legado_encoding.dart';
import 'legado_script.dart';
import 'legado_rate.dart';
import 'legado_replay.dart';
import 'legado_web_dom.dart';
import 'legado_web_ready.dart';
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
  Uri? redirect,
  LegadoWebTarget? target,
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
    if (options.addressPattern.isNotEmpty) {
      throw const FormatException('无法从当前网页提取地址');
    }
    return input;
  }
  var script = options.script.isEmpty ? contentScript ?? '' : options.script;
  final pattern = chapterPage
      ? source.legado!.chapterResourcePattern
      : options.addressPattern;
  final navigation = !chapterPage && options.navigation;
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
    address: redirect?.toString() ?? '',
    webTarget: chapterPage ? LegadoWebTarget.chapter : target,
    web: LegadoWebOptions(
      script,
      options.delayMs,
      sourceRegex: navigation ? '' : pattern,
      overrideUrlRegex: navigation ? pattern : '',
    ),
  );
  final resources = LegadoPageResources(
    network,
    source,
    base,
    token,
    allowed: allowed,
    allowResources: allowResources,
    requestGuard: requestGuard,
  );
  final replay = LegadoReplay();
  for (;;) {
    check();
    try {
      final result = await runLegadoJob(
        task.withDocuments(resources.documents),
        token,
        replay: replay,
      );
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
      if (pattern.isNotEmpty) throw const FormatException('网页未返回匹配的地址');
      if (result.content == raw) return input;
      final data = utf8.encode(result.content);
      if (data.length > maxBytes) throw const FormatException('动态页面超过大小限制');
      return Document(base, data, contentType: 'text/html; charset=utf-8');
    } on LegadoNeedsDocument catch (pending) {
      await resources.load(pending);
    }
  }
}

/// A page and all of its field extractions share one bounded set of GETs.
/// These responses never enter the general-purpose script document cache.
final class LegadoPageResources {
  LegadoPageResources(
    this.network,
    this.source,
    this.base,
    this.token, {
    required this.allowed,
    required this.allowResources,
    required this.requestGuard,
  });
  final DocumentClient network;
  final BookSource source;
  final Uri base;
  final CancellationToken token;
  final bool Function(BookSource, Uri) allowed;
  final bool allowResources;
  final BookRequestGuard? requestGuard;
  final documents = <String, String>{};
  int _bytesLeft = 2 * 1024 * 1024;

  void check() {
    token.check();
    if (base.origin != source.endpoint.origin || !allowed(source, base)) {
      throw const RequestCancelled();
    }
  }

  Future<void> load(LegadoNeedsDocument pending) async {
    check();
    if (documents.length >= LegadoPageDom.maxResources ||
        documents.containsKey(pending.address)) {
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
        _bytesLeft <= 0) {
      documents[pending.address] = '';
      return;
    }
    final safe = source.requestTarget(target);
    if (source.legado?.concurrentRate != null) {
      await waitForLegadoRate(network, source, token);
      check();
      if (!allowed(source, safe)) throw const RequestCancelled();
    }
    try {
      final fetched = await BookRequestLimits.of(network).request(
        source,
        token,
        () {
          check();
          if (!allowed(source, safe)) throw const RequestCancelled();
          requestGuard?.call(safe, null);
          return network.get(
            safe,
            retryRateLimit: source.kind != BookKind.text,
            cancellation: token,
            maxBytes: _bytesLeft.clamp(1, 768 * 1024),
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
        },
        retryGet: true,
      );
      check();
      if (fetched.uri != safe || !allowed(source, safe)) {
        throw const RequestCancelled();
      }
      _bytesLeft -= fetched.bytes.length;
      documents[pending.address] = fetched.legadoText;
    } on RemoteFailure catch (error) {
      check();
      if (error.status != 404 && error.status != 410) rethrow;
      documents[pending.address] = '';
    }
  }
}
