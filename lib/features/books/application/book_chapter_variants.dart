import 'dart:convert';
import 'dart:math';

import '../../../core/network/cancellation_token.dart';
import '../../../core/persistence/app_database.dart' show isSqliteDiskFull;
import '../../../core/persistence/metadata_domain.dart';
import '../../../core/platform/protected_book_export.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../data/book_store.dart'
    show BookStoreArchiveReading, BookStoreWorkHistory;
import '../data/book_work_archive_file.dart';
import '../data/book_work_archive_translations.dart';
import '../data/books_repository.dart';
import '../data/local_book_library.dart';
import '../data/local_book_work_file.dart';
import '../domain/book.dart';
import '../domain/book_story_candidate.dart';
import '../domain/book_story_entry.dart';
import '../domain/book_text_version.dart';
import '../domain/book_work_archive.dart';
import '../domain/book_work_stage_checkpoint.dart';
import '../domain/book_work_stage_draft.dart';
import 'book_reading_snapshot.dart';

part 'book_chapter_story.dart';
part 'book_work_adoption.dart';
part 'book_work_adoption_facts.dart';
part 'book_work_archive_export.dart';
part 'book_work_branches.dart';
part 'book_work_catalog.dart';
part 'book_work_management.dart';
part 'book_work_merge.dart';
part 'book_work_stage_adoption.dart';
part 'book_work_stage_fact_records.dart';
part 'book_work_story.dart';
part 'book_work_writing_outlines.dart';
part 'book_work_story_edit.dart';
part 'book_work_text_patch.dart';

typedef BookChapterBranch = ({
  String name,
  String id,
  int start,
  int end,
  List<String> revisions,
  bool historical,
});
typedef BookChapterRevision = ({
  String original,
  String modified,
  String sourceDigest,
  String proofFingerprint,
  String? stageSummary,
});

/// A branch shares a frozen chapter and keeps immutable revisions of one
/// selected range. Revision bodies are shared by digest within this book.
final class BookChapterVariants {
  const BookChapterVariants(
    this.books,
    this.book,
    this.chapter, {
    this.stillAllowed,
    this.readingProof,
  });
  final BooksRepository books;
  final Book book;
  final BookChapter chapter;
  final bool Function()? stillAllowed;

  /// A verified original opened after the latest edition was created.
  /// Only used to fill a missing base when an edit is actually committed.
  final BookWorkReadingProof? readingProof;
  static const maxReplacementLength = 12000;
  String get _prefix => _chapterVariantPrefix(chapter.id);
  String _chapterVariantPrefix(String chapterId) =>
      'books_variants:${book.id}:$chapterId';
  String get _index => '$_prefix:index';
  String _textKey(String digest) => 'books_variants:${book.id}:text:$digest';

  Future<List<BookChapterBranch>> branches(
    CancellationToken token, {
    bool includeEarlier = false,
  }) => _operate(token, (snapshot, require) async {
    final records = await _records();
    final current = snapshot.chapter.displayVersion;
    final approved = {current};
    if (includeEarlier) {
      final candidates = {
        for (final row in records.values)
          if (row['base'] case final String base when base != current) base,
      };
      for (final base in candidates) {
        require();
        try {
          final record = await books.store.readBookValue(
            book,
            '$_prefix:base:$base',
          );
          await _readFrozenBase(base, record, token);
          approved.add(base);
        } on FormatException {
          // The historical chapter can lack evidence or fail current rules.
        }
      }
    }
    require();
    return _branches(records, current, approved);
  });

