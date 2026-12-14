import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../domain/book.dart';
import '../domain/book_text_version.dart';
import 'book_download_evidence.dart';

part 'book_version_prototype_schema.dart';

/// Deliberately separate from the live library. No provider, export or UI wiring.
/// Private books require an encrypted adapter and are rejected before any write.
final class BookVersionPrototype {
  BookVersionPrototype(
    this.db, {
    required this.isPrivate,
    required this.authorize,
    required this.display,
  }) {
    final application = db.select('PRAGMA application_id').single.values.first;
    final tables = db.select(
      "SELECT name FROM sqlite_master WHERE type='table'",
    );
    if (application != _applicationId &&
        (application != 0 || tables.isNotEmpty)) {
      throw StateError('原型必须使用独立数据库');
    }
    if (application == _applicationId &&
        db.select('PRAGMA user_version').single.values.first != 1) {
      throw StateError('不支持的原型数据版本');
    }
    db.execute('PRAGMA foreign_keys=ON');
    _transaction(() {
      for (final sql in _versionSchema) {
        db.execute(sql);
      }
      db.execute('PRAGMA application_id=$_applicationId');
      db.execute('PRAGMA user_version=1');
    });
  }

  final Database db;
  final bool Function(Book) isPrivate;
  final void Function(Book, BookChapter?, BookDownloadEvidence?) authorize;

  /// Applies current policy to the whole chapter, including joined boundaries.
  /// Paragraph correspondence must be preserved; resegmentation needs migration.
  final VersionDisplayText Function(Book, BookChapter, List<String>) display;

  void _guard(
    Book book, [
    BookChapter? chapter,
    BookDownloadEvidence? evidence,
  ]) {
    if (isPrivate(book)) throw StateError('私密书不能进入明文原型');
    authorize(book, chapter, evidence);
  }

  /// The caller supplies paragraph boundaries from source parsing, never layout.
  /// A null paragraph list records a catalog entry whose body is not acquired.
  void freeze(
    String baseId,
    Book book,
    Iterable<VersionSourceChapter> chapters,
  ) {
    _guard(book);
    _transaction(() {
      db.execute('INSERT INTO bases VALUES(?,?,?)', [
        baseId,
        'public:${book.id}',
        jsonEncode(book.toJson()),
      ]);
      var order = 0;
      for (final source in chapters) {
        if (source.paragraphs?.isEmpty == true) {
          throw const FormatException('已保存的章必须有段落');
        }
        _validateSource(book, source);
        _guard(book, source.chapter, source.evidence);
        db.execute('INSERT INTO chapters VALUES(?,?,?,?,?,?)', [
          baseId,
          source.chapter.id,
          order++,
          jsonEncode(source.chapter.toJson()),
          source.evidence == null
              ? null
              : jsonEncode(source.evidence!.toJson()),
          source.paragraphs == null ? 0 : 1,
        ]);
        for (final (index, text) in (source.paragraphs ?? <String>[]).indexed) {
          final id = versionTextDigest('${source.chapter.id}:$index');
          final hash = _block('public:${book.id}', text);
          db.execute('INSERT INTO paragraphs VALUES(?,?,?,?,?)', [
            baseId,
            source.chapter.id,
            id,
            index,
            hash,
          ]);
        }
      }
      if (order == 0) throw const FormatException('底本目录为空');
      _guard(book);
    });
  }

  void fork(
    String branchId,
    String baseId, {
    String? parentBranch,
    String name = '',
    String? forkChapterId,
  }) {
    final base = _base(baseId);
    String? parent;
    if (parentBranch != null) {
      final row = _branch(parentBranch);
      if (row['base'] != baseId) throw StateError('不可跨底本分叉');
      parent = row['head'] as String?;
    }
    if (forkChapterId != null) {
      final source = _source(baseId, forkChapterId);
      _guard(base.book, source.chapter, source.evidence);
    }
    _guard(base.book);
    // Empty forks flatten to the immutable revision, not a copied ancestor map.
    db.execute('INSERT INTO branches VALUES(?,?,?,?,?,?)', [
      branchId,
      baseId,
      parent,
      parent,
      name,
      forkChapterId,
    ]);
  }

  String? head(String branchId) {
    final branch = _branch(branchId);
    _base(branch['base'] as String);
    return branch['head'] as String?;
  }

