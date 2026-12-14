import 'dart:async';
import 'dart:convert';

import '../../../core/network/cancellation_token.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../data/book_catalog_rebuild.dart';
import '../data/book_download_guard.dart';
import '../data/book_latest_aggregation.dart';
import '../data/book_mixed_content.dart';
import '../data/book_site_check.dart';
import '../data/book_store.dart';
import '../data/book_vault.dart';
import '../data/books_repository.dart';
import '../data/local_book_library.dart';
import '../domain/book.dart';
import '../domain/book_text_version.dart';

part 'book_reading_snapshot_batch.dart';

bool _supportsSnapshotChapter(BookChapter chapter) =>
    !isRebuiltBookChapter(chapter) &&
    !BookLatestAggregation.isAggregated(chapter);

/// Applies the reader-only cleanup after the chapter has passed content rules.
String cleanPreparedReadingText(
  BooksRepository books,
  Book owner,
  Book source,
  BookChapter chapter,
  String prepared,
) {
  final cleaned = books.readingCleanup.apply(owner, prepared);
  return cleaned == prepared
      ? prepared
      : books.chapterPolicy.checkPrepared(source, chapter, cleaned);
}

/// A local display snapshot. Offsets refer to the chapter body before the UI
/// adds a heading or paginates it. A selection is anchored to a source paragraph.
final class BookReadingSnapshot {
  BookReadingSnapshot._(
    this.chapter,
    this.body,
    this.proofFingerprint,
    List<(int, int)> ranges,
  ) : _ranges = List.unmodifiable(ranges);

  /// Anchors the already verified display text of an immutable work edition.
  factory BookReadingSnapshot.pinnedText({
    required String baseId,
    required String chapterId,
    required String edition,
    required String body,
    required String proofFingerprint,
  }) => _fromSource(
    baseId: baseId,
    chapterId: chapterId,
    policy: edition,
    source: body,
    visible: body,
    proof: proofFingerprint,
  );

  static final _paragraphBreak = RegExp(r'\r?\n(?:[\t ]*\r?\n)+');

  static BookReadingSnapshot _fromSource({
    required String baseId,
    required String chapterId,
    required String policy,
    required String source,
    required String visible,
    required String proof,
    String Function(String)? display,
  }) {
    if (visible.trim().isEmpty) throw const FormatException('章节正文为空');
    final paragraphs = <VersionParagraph>[];
    final ranges = <(int, int)>[];
    final assembled = StringBuffer();
    final revision = versionTextDigest(source);
    final transform = source == visible ? null : display;
    void appendParagraph(String raw) {
      final text = transform?.call(raw) ?? raw;
      final start = assembled.length;
      assembled.write(text);
      ranges.add((start, assembled.length));
      paragraphs.add(
        VersionParagraph(
          '$revision:${paragraphs.length}',
          text,
          sourceDigest: versionTextDigest(raw),
        ),
      );
    }

    var cursor = 0;
    for (final match in _paragraphBreak.allMatches(source)) {
      appendParagraph(source.substring(cursor, match.start));
      assembled.write(match.group(0));
      cursor = match.end;
    }
    appendParagraph(source.substring(cursor));
    if (assembled.toString() != visible) {
      throw const FormatException('正文规则改变了段落位置，暂无法创建选区锚点');
    }
    return BookReadingSnapshot._(
      VersionChapter(
        baseId: baseId,
        chapterId: chapterId,
        revision: revision,
        displayPolicyVersion: policy,
        paragraphs: paragraphs,
      ),
      visible,
      proof,
      ranges,
    );
  }

  final VersionChapter chapter;
  final String body;
  final String proofFingerprint;
  final List<(int, int)> _ranges;
  late final _wholeChapter = VersionChapter(
    baseId: chapter.baseId,
    chapterId: chapter.chapterId,
    revision: chapter.revision,
    displayPolicyVersion: chapter.displayPolicyVersion,
    paragraphs: [
      VersionParagraph(chapter.chapterId, body, sourceDigest: chapter.revision),
    ],
  );
  late final _paragraphStarts = {
    for (final (index, paragraph) in chapter.paragraphs.indexed)
      paragraph.id: _ranges[index].$1,
  };

  VersionAnchor anchor(int start, int end) {
    for (final (index, (from, to)) in _ranges.indexed) {
      if (start >= from && end <= to && start < end) {
        return chapter.anchor(
          chapter.paragraphs[index].id,
          start - from,
          end - from,
        );
      }
    }
    throw const FormatException('请选择一个段落内的文字');
  }