  Future<BookChapterBranch> adopt({
    required VersionAnchor anchor,
    required int start,
    required int end,
    required String name,
    required String text,
    required CancellationToken token,
    String? branchId,
    String? expectedHead,
  }) => _operate(token, (snapshot, require) async {
    final label = name.trim();
    final replacement = text;
    _checkVariantAdoption(
      snapshot,
      anchor,
      (start: start, end: end),
      label,
      replacement,
    );
    final wholeChapter = snapshot.isChapterAnchor(anchor);
    final store = books.store;
    final records = await _records();
    final base = snapshot.chapter.displayVersion;
    final id =
        branchId ??
        versionTextDigest(
          jsonEncode([
            base,
            label,
            start,
            end,
            if (wholeChapter) 'wholeChapter',
          ]),
        );
    final old = records[id];
    final history = _revisionIds(old);
    if (old == null && branchId != null ||
        old != null &&
            (history.lastOrNull != expectedHead ||
                old['base'] != base ||
                old['start'] != start ||
                old['end'] != end ||
                (old['wholeChapter'] == true) != wholeChapter)) {
      throw const FormatException('分支已变化，请重新打开后再采用');
    }
    if (history.length >= 100 || old == null && records.length >= 200) {
      throw const FormatException('本章版本记录已达到数量上限');
    }
    final digest = replacement == anchor.quote
        ? null
        : versionTextDigest(replacement);
    final revision = versionTextDigest(
      jsonEncode([id, expectedHead, base, start, end, digest]),
    );
    final baseKey = '$_prefix:base:$base';
    final frozen = await store.readBookValue(book, baseKey);
    if (frozen != null && !_baseMatches(frozen, snapshot)) {
      throw const FormatException('底本记录损坏');
    }
    require();
    store.db.beforeCommit(() {
      require();
      if (!books.policy.textAllowed(label)) throw const ContentBlocked();
    });
    if (frozen == null ||
        frozen is String ||
        frozen is Map && frozen['proofFingerprint'] == null) {
      await store.writeBookValue(book, baseKey, {
        'sourceDigest': snapshot.chapter.revision,
        'displayDigest': versionTextDigest(snapshot.body),
        'proofFingerprint': snapshot.proofFingerprint,
      });
    }
    if (digest != null) await _storeVariantText(digest, replacement);
    await store.writeBookValue(book, '$_prefix:edit:$revision', {
      'digest': digest,
    });
    final revisions = [...history, revision];
    records[id] = {
      'name': label,
      'base': base,
      'start': start,
      'end': end,
      if (wholeChapter) 'wholeChapter': true,
      'revisions': revisions,
    };
    await store.writeBookValue(book, _index, records);
    return (
      name: label,
      id: id,
      start: start,
      end: end,
      revisions: List<String>.unmodifiable(revisions),
      historical: false,
    );
  });

  void _checkVariantAdoption(
    BookReadingSnapshot snapshot,
    VersionAnchor anchor,
    ({int start, int end}) range,
    String label,
    String replacement,
  ) {
    final selected = snapshot.locate(anchor);
    if (selected.start != range.start || selected.end != range.end) {
      throw const FormatException('选区已变化，请重新选择');
    }
    if (label.isEmpty ||
        label.length > 80 ||
        replacement.trim().isEmpty ||
        replacement.length > maxReplacementLength) {
      throw const FormatException('请输入分支名称及有效试写内容');
    }
    if (!books.policy.textAllowed(label)) throw const ContentBlocked();
    _checkBookText(
      snapshot.body.replaceRange(range.start, range.end, replacement),
    );
  }

  Future<BookChapterRevision> read({
    required String branchId,
    required String revision,
    required CancellationToken token,
    bool requireStageSummaryAccess = false,
  }) => _withBranchAccess(
    token,
    (require) => _readRevision(
      require,
      branchId,
      revision,
      token,
      requireStageSummaryAccess: requireStageSummaryAccess,
    ),
    readOnly: true,
  );

  Future<BookChapterRevision> _readRevision(
    void Function() require,
    String branchId,
    String revision,
    CancellationToken token, {
    BookReadingSnapshot? current,
    bool requireStageSummaryAccess = false,
  }) async {
    final edit = await books.store.readBookValue(
      book,
      '$_prefix:edit:$revision',
    );
    final result = await switch (edit) {
      Map row when row.containsKey('workPatch') => _readWorkTextPatch(
        branchId,
        revision,
        row,
        token,
        require,
      ),
      Map row when row.containsKey('workBase') => _readWorkBase(
        branchId,
        revision,
        row,
        token,
      ),
      _ => _readSingleRangeRevision(branchId, revision, edit, token, current),
    };
    require();
    _checkBookText(result.modified);
    if (result.stageSummary case final summary?) {
      try {
        if (!books.policy.textAllowed(summary)) {
          throw const ContentBlocked('采用稿摘要受内容规则限制');
        }
        _checkBookText(summary);
      } on ContentBlocked {
        if (requireStageSummaryAccess) rethrow;
        return (
          original: result.original,
          modified: result.modified,
          sourceDigest: result.sourceDigest,
          proofFingerprint: result.proofFingerprint,
          stageSummary: null,
        );
      }
    }
    return result;
  }