  VersionChapter read(String branchId, String chapterId) {
    final branch = _branch(branchId);
    final baseId = branch['base'] as String;
    final base = _base(baseId);
    final source = _source(baseId, chapterId);
    _guard(base.book, source.chapter, source.evidence);
    if (source.paragraphs == null) throw StateError('该章底本未保存');
    final rows = _resolved(baseId, branch['head'] as String?, chapterId);
    for (final row in rows) {
      final raw = row['body'];
      if (raw is! String || versionTextDigest(raw) != row['block']) {
        throw const FormatException('正文块摘要不符');
      }
    }
    final visible = _display(base.book, source.chapter, [
      for (final row in rows) row['body'] as String,
    ]);
    _guard(base.book, source.chapter, source.evidence);
    return VersionChapter(
      baseId: baseId,
      chapterId: chapterId,
      revision: branch['head'] as String? ?? 'base:$baseId',
      displayPolicyVersion: visible.policyVersion,
      paragraphs: [
        for (final (i, row) in rows.indexed)
          VersionParagraph(
            row['id'] as String,
            visible.paragraphs[i],
            sourceDigest: row['block'] as String,
          ),
      ],
    );
  }

  /// Adopt exact paragraph replacements against the observed immutable head.
  /// Repeated changes form an audit chain; a fork keeps its original snapshot.
  void adopt(
    String branchId,
    String revisionId, {
    required String? expectedHead,
    required List<VersionParagraphEdit> edits,
  }) {
    if (edits.isEmpty) throw const FormatException('修订为空');
    _transaction(() {
      final branch = _branch(branchId);
      if (branch['head'] != expectedHead) throw StateError('分支已变化，需重新审阅');
      final baseId = branch['base'] as String;
      final base = _base(baseId);
      final seen = <(String, String)>{};
      final changes = <List<Object?>>[];
      final prospective = <String, List<Map<String, Object?>>>{};
      final observed = <String, VersionChapter>{};
      for (final edit in edits) {
        if (!seen.add((edit.chapterId, edit.paragraphId))) {
          throw const FormatException('重复段落修订');
        }
        final source = _source(baseId, edit.chapterId);
        _guard(base.book, source.chapter, source.evidence);
        final visible = observed.putIfAbsent(
          edit.chapterId,
          () => read(branchId, edit.chapterId),
        );
        if (visible.displayVersion != edit.expectedDisplayVersion) {
          throw StateError('显示文本或策略已变化，需重新审阅');
        }
        final rows = prospective.putIfAbsent(
          edit.chapterId,
          () => [
            for (final row in _resolved(baseId, expectedHead, edit.chapterId))
              Map<String, Object?>.from(row),
          ],
        );
        final old = rows.where((p) => p['id'] == edit.paragraphId).single;
        if (versionTextDigest(old['body'] as String) != old['block']) {
          throw const FormatException('正文块摘要不符');
        }
        if (old['block'] != edit.expectedDigest) {
          throw StateError('段落基底摘要已变化');
        }
        if (versionTextDigest(edit.text) == old['block']) continue;
        changes.add([
          revisionId,
          edit.chapterId,
          edit.paragraphId,
          _block(base.domain, edit.text),
          edit.expectedDigest,
        ]);
        old['body'] = edit.text;
      }
      if (changes.isEmpty) throw const FormatException('没有正文变化');
      for (final entry in prospective.entries) {
        final source = _source(baseId, entry.key);
        final checked = _display(base.book, source.chapter, [
          for (final row in entry.value) row['body'] as String,
        ]);
        if (checked.policyVersion !=
            observed[entry.key]!.displayPolicyVersion) {
          throw StateError('采用过程中显示策略已变化');
        }
        _guard(base.book, source.chapter, source.evidence);
      }
      db.execute('INSERT INTO revisions VALUES(?,?,?)', [
        revisionId,
        baseId,
        expectedHead,
      ]);
      for (final change in changes) {
        db.execute('INSERT INTO patches VALUES(?,?,?,?,?)', change);
      }
      _guard(base.book);
      db.execute('UPDATE branches SET head=? WHERE id=? AND head IS ?', [
        revisionId,
        branchId,
        expectedHead,
      ]);
      if (db.updatedRows != 1) throw StateError('分支头提交冲突');
    });
  }