  VersionAnchor chapterAnchor(int start, int end) =>
      _wholeChapter.anchor(chapter.chapterId, start, end);

  bool isChapterAnchor(VersionAnchor anchor) =>
      anchor.paragraphId == chapter.chapterId && _wholeChapter.resolves(anchor);

  ({int start, int end}) locate(VersionAnchor anchor) {
    if (isChapterAnchor(anchor)) {
      return (start: anchor.start, end: anchor.end);
    }
    if (!chapter.resolves(anchor)) {
      throw const FormatException('引用的原文显示版本已变化');
    }
    final base = _paragraphStarts[anchor.paragraphId]!;
    return (start: base + anchor.start, end: base + anchor.end);
  }

  Iterable<VersionAnchor> visibleBlocks(
    int maxLength, {
    required int start,
  }) sync* {
    for (final anchor in chapter.blocks(maxLength)) {
      final base = _paragraphStarts[anchor.paragraphId]!;
      final end = base + anchor.end;
      if (end <= start) continue;
      if (base + anchor.start >= start) {
        yield anchor;
      } else {
        final visible = chapter.anchor(
          anchor.paragraphId,
          start - base,
          anchor.end,
        );
        if (visible.quote.trim().isNotEmpty) yield visible;
      }
    }
  }

  VersionAnchor blockNear(
    int offset,
    int maxLength, {
    required int visibleFrom,
  }) {
    VersionAnchor? last;
    for (final block in visibleBlocks(maxLength, start: visibleFrom)) {
      if (offset < _paragraphStarts[block.paragraphId]! + block.end) {
        return block;
      }
      last = block;
    }
    return last ?? (throw const FormatException('当前位置没有可试写的正文'));
  }
}

/// Produces stable display identities for verified downloads and local TXT.
final class BookReadingSnapshotReader {
  const BookReadingSnapshotReader(this.books) : _writing = false;
  const BookReadingSnapshotReader.forChapterWriting(this.books)
    : _writing = true;
  final bool _writing;

  final BooksRepository books;

  Future<BookReadingSnapshot> read(
    Book book,
    BookChapter chapter,
    CancellationToken token, {
    String? expectedDisplayDigest,
  }) =>
      _read(book, chapter, token, expectedDisplayDigest: expectedDisplayDigest);

  /// Private excerpts are available only to the local reader in its current
  /// vault session. Outbound callers use [read] and [select].
  Future<BookReadingSnapshot> readLocal(
    Book book,
    BookChapter chapter,
    CancellationToken token,
  ) => _read(book, chapter, token, local: true);

  Future<BookReadingSnapshot> readLocalVersion(
    Book book,
    BookChapter chapter,
    String fingerprint,
    CancellationToken token,
  ) => _read(book, chapter, token, local: true, fingerprint: fingerprint);

  Future<BookReadingSnapshot> readBranch(
    Book book,
    BookChapter chapter,
    CancellationToken token, {
    String? fingerprint,
  }) => _read(
    book,
    chapter,
    token,
    local: true,
    allowImported: true,
    fingerprint: fingerprint,
  );

