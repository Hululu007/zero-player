import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../../../core/network/cancellation_token.dart';
import '../../../core/network/header_policy.dart';
import '../../../core/network/media_http_client.dart';
import '../../../core/network/request_scheduler.dart';
import '../../../core/network/request_trace.dart';
import '../../../core/persistence/metadata_domain.dart';
import '../../supervision/application/external_sharing_policy.dart';
import '../data/book_assistant_usage_store.dart';
import '../data/books_repository.dart';
import '../domain/book.dart';
import '../domain/book_assistant.dart';
import '../domain/book_text_version.dart';
import 'book_my_memory_request.dart';

typedef BookMyMemoryPlan = ({
  ExternalSharingDecision permission,
  (int, int) revision,
  BookAssistantUsage usage,
});

/// Keeps the reviewed selection, authorization and quota tied to one lookup.
final class BookMyMemoryTranslation {
  BookMyMemoryTranslation({
    required this.books,
    required this.book,
    required this.selection,
    required this.policy,
    required this.accessChanges,
    required this.current,
    required this.validateSource,
    this.createClient,
  });

  static const _providerId = 'mymemory-short-selection';
  static const _quotaMessage = 'MyMemory 今日选区翻译额度已用完';
  static const _responseLimit = 256 * 1024;
  static final _target = ExternalSharingTarget(
    endpoint: BookMyMemoryRequest.destination,
    serviceId: _providerId,
    purpose: ExternalSharingPurpose.translation,
  );

  final BooksRepository books;
  final Book book;
  final VersionAnchor selection;
  final ExternalSharingPolicy policy;
  final Listenable accessChanges;
  final bool Function() current;
  final Future<VersionAnchor> Function(CancellationToken) validateSource;
  final MediaHttpClient Function()? createClient;

  late final _accounting = BookAssistantUsageStore(
    books.store,
    _providerId,
    const BookAssistantBudget(
      requests: BookMyMemoryRequest.anonymousDailyCharacters,
      characters: BookMyMemoryRequest.anonymousDailyCharacters,
    ),
  );

  ExternalSharingDecision get _decision => policy.evaluate(
    _target,
    readable: current() && books.policy.textAllowed(selection.quote),
    privateBook: books.store.vault.isPrivate(book.id),
    vaultUnlocked: books.store.vault.unlocked,
  );

  Future<BookMyMemoryPlan> inspect(CancellationToken token) async {
    await books.store.vault.ensureLoaded();
    await policy.load();
    final usage = await _accounting.usage();
    token.check();
    return (permission: _decision, revision: policy.revision, usage: usage);
  }

  Future<void> confirm(
    BookMyMemoryPlan plan,
    CancellationToken token, {
    required bool supervised,
  }) async {
    final decision = supervised
        ? ExternalSharingDecision.supervisionApprovalRequired
        : ExternalSharingDecision.consentRequired;
    void check() => _check(plan, decision, token);
    Future<void> validate() => _validate(token, check);

    check();
    if (supervised) {
      await policy.setSupervisedApproval(
        _target,
        true,
        validateCurrent: validate,
        checkCurrent: check,
      );
    } else {
      await policy.setConsent(
        _target,
        true,
        validateCurrent: validate,
        checkCurrent: check,
      );
    }
  }

  Future<String> translate(
    BookMyMemoryRequest request,
    BookMyMemoryPlan plan,
    CancellationToken caller,
  ) async {
    if (request.text != selection.quote) {
      throw const FormatException('选区已变化，请重新核对正文');
    }
    final token = CancellationToken();
    void check() => _check(plan, ExternalSharingDecision.allowed, token);
    void invalidate() {
      if (policy.revision != plan.revision ||
          _decision != ExternalSharingDecision.allowed) {
        token.cancel();
      }
    }

    final client = createClient?.call() ?? MediaHttpClient();
    final unlink = caller.listen(token.cancel);
    final timeout = Timer(const Duration(seconds: 30), token.cancel);
    policy.addListener(invalidate);
    accessChanges.addListener(invalidate);
    try {
      await _validate(token, check);
      final usage = await _accounting.usage();
      check();
      if (usage.requests >= usage.budget.requests ||
          usage.characters + request.characters > usage.budget.characters) {
        throw const FormatException(_quotaMessage);
      }
      final text = await withoutRequestTrace(() async {
        final payload = await client.open(
          request.requestUri,
          policy: HeaderPolicy({
            BookMyMemoryRequest.destination: {
              HttpHeaders.acceptHeader: 'application/json',
            },
          }),
          cancellation: token,
          priority: currentRequestPriority,
          followRedirects: false,
          beforeSend: () => _reserve(request, token, check),
        );
        final code = payload.response.statusCode;
        if (code != HttpStatus.ok) {
          await payload.body.take(0).drain<void>();
          throw FormatException(
            code == HttpStatus.tooManyRequests
                ? 'MyMemory 已限流或达到额度，请稍后重试'
                : 'MyMemory 暂时无法翻译此选区',
          );
        }
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in payload.body) {
          check();
          if (bytes.length + chunk.length > _responseLimit) {
            throw const FormatException('MyMemory 回复超过大小限制');
          }
          bytes.add(chunk);
        }
        String response;
        try {
          response = utf8.decode(bytes.takeBytes());
        } on FormatException {
          throw const FormatException('MyMemory 未返回可用的 UTF-8 译文');
        }
        return request.readReply(response);
      });
      await _validate(token, check);
      if (!books.policy.textAllowed(text)) {
        throw const FormatException('此译文受当前内容规则限制');
      }
      return text;
    } on RequestCancelled {
      caller.check();
      throw const FormatException('翻译已取消，请重新核对选区和授权');
    } on FormatException {
      rethrow;
    } on Exception {
      throw const FormatException('暂时无法完成 MyMemory HTTPS 请求');
    } finally {
      accessChanges.removeListener(invalidate);
      policy.removeListener(invalidate);
      timeout.cancel();
      unlink();
      client.close();
    }
  }

  void _check(
    BookMyMemoryPlan plan,
    ExternalSharingDecision decision,
    CancellationToken token,
  ) {
    token.check();
    if (plan.permission != decision ||
        plan.revision != policy.revision ||
        _decision != decision) {
      throw const FormatException('阅读权限或外发授权已变化，请重新核对');
    }
  }

  Future<void> _validate(CancellationToken token, void Function() check) async {
    check();
    final verified = await validateSource(token);
    final range = selection.rangeOf(verified);
    if (range.start != 0 || range.end != selection.quote.length) {
      throw const FormatException('选区已变化，请重新核对正文');
    }
    check();
  }

  Future<void> _reserve(
    BookMyMemoryRequest request,
    CancellationToken token,
    void Function() check,
  ) async {
    await _validate(token, check);
    await books.store.db.atomic(
      () async {
        check();
        await _accounting.reserve(
          request.characters,
          limitMessage: _quotaMessage,
        );
        books.store.db.beforeCommit(check);
      },
      tables: {'app_meta'},
      metadataDomains: {MetadataDomain.books},
    );
    check();
  }
}