  ({Book book, String domain}) _base(String id) {
    final row = db.select('SELECT * FROM bases WHERE id=?', [id]).single;
    final book = Book.fromJson(jsonDecode(row['book'] as String) as Map);
    if (row['domain'] != 'public:${book.id}') {
      throw const FormatException('底本安全域不符');
    }
    _guard(book);
    return (book: book, domain: row['domain'] as String);
  }

  Row _branch(String id) =>
      db.select('SELECT * FROM branches WHERE id=?', [id]).single;

  VersionSourceChapter _source(String base, String chapter) {
    final row = db.select('SELECT * FROM chapters WHERE base=? AND id=?', [
      base,
      chapter,
    ]).single;
    final source = VersionSourceChapter(
      BookChapter.fromJson(jsonDecode(row['source'] as String) as Map),
      row['available'] == 1 ? const [] : null,
      evidence: row['evidence'] == null
          ? null
          : BookDownloadEvidence.fromJson(
              jsonDecode(row['evidence'] as String),
            ),
    );
    _validateSource(_base(base).book, source);
    return source;
  }

  void _validateSource(Book book, VersionSourceChapter source) {
    if (book.kind != BookKind.text) throw const FormatException('仅支持文字底本');
    if (source.evidence != null) {
      BookDownloadEvidence.fromJson(source.evidence!.toJson());
    }
    if ((book.sourceId != 'local' && source.evidence == null) ||
        (source.evidence != null &&
            !source.evidence!.describes(book, source.chapter))) {
      throw const FormatException('底本缺少匹配的来源证据');
    }
  }

  VersionDisplayText _display(
    Book book,
    BookChapter chapter,
    List<String> raw,
  ) {
    final result = display(book, chapter, List.unmodifiable(raw));
    if (result.paragraphs.length != raw.length ||
        result.policyVersion.isEmpty) {
      throw StateError('显示文本缺少策略版本或改变了段落对应关系');
    }
    return result;
  }

  ResultSet _resolved(String base, String? head, String chapter) => db.select(
    '''
    WITH RECURSIVE chain(id,depth) AS (
      SELECT ?,0 WHERE ? IS NOT NULL
      UNION ALL SELECT r.parent,c.depth+1 FROM revisions r JOIN chain c ON r.id=c.id
      WHERE r.parent IS NOT NULL
    ), overrides AS (
      SELECT p.paragraph,p.block,ROW_NUMBER() OVER (
        PARTITION BY p.paragraph ORDER BY c.depth) AS rank
      FROM patches p JOIN chain c ON p.revision=c.id WHERE p.chapter=?
    )
    SELECT p.id,COALESCE(o.block,p.block) AS block,b.body
    FROM paragraphs p JOIN bases s ON s.id=p.base
    LEFT JOIN overrides o ON o.paragraph=p.id AND o.rank=1
    LEFT JOIN blocks b ON b.domain=s.domain AND b.hash=COALESCE(o.block,p.block)
    WHERE p.base=? AND p.chapter=? ORDER BY p.ordinal
  ''',
    [head, head, chapter, base, chapter],
  );

  String _block(String domain, String text) {
    final hash = versionTextDigest(text);
    db.execute('INSERT OR IGNORE INTO blocks VALUES(?,?,?)', [
      domain,
      hash,
      text,
    ]);
    return hash;
  }

  T _transaction<T>(T Function() action) {
    db.execute('BEGIN IMMEDIATE');
    try {
      final result = action();
      db.execute('COMMIT');
      return result;
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }
}

final class VersionDisplayText {
  VersionDisplayText(List<String> paragraphs, this.policyVersion)
    : paragraphs = List.unmodifiable(paragraphs);
  final List<String> paragraphs;
  final String policyVersion;
}

final class VersionSourceChapter {
  VersionSourceChapter(this.chapter, List<String>? paragraphs, {this.evidence})
    : paragraphs = paragraphs == null ? null : List.unmodifiable(paragraphs);
  final BookChapter chapter;
  final List<String>? paragraphs;
  final BookDownloadEvidence? evidence;
}

final class VersionParagraphEdit {
  const VersionParagraphEdit({
    required this.chapterId,
    required this.paragraphId,
    required this.expectedDigest,
    required this.expectedDisplayVersion,
    required this.text,
  });
  final String chapterId,
      paragraphId,
      expectedDigest,
      expectedDisplayVersion,
      text;
}