  Future<BookReadingSnapshot> _read(
    Book book,
    BookChapter chapter,
    CancellationToken token, {
    String? expectedDisplayDigest,
    bool local = false,
    bool allowImported = false,
    String? fingerprint,
  }) async {
    token.check();
    if (book.kind != BookKind.text ||
        (book.sourceId == 'local' &&
            (!allowImported || !supportsLocalTextBranches(book))) ||
        !_supportsSnapshotChapter(chapter)) {
      throw const FormatException('此章节类型暂不支持创建文本快照');
    }
    final vault = books.store.vault;
    await vault.ensureLoaded();
    token.check();
    final private = vault.isPrivate(book.id);
    if (private && !local) throw const ContentBlocked('私密书籍仅支持本机处理');
    final session = private ? vault.captureSession() : null;
    var revoked = false;
    void revokeDisabled() {
      if (!books.kindAllowed(BookKind.text)) revoked = true;
    }

    void revokePrivate() {
      if (vault.isPrivate(book.id) != private) revoked = true;
      if (session != null) {
        try {
          vault.checkSession(session);
        } on VaultLockedException {
          revoked = true;
        }
      }
    }

    void requireActive() {
      token.check();
      if (revoked || books.closing) throw const RequestCancelled();
      if (session != null) vault.checkSession(session);
      books.requireBook(book, chapter);
    }

    books.moduleChanges.addListener(revokeDisabled);
    books.store.vault.addListener(revokePrivate);
    try {
      await books.ensureSourceRiskLoaded();
      await books.chapterPolicy.load();
      await books.readingCleanup.load();
      requireActive();
      final lease = books.downloadGuard.lease();
      final policy = _displayPolicy(book);
      final snapshot = await books.store.db.transaction(() async {
        if (await books.store.isPrivateBook(book.id) != private) {
          throw const ContentBlocked('书籍的读权已变化');
        }
        if (book.sourceId == 'local') {
          return _readImportedText(
            book,
            chapter,
            policy,
            requireActive,
            fingerprint,
          );
        }
        return _readProven(
          book,
          chapter,
          token,
          lease,
          policy,
          requireActive,
          fingerprint: fingerprint,
        );
      });
      requireActive();
      if (lease != books.downloadGuard.lease() ||
          policy != _displayPolicy(book) ||
          vault.isPrivate(book.id) != private) {
        throw const ContentBlocked('阅读授权或显示规则已变化');
      }
      if (expectedDisplayDigest != null &&
          versionTextDigest(snapshot.body) != expectedDisplayDigest) {
        throw const FormatException('显示正文已变化，请重新打开章节');
      }
      return snapshot;
    } finally {
      books.moduleChanges.removeListener(revokeDisabled);
      books.store.vault.removeListener(revokePrivate);
    }
  }

  Future<Map<String, String>> importedTextFingerprints(
    Book book,
    Iterable<BookChapter> chapters,
    void Function() check,
  ) async {
    await _requireImportedTextBook(book);
    final fingerprints = <String, String>{};
    for (final chapter in chapters) {
      check();
      if (!_isImportedChapter(book, chapter)) continue;
      final body = await books.store.text(book, chapter);
      if (body != null && body.trim().isNotEmpty) {
        fingerprints[chapter.id] = versionTextDigest(body);
      }
    }
    check();
    return fingerprints;
  }

  Future<BookReadingSnapshot> _readImportedText(
    Book book,
    BookChapter chapter,
    String policy,
    void Function() requireActive,
    String? fingerprint,
  ) async {
    final source = await importedTextSource(
      book,
      chapter,
      requireActive,
      fingerprint: fingerprint,
    );
    final proof = versionTextDigest(source);
    return _snapshot(
      book,
      chapter,
      book.uri.path,
      policy,
      source,
      books.chapterPolicy.prepare(book, chapter, source),
      proof,
    );
  }

  Future<String> importedTextSource(
    Book book,
    BookChapter chapter,
    void Function() check, {
    String? fingerprint,
  }) async {
    check();
    await _requireImportedTextBook(book);
    if (!_isImportedChapter(book, chapter)) {
      throw const FormatException('章节不属于此 TXT 原件');
    }
    final source = await books.store.text(book, chapter);
    check();
    books.requireBook(book, chapter);
    if (source == null || source.trim().isEmpty) {
      throw const FormatException('本地 TXT 的章节底本已缺失');
    }
    if (fingerprint != null && fingerprint != versionTextDigest(source)) {
      throw const FormatException('本地 TXT 的章节底本已变化');
    }
    return source;
  }

  Future<void> _requireImportedTextBook(Book book) async {
    if (!supportsLocalTextBranches(book) ||
        await books.localDocumentFormat(book) != 'txt') {
      throw const FormatException('此图书没有可用的本地 TXT 底本');
    }
  }

  bool _isImportedChapter(Book book, BookChapter chapter) =>
      chapter.uri == book.uri.replace(fragment: chapter.uri.fragment) &&
      (int.tryParse(chapter.uri.fragment) ?? -1) >= 0;

  Future<BookReadingSnapshot> _readProven(
    Book book,
    BookChapter chapter,
    CancellationToken token,
    BookDownloadLease lease,
    String policy,
    void Function() requireActive, {
    required String? fingerprint,
  }) async {
    final proof =
        fingerprint ?? await books.store.provenTextFingerprint(book, chapter);
    final proven = proof == null
        ? null
        : await books.store.provenText(book, chapter, fingerprint: proof);
    if (proven == null) {
      throw const FormatException('请先下载具有来源记录的章节');
    }
    await books.downloadGuard.validate(proven.evidence, expected: lease);
    return _snapshotProven(
      book,
      chapter,
      proven,
      proof!,
      policy,
      token,
      requireActive,
    );
  }