  Future<BookChapterRevision> _readSingleRangeRevision(
    String branchId,
    String revision,
    Object? edit,
    CancellationToken token,
    BookReadingSnapshot? current,
  ) async {
    final row = await _requireRevisionRecord(branchId, revision);
    final base = row['base'];
    if (base is! String) throw const FormatException('分支底本记录损坏');
    final store = books.store;
    final frozen = await store.readBookValue(book, '$_prefix:base:$base');
    final snapshot = await _snapshotForBase(base, frozen, current, token);
    if (snapshot.chapter.displayVersion != base ||
        !_baseMatches(frozen, snapshot) ||
        edit is! Map ||
        !edit.containsKey('digest')) {
      throw const FormatException('分支底本或修订记录损坏');
    }
    final original = snapshot.body;
    final digest = edit['digest'];
    if (digest != null && digest is! String ||
        row['start'] is! int ||
        row['end'] is! int ||
        row.containsKey('wholeChapter') && row['wholeChapter'] != true) {
      throw const FormatException('分支正文记录损坏');
    }
    final start = row['start'] as int;
    final end = row['end'] as int;
    final selected = row['wholeChapter'] == true
        ? snapshot.chapterAnchor(start, end)
        : snapshot.anchor(start, end);
    final patch = digest == null
        ? selected.quote
        : await _readVariantText(digest as String);
    return (
      original: original,
      modified: original.replaceRange(start, end, patch),
      sourceDigest: snapshot.chapter.revision,
      proofFingerprint: snapshot.proofFingerprint,
      stageSummary: null,
    );
  }

  Future<BookReadingSnapshot> _snapshotForBase(
    String base,
    Object? frozen,
    BookReadingSnapshot? current,
    CancellationToken token,
  ) async {
    if (current != null && current.chapter.displayVersion == base) {
      return current;
    }
    if (current == null &&
        (frozen is String ||
            frozen is Map && frozen['proofFingerprint'] == null)) {
      return BookReadingSnapshotReader(books).readBranch(book, chapter, token);
    }
    return _readFrozenBase(base, frozen, token);
  }

  Future<void> _storeVariantText(String digest, String text) async {
    final key = _textKey(digest);
    final existing = await books.store.readBookValue(book, key);
    if (existing == null) {
      await books.store.writeBookValue(book, key, text);
    } else if (existing != text) {
      throw const FormatException('分支正文块损坏');
    }
  }

  Future<String> _readVariantText(String digest) async {
    final text = await books.store.readBookValue(book, _textKey(digest));
    if (text is! String || versionTextDigest(text) != digest) {
      throw const FormatException('分支正文块损坏');
    }
    return text;
  }

  Future<BookReadingSnapshot> _readFrozenBase(
    String expected,
    Object? record,
    CancellationToken token,
  ) async {
    if (record case {'proofFingerprint': final String proof}) {
      final snapshot = await BookReadingSnapshotReader(
        books,
      ).readBranch(book, chapter, token, fingerprint: proof);
      if (snapshot.chapter.displayVersion == expected &&
          _baseMatches(record, snapshot)) {
        return snapshot;
      }
    }
    throw const FormatException('原分支的显示底本已变化或缺少可核对的下载记录');
  }

  bool _baseMatches(Object? value, BookReadingSnapshot snapshot) =>
      switch (value) {
        String oldBody => oldBody == snapshot.body,
        {
          'sourceDigest': final String source,
          'displayDigest': final String display,
        } =>
          source == snapshot.chapter.revision &&
              display == versionTextDigest(snapshot.body),
        _ => false,
      };

