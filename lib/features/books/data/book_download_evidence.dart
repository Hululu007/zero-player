import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show mapEquals;

import '../domain/book.dart';

// Source objects and their nested rules are immutable. Key by object so a
// replacement with the same source ID is always fingerprinted independently.
final _fingerprints = Expando<String>();

/// Identity and exact configuration of both ends of an offline download.
/// A fingerprint identifies a revision; it does not certify its content.
String bookDownloadSourceFingerprint(BookSource source) =>
    _fingerprints[source] ??= sha256
        .convert(utf8.encode(jsonEncode(source.toJson())))
        .toString();

// Adding a new script capability requires renewed confirmation.
String bookScriptApprovalKey(BookSource source) {
  final fingerprint = bookDownloadSourceFingerprint(source);
  if (source.kind == BookKind.text && source.legado?.adjustsRate == true) {
    return 'source-rate-v1:$fingerprint';
  }
  if (source.hasLegadoWeb && source.legado!.watchesWebAddresses) {
    return 'page-events-v1:$fingerprint';
  }
  if (source.hasLegadoWeb && source.legado!.usesWebJsRules) {
    return 'web-rules-v1:$fingerprint';
  }
  if (source.hasLegadoHelpers && source.legado!.listRequests.isNotEmpty) {
    return 'list-details-v1:$fingerprint';
  }
  if (source.needsSearchReview && source.legado!.readsSearchPost) {
    return 'post-response-v1:$fingerprint';
  }
  if (source.hasLegadoHelpers && source.legado!.usesUrlScripts) {
    return 'url-scripts-v1:$fingerprint';
  }
  if (source.hasLegadoWeb && source.legado!.chapterResourcePattern.isNotEmpty) {
    return 'chapter-resources-v1:$fingerprint';
  }
  if (source.hasLegadoHelpers && source.legado!.usesFonts) {
    return 'font-map-v1:$fingerprint';
  }
  if (source.hasLegadoHelpers && source.legado!.usesZip) {
    return 'zip-index-v1:$fingerprint';
  }
  if (source.hasLegadoHelpers &&
      (source.legado!.sharesExplore || source.legado!.sharesSearchList)) {
    return 'listing-pages-v1:$fingerprint';
  }
  if (source.legado?.fileIndex == true) return 'file-index-v1:$fingerprint';
  if (source.hasLegadoHelpers && source.legado!.headerScript.isNotEmpty) {
    return 'headers-v1:$fingerprint';
  }
  if (source.hasLegadoSupplement) return 'supplement-v1:$fingerprint';
  if (source.hasLegadoHelpers && source.legado!.walksCatalog) {
    return 'catalog-pages-v1:$fingerprint';
  }
  if (source.hasLegadoHelpers && source.legado!.usesBookState) {
    return 'book-data-v1:$fingerprint';
  }
  if (source.hasLegadoHelpers && source.legado!.usesExploreChoices) {
    return 'explore-v1:$fingerprint';
  }
  if (source.hasLegadoHelpers && source.legado!.usesCache) {
    return 'cache-v1:$fingerprint';
  }
  if (source.hasLegadoHelpers && source.legado!.asksBrowser) {
    return 'browser-v1:$fingerprint';
  }
  if (source.hasLegadoWeb && source.legado!.callsWebView) {
    return 'page-call-v1:$fingerprint';
  }
  if (source.hasLegadoDownloads) return 'downloads-v1:$fingerprint';
  if (source.legado?.chapterSite != null) {
    return 'chapter-site-v1:$fingerprint';
  }
  if (source.legado?.separateReading == true) {
    return 'reading-site-v1:$fingerprint';
  }
  if (source.hasLegadoHelpers && source.legado!.readsNavigation) {
    return 'navigation-v1:$fingerprint';
  }
  if (source.hasLegadoHelpers && source.legado!.usesJavaValues) {
    return 'java-values-v1:$fingerprint';
  }
  if (source.hasLegadoHelpers && source.legado!.usesRuleCipher) {
    return 'codec-v1:$fingerprint';
  }
  if (source.hasLegadoHelpers && source.legado!.usesAjaxAll) {
    return 'ajax-all-v1:$fingerprint';
  }
  if (source.hasLegadoHelpers &&
      source.legado!.scriptedSearchPost &&
      source.legado!.readsResponses) {
    return 'helpers-form-v1:$fingerprint';
  }
  if (source.hasLegadoHelpers) return 'helpers-v1:$fingerprint';
  if (source.declaredLegadoSearch != null) return 'search-site-v1:$fingerprint';
  if (source.hasLegadoWeb) return 'web-v1:$fingerprint';
  return source.hasLegadoBatch ? 'batch-v1:$fingerprint' : fingerprint;
}