  Future<BookReadingSnapshot> _snapshotProven(
    Book book,
    BookChapter chapter,
    ProvenBookText proven,
    String proof,
    String policy,
    CancellationToken token,
    void Function() requireActive,
  ) async {
    requireActive();
    final evidence = proven.evidence;
    // A whole TXT was split against the original catalog. Its recorded
    // origin is the archive, while the verified target is the individual chapter.
    final origin = evidence.originChapter;
    final archive =
        _writing &&
        evidence.describes(book, chapter) &&
        origin.title == chapter.title &&
        origin.uri.hasAuthority &&
        (origin.uri.scheme == "https" || origin.uri.scheme == "http") &&
        origin.uri.scheme == book.uri.scheme &&
        origin.uri.origin == book.uri.origin &&
        origin.uri.path.toLowerCase().endsWith('.txt') &&
        origin.uri.fragment.isEmpty &&
        origin.request.isEmpty;
    if (evidence.origin.id != book.id ||
        (origin.id != chapter.id && !archive) ||
        proven.segments.any((segment) => segment is BookImageSegment)) {
      throw const FormatException('替代来源或图文章节暂不支持创建文本快照');
    }
    final prepared = books.chapterPolicy.prepare(book, chapter, proven.body);
    if (prepared.trimLeft().startsWith('[') &&
        (await books.imageAddressesInText(
          book,
          chapter,
          prepared,
          token,
        )).isNotEmpty) {
      throw const FormatException('图文章节暂不支持创建文本快照');
    }
    requireActive();
    final baseId = versionTextDigest(
      jsonEncode([book.id, evidence.targetFingerprint, evidence.targetEpoch]),
    );
    return _snapshot(
      book,
      chapter,
      baseId,
      policy,
      proven.body,
      prepared,
      proof,
    );
  }

  Future<VersionAnchor> select(
    Book book,
    BookChapter chapter,
    CancellationToken token, {
    required String displayVersion,
    required int start,
    required int end,
  }) => _select(book, chapter, token, displayVersion, start, end, local: false);

  Future<VersionAnchor> selectLocal(
    Book book,
    BookChapter chapter,
    CancellationToken token, {
    required String displayVersion,
    required int start,
    required int end,
    bool wholeChapter = false,
  }) => _select(
    book,
    chapter,
    token,
    displayVersion,
    start,
    end,
    local: true,
    wholeChapter: wholeChapter,
  );

  Future<VersionAnchor> _select(
    Book book,
    BookChapter chapter,
    CancellationToken token,
    String displayVersion,
    int start,
    int end, {
    required bool local,
    bool wholeChapter = false,
  }) async {
    final snapshot = await _read(book, chapter, token, local: local);
    token.check();
    books.requireBook(book, chapter);
    if (_displayPolicy(book) != snapshot.chapter.displayPolicyVersion ||
        (!local && books.store.vault.isPrivate(book.id))) {
      throw const ContentBlocked('阅读授权或显示规则已变化');
    }
    final revision = wholeChapter
        ? snapshot._wholeChapter.displayVersion
        : snapshot.chapter.displayVersion;
    if (revision != displayVersion) {
      throw const FormatException('章节文本版本已变化，请重新选择');
    }
    return wholeChapter
        ? snapshot.chapterAnchor(start, end)
        : snapshot.anchor(start, end);
  }

  String _displayPolicy(Book book) => versionTextDigest(
    jsonEncode([
      bookSitePolicySnapshot(books.policy),
      books.chapterPolicy.displayRevision,
      for (final rule in books.readingCleanup.rules)
        if (rule.enabled && (rule.bookId == null || rule.bookId == book.id))
          rule.toJson(),
    ]),
  );

  BookReadingSnapshot _snapshot(
    Book book,
    BookChapter chapter,
    String baseId,
    String policy,
    String source,
    String prepared,
    String proof,
  ) {
    String display(String body) => cleanPreparedReadingText(
      books,
      book,
      book,
      chapter,
      books.chapterPolicy.prepare(book, chapter, body),
    );

    final visible = cleanPreparedReadingText(
      books,
      book,
      book,
      chapter,
      prepared,
    );
    return BookReadingSnapshot._fromSource(
      baseId: baseId,
      chapterId: chapter.id,
      policy: policy,
      source: source,
      visible: visible,
      proof: proof,
      display: display,
    );
  }
}