  Future<T> _operate<T>(
    CancellationToken token,
    Future<T> Function(BookReadingSnapshot, void Function()) run, {
    bool readOnly = false,
  }) => _withBranchAccess(token, (require) async {
    final snapshot = await BookReadingSnapshotReader(
      books,
    ).readBranch(book, chapter, token);
    require();
    return run(snapshot, require);
  }, readOnly: readOnly);

  Future<T> _withBranchAccess<T>(
    CancellationToken token,
    Future<T> Function(void Function()) run, {
    bool readOnly = false,
  }) async {
    final store = books.store;
    final vault = store.vault;
    await vault.ensureLoaded();
    await books.ensureSourceRiskLoaded();
    await books.chapterPolicy.load();
    await books.readingCleanup.load();
    final private = vault.isPrivate(book.id);
    final session = private ? vault.captureSession() : null;
    final lease = books.downloadGuard.lease();
    final chapterPolicy = books.chapterPolicy.displayRevision;
    final cleanup = books.readingCleanup.revision;
    void require() {
      token.check();
      if (stillAllowed?.call() == false) throw const RequestCancelled();
      if (private != vault.isPrivate(book.id) ||
          lease != books.downloadGuard.lease() ||
          chapterPolicy != books.chapterPolicy.displayRevision ||
          cleanup != books.readingCleanup.revision) {
        throw const ContentBlocked('阅读权限或显示规则已变化');
      }
      if (session != null) vault.checkSession(session);
      books.requireBook(book, chapter);
    }

    final result = await store.db.atomic(
      () async {
        require();
        return run(require);
      },
      tables: readOnly ? const {} : {'app_meta'},
      metadataDomains: {MetadataDomain.books},
    );
    require();
    return result;
  }

  void _checkBookText(String text) {
    books.chapterPolicy.checkPrepared(book, chapter, text);
  }

  Future<Map> _requireBranch(
    BookReadingSnapshot snapshot,
    String branchId,
    String revision, {
    bool editing = false,
  }) async {
    final row = await _requireRevisionRecord(
      branchId,
      revision,
      editing: editing,
    );
    if (row['base'] != snapshot.chapter.displayVersion) {
      throw const FormatException('该分支与当前可读底本或修订不匹配');
    }
    return row;
  }

  Future<Map> _requireRevisionRecord(
    String branchId,
    String revision, {
    bool editing = false,
  }) async {
    final row = (await _records())[branchId];
    final history = _revisionIds(row);
    if (row == null ||
        !(editing
            ? history.lastOrNull == revision
            : history.contains(revision))) {
      throw const FormatException('该分支与当前可读底本或修订不匹配');
    }
    final name = row['name'];
    if (name is! String || !books.policy.textAllowed(name)) {
      throw const ContentBlocked();
    }
    return row;
  }

  Future<Map<String, Map>> _records() async {
    final value = await books.store.readBookValue(book, _index);
    if (value == null) return {};
    if (value is! Map ||
        value.length > 200 ||
        value.entries.any(
          (entry) => entry.key is! String || entry.value is! Map,
        )) {
      throw const FormatException('分支目录损坏');
    }
    return Map<String, Map>.from(value);
  }

  static List<String> _revisionIds(Map? row) {
    if (row == null) return const [];
    final raw = row['revisions'];
    if (raw is! List ||
        raw.length > 100 ||
        raw.isEmpty ||
        raw.any((id) => id is! String)) {
      throw const FormatException('版本历史损坏');
    }
    return raw.cast<String>();
  }

  List<BookChapterBranch> _branches(
    Map<String, Map> records,
    String current,
    Set<String> approved,
  ) => [
    for (final entry in records.entries)
      if (entry.value case {
        'name': final String name,
        'base': final String base,
        'start': final int start,
        'end': final int end,
      } when approved.contains(base) && books.policy.textAllowed(name))
        (
          name: name,
          id: entry.key,
          start: start,
          end: end,
          revisions: List.unmodifiable(_revisionIds(entry.value)),
          historical: base != current,
        ),
  ];
}