final class BookDownloadEvidence {
  const BookDownloadEvidence({
    required this.target,
    required this.targetChapter,
    required this.targetFingerprint,
    required this.targetEpoch,
    required this.origin,
    required this.originChapter,
    required this.originFingerprint,
    required this.originEpoch,
  });

  final Book target, origin;
  final BookChapter targetChapter, originChapter;
  final String targetFingerprint, originFingerprint;
  final int targetEpoch, originEpoch;

  BookDownloadEvidence withContentTitle(String title) {
    final part = originChapter.withContentTitle(title);
    if (identical(part, originChapter)) return this;
    final direct =
        identical(target, origin) && identical(targetChapter, originChapter);
    return BookDownloadEvidence(
      target: target,
      targetChapter: direct ? part : targetChapter,
      targetFingerprint: targetFingerprint,
      targetEpoch: targetEpoch,
      origin: origin,
      originChapter: part,
      originFingerprint: originFingerprint,
      originEpoch: originEpoch,
    );
  }

  bool describes(Book book, BookChapter chapter) =>
      target.id == book.id &&
      target.sourceId == book.sourceId &&
      target.kind == book.kind &&
      targetChapter.id == chapter.id;

  Map<String, Object?> toJson() => {
    'version': 1,
    'target': target.toJson(),
    'targetChapter': targetChapter.toJson(),
    'targetFingerprint': targetFingerprint,
    'targetEpoch': targetEpoch,
    'origin': origin.toJson(),
    'originChapter': originChapter.toJson(),
    'originFingerprint': originFingerprint,
    'originEpoch': originEpoch,
  };

  static BookDownloadEvidence fromJson(Object? raw) {
    if (raw is! Map ||
        raw['version'] != 1 ||
        raw['target'] is! Map ||
        raw['targetChapter'] is! Map ||
        raw['origin'] is! Map ||
        raw['originChapter'] is! Map ||
        !_fingerprint(raw['targetFingerprint']) ||
        !_fingerprint(raw['originFingerprint']) ||
        raw['targetEpoch'] is! int ||
        (raw['targetEpoch'] as int) < 1 ||
        raw['originEpoch'] is! int ||
        (raw['originEpoch'] as int) < 1) {
      throw const FormatException('离线内容来源记录损坏');
    }
    try {
      // Restore shared identity only for exact copies. A matching ID alone
      // does not cover the title, request, category or other policy inputs.
      final targetData = raw['target'] as Map;
      final originData = raw['origin'] as Map;
      final chapterData = raw['targetChapter'] as Map;
      final partData = raw['originChapter'] as Map;
      final target = Book.fromJson(targetData);
      final origin = mapEquals(targetData, originData)
          ? target
          : Book.fromJson(originData);
      final targetChapter = BookChapter.fromJson(chapterData);
      final originChapter = mapEquals(chapterData, partData)
          ? targetChapter
          : BookChapter.fromJson(partData);
      if (target.sourceId.isEmpty ||
          origin.sourceId.isEmpty ||
          target.kind != origin.kind ||
          target.uri.host.isEmpty ||
          origin.uri.host.isEmpty ||
          targetChapter.uri.host.isEmpty ||
          originChapter.uri.host.isEmpty) {
        throw const FormatException('离线内容来源记录无效');
      }
      return BookDownloadEvidence(
        target: target,
        targetChapter: targetChapter,
        targetFingerprint: raw['targetFingerprint'] as String,
        targetEpoch: raw['targetEpoch'] as int,
        origin: origin,
        originChapter: originChapter,
        originFingerprint: raw['originFingerprint'] as String,
        originEpoch: raw['originEpoch'] as int,
      );
    } on FormatException {
      rethrow;
    } on Object {
      throw const FormatException('离线内容来源记录损坏');
    }
  }

  static bool _fingerprint(Object? value) =>
      value is String && RegExp(r'^[a-f0-9]{64}$').hasMatch(value);
}
