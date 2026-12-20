import '../../../core/network/document_client.dart';

import 'book_chapter_pages.dart';

const _quota = '书源设置的请求间隔过长';
const _forbidden = '书源拒绝访问（HTTP 403）';
const _rateLimited = '书源限制请求频率（HTTP 429）';
const _unmatched = '可用书源中没有可核对的对应章节';
const _temporary = '书源暂时无法响应，可继续下载重试';
const _unknown = '下载失败，请检查来源或网络';

const _missing = '书源找不到本章或部分分页（HTTP 404）';
const _timeout = '书源响应超时，请稍后重试';
const _formatReasons = {
  BookChapterPages.loop,
  BookChapterPages.unclearOrder,
  BookChapterPages.tooMany,
  BookChapterPages.tooLarge,
  BookChapterPages.tooMuchData,
  '来源未返回章节正文',
  'Legado 规则未提取到正文',
  '章节正文为空',
  '章节仅提供图片，文本阅读器无法打开',
  '站方转码失败，未返回章节正文',
};

bool retryableBookThrottle(RemoteFailure failure) {
  final delay = failure.retryAfter;
  return failure.status == 429 &&
      delay != null &&
      delay <= const Duration(seconds: 3);
}

String bookDownloadFailureReason(Object? value, {bool text = false}) =>
    switch (value) {
      RemoteFailure(status: 404) || _missing => _missing,
      RemoteFailure(kind: FailureKind.timeout) || _timeout => _timeout,
      FormatException(:final message) when _formatReasons.contains(message) =>
        message,
      String reason when _formatReasons.contains(reason) => reason,
      RemoteFailure(status: final int code)
          when text && code >= 500 && code <= 599 =>
        _temporary,
      _temporary => _temporary,
      RemoteFailure(status: 403) || _forbidden => _forbidden,
      RemoteFailure(status: 429) || _rateLimited => _rateLimited,
      BookDownloadChapterUnmatched() || _unmatched => _unmatched,
      BookDownloadSourceUnavailable(status: 0) || _quota => _quota,
      BookDownloadSourceUnavailable(:final status) =>
        status == 429 ? _rateLimited : _forbidden,
      _ => _unknown,
    };

final class BookDownloadChapterUnmatched implements Exception {
  const BookDownloadChapterUnmatched();
}

/// A server refusal that applies to the current batch, rather than an
/// individual missing chapter. The same plan can be resumed later.
final class BookDownloadSourceUnavailable implements Exception {
  const BookDownloadSourceUnavailable(this.status, this.retryAfter);

  static BookDownloadSourceUnavailable? fromThrottle(Object failure) =>
      switch (failure) {
        BookDownloadSourceUnavailable(status: 429) => failure,
        RemoteFailure(status: 429) => BookDownloadSourceUnavailable(
          429,
          failure.retryAfter,
        ),
        _ => null,
      };

  final int status;
  final Duration? retryAfter;

  String get message => status == 0
      ? _quota
      : status == 429
      ? _rateLimited
      : '书源连续拒绝访问（HTTP 403）';

  String get pauseMessage {
    final delay = retryAfter;
    return '$message，下载已暂停'
        '${delay != null && delay > Duration.zero ? '，书源要求等待至少 ${(delay.inMilliseconds + 999) ~/ 1000} 秒' : ''}';
  }
}

/// Share failures across the chapter workers so a rejected source is not
/// requested for every remaining chapter. A single 403 may be chapter-specific.
final class BookDownloadSourceHealth {
  final _refusals = <String, int>{};
  final _clock = Stopwatch()..start();
  final _retryAfter = <String, Duration>{};

  // A short Retry-After applies to other workers on the same source too.
  // A response from an already running chapter cannot shorten that delay.
  Duration remainingDelay(String sourceId) {
    final until = _retryAfter[sourceId];
    if (until == null) return Duration.zero;
    final remaining = until - _clock.elapsed;
    if (remaining > Duration.zero) return remaining;
    _retryAfter.remove(sourceId);
    return Duration.zero;
  }

  final _unavailable = <String, BookDownloadSourceUnavailable>{};

  BookDownloadSourceUnavailable? unavailable(String sourceId) =>
      _unavailable[sourceId];

  void succeeded(String sourceId) => _refusals.remove(sourceId);

  BookDownloadSourceUnavailable? failed(String sourceId, Object error) {
    if (_unavailable[sourceId] case final existing?) return existing;
    if (error is BookDownloadSourceUnavailable) {
      return _unavailable[sourceId] = error;
    }
    if (error is! RemoteFailure || error.status != 403 && error.status != 429) {
      _refusals.remove(sourceId);
      return null;
    }
    if (retryableBookThrottle(error)) {
      final delay = error.retryAfter!;
      if (delay > remainingDelay(sourceId)) {
        _retryAfter[sourceId] = _clock.elapsed + delay;
      }
      _refusals.remove(sourceId);
      return null;
    }
    if (error.status == 403 &&
        _refusals.update(sourceId, (count) => count + 1, ifAbsent: () => 1) <
            2) {
      return null;
    }
    return _unavailable[sourceId] = BookDownloadSourceUnavailable(
      error.status!,
      error.retryAfter,
    );
  }
}
