import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:zero_player/features/books/data/book_download_evidence.dart';
import 'package:zero_player/features/books/data/book_version_prototype.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_text_version.dart';

final _book = Book(
  'local',
  BookKind.text,
  '合成底本',
  '测试',
  Uri.parse('book:synthetic-one'),
);
final _chapter = BookChapter('第一章', Uri.parse('book:synthetic-one#first'));
final _otherChapter = BookChapter('第二章', Uri.parse('book:synthetic-one#last'));

final class _Fixture {
  _Fixture([Database? database]) : db = database ?? sqlite3.openInMemory() {
    versions = BookVersionPrototype(
      db,
      isPrivate: (_) => private,
      authorize: (book, chapter, evidence) {
        guards++;
        if (denied || guards == denyAtGuard) throw StateError('授权已撤销');
        if (evidence != null) observedEvidence.add(evidence);
      },
      display: (book, chapter, paragraphs) {
        final result = transform?.call(paragraphs) ?? paragraphs;
        return VersionDisplayText(result, policyVersion);
      },
    );
  }

  final Database db;
  late final BookVersionPrototype versions;
  bool private = false, denied = false;
  int guards = 0;
  int? denyAtGuard;
  String policyVersion = 'policy-v1';
  List<String> Function(List<String>)? transform;
  final observedEvidence = <BookDownloadEvidence>[];

  void freeze({String base = 'base', List<String>? paragraphs}) {
    versions.freeze(base, _book, [
      VersionSourceChapter(_chapter, paragraphs ?? ['原始第一段', '原始第二段']),
    ]);
  }

  void initialize({List<String>? paragraphs}) {
    freeze(paragraphs: paragraphs);
    versions.fork('root', 'base');
  }

  VersionChapter read([String branch = 'root']) =>
      versions.read(branch, _chapter.id);

  int count(String table) =>
      db.select('SELECT COUNT(*) AS n FROM $table').single['n'] as int;
}

VersionParagraphEdit _edit(
  VersionChapter chapter,
  String text, {
  int paragraph = 0,
  String? digest,
}) => VersionParagraphEdit(
  chapterId: chapter.chapterId,
  paragraphId: chapter.paragraphs[paragraph].id,
  expectedDigest: digest ?? chapter.paragraphs[paragraph].sourceDigest!,
  expectedDisplayVersion: chapter.displayVersion,
  text: text,
);

List<String> _body(VersionChapter chapter) =>
    chapter.paragraphs.map((p) => p.text).toList();

BookDownloadEvidence _evidence(Book book, BookChapter chapter) =>
    BookDownloadEvidence(
      target: book,
      targetChapter: chapter,
      targetFingerprint: versionTextDigest('target source revision'),
      targetEpoch: 1,
      origin: book,
      originChapter: chapter,
      originFingerprint: versionTextDigest('origin source revision'),
      originEpoch: 2,
    );

late _Fixture _fixture;

void main() {
  setUp(() => _fixture = _Fixture());
  tearDown(() => _fixture.db.close());
  _registerDatabaseTests();
  _registerSnapshotAndIdentityTests();
  _registerAccessAndAcquisitionTests();
  _registerDisplayContractTests();
  _registerWholeChapterPolicyTests();
  _registerAtomicityTests();
  _registerIntegrityAndAnchorTests();
  _registerLayoutAndPersistenceTests();
}

void _registerDatabaseTests() {
  test('refuses a live or unknown database without changing its tables', () {
    final db = sqlite3.openInMemory();
    addTearDown(db.close);
    db.execute('CREATE TABLE app_meta(key TEXT PRIMARY KEY,value TEXT)');
    db.execute("INSERT INTO app_meta VALUES('user','retained')");
    expect(() => _Fixture(db), throwsStateError);
    expect(db.select('SELECT value FROM app_meta').single['value'], 'retained');
    expect(
      db.select("SELECT name FROM sqlite_master WHERE name='bases'"),
      isEmpty,
    );
  });

  test(
    '100 empty branches create references and no copied body or revisions',
    () {
      _fixture.freeze();
      final blocks = _fixture.count('blocks');
      final paragraphs = _fixture.count('paragraphs');
      for (var i = 0; i < 100; i++) {
        _fixture.versions.fork(
          'empty-$i',
          'base',
          parentBranch: i == 0 ? null : 'empty-${i - 1}',
        );
      }
      expect(_fixture.count('branches'), 100);
      expect(_fixture.count('blocks'), blocks);
      expect(_fixture.count('paragraphs'), paragraphs);
      expect(_fixture.count('patches'), 0);
      expect(_fixture.count('revisions'), 0);
      expect(_body(_fixture.read('empty-99')), ['原始第一段', '原始第二段']);
    },
  );
}

void _registerSnapshotAndIdentityTests() {
  test(
    'fork keeps the captured revision when parent and child later change',
    () {
      _fixture.initialize();
      _fixture.versions.adopt(
        'root',
        'r1',
        expectedHead: null,
        edits: [_edit(_fixture.read(), '父版本一')],
      );
      _fixture.versions.fork('child', 'base', parentBranch: 'root');
      final captured = _fixture.read('child');
      _fixture.versions.adopt(
        'root',
        'r2',
        expectedHead: 'r1',
        edits: [_edit(_fixture.read(), '父版本二')],
      );
      expect(_body(_fixture.read('child')), ['父版本一', '原始第二段']);
      _fixture.versions.adopt(
        'child',
        'r3',
        expectedHead: 'r1',
        edits: [_edit(captured, '子版本')],
      );
      expect(_body(_fixture.read()), ['父版本二', '原始第二段']);
      expect(_body(_fixture.read('child')), ['子版本', '原始第二段']);
      _fixture.versions.fork('original', 'base');
      expect(_body(_fixture.read('original')), ['原始第一段', '原始第二段']);
      expect(_fixture.count('blocks'), 5);
    },
  );

  test(
    'new base preserves chapter identity and order without rebasing old forks',
    () {
      _fixture.initialize();
      final old = _fixture.read();
      final anchor = old.anchor(old.paragraphs.first.id, 0, 2);
      _fixture.versions.freeze('new-base', _book, [
        VersionSourceChapter(_otherChapter, ['插入到前面的章节']),
        VersionSourceChapter(BookChapter('更名第一章', _chapter.uri), ['新的正文']),
      ]);
      _fixture.versions.fork('new', 'new-base');
      final updated = _fixture.read('new');
      expect(updated.chapterId, old.chapterId);
      expect(updated.paragraphs.first.id, old.paragraphs.first.id);
      expect(updated.resolves(anchor), isFalse);
      expect(_body(_fixture.read()), _body(old));
      expect(_fixture.read().resolves(anchor), isTrue);
      expect(
        _fixture.db
            .select('SELECT id FROM chapters WHERE base=? ORDER BY ordinal', [
              'new-base',
            ])
            .map((r) => r['id']),
        [_otherChapter.id, _chapter.id],
      );
      expect(() => _fixture.freeze(), throwsA(isA<SqliteException>()));
      expect(_body(_fixture.read()), _body(old));
    },
  );

  test('same body shares only inside the same book security domain', () {
    _fixture.freeze(paragraphs: ['完全相同']);
    _fixture.freeze(base: 'same-book-base', paragraphs: ['完全相同']);
    expect(_fixture.count('blocks'), 1);
    final otherBook = Book(
      'local',
      BookKind.text,
      '另一书',
      '',
      Uri.parse('book:two'),
    );
    _fixture.versions.freeze('other-book-base', otherBook, [
      VersionSourceChapter(_chapter, ['完全相同']),
    ]);
    expect(_fixture.count('blocks'), 2);
    expect(_fixture.db.select('SELECT DISTINCT domain FROM blocks').length, 2);
    _fixture.versions.fork('root', 'base');
    expect(
      () => _fixture.versions.fork(
        'bad',
        'other-book-base',
        parentBranch: 'root',
      ),
      throwsStateError,
    );
    expect(_fixture.count('branches'), 1);
  });
}

void _registerAccessAndAcquisitionTests() {
  test('private or revoked requests cannot create or read prototype data', () {
    _fixture.private = true;
    expect(() => _fixture.freeze(), throwsStateError);
    expect(_fixture.count('bases'), 0);
    _fixture.private = false;
    _fixture.initialize();
    _fixture.private = true;
    expect(_fixture.read, throwsStateError);
    _fixture.private = false;
    _fixture.denied = true;
    expect(_fixture.read, throwsStateError);
    expect(() => _fixture.versions.fork('denied', 'base'), throwsStateError);
    expect(_fixture.count('branches'), 1);
  });

  test(
    'missing body is explicit and invalid empty chapters roll back freeze',
    () {
      _fixture.versions.freeze('partial', _book, [
        VersionSourceChapter(_chapter, ['已取得']),
        VersionSourceChapter(_otherChapter, null),
      ]);
      _fixture.versions.fork('partial-branch', 'partial');
      expect(
        () => _fixture.versions.read('partial-branch', _otherChapter.id),
        throwsStateError,
      );
      expect(_fixture.count('blocks'), 1);
      expect(
        () => _fixture.versions.freeze('bad', _book, [
          VersionSourceChapter(_chapter, ['暂存']),
          VersionSourceChapter(_otherChapter, []),
        ]),
        throwsFormatException,
      );
      expect(_fixture.count('bases'), 1);
      expect(_fixture.count('blocks'), 1);
    },
  );

  test(
    'network bases require matching persisted origin evidence on every read',
    () {
      final book = Book(
        'source',
        BookKind.text,
        '网络样本',
        '',
        Uri.parse('https://fixture.example/book'),
      );
      final chapter = BookChapter(
        '网络章',
        Uri.parse('https://fixture.example/chapter/1'),
      );
      expect(
        () => _fixture.versions.freeze('missing', book, [
          VersionSourceChapter(chapter, ['正文']),
        ]),
        throwsFormatException,
      );
      expect(
        () => _fixture.versions.freeze('mismatch', book, [
          VersionSourceChapter(chapter, [
            '正文',
          ], evidence: _evidence(book, _otherChapter)),
        ]),
        throwsFormatException,
      );
      expect(_fixture.count('bases'), 0);
      _fixture.versions.freeze('network', book, [
        VersionSourceChapter(chapter, [
          '正文',
        ], evidence: _evidence(book, chapter)),
      ]);
      _fixture.versions.fork('network-branch', 'network');
      _fixture.observedEvidence.clear();
      expect(_body(_fixture.versions.read('network-branch', chapter.id)), [
        '正文',
      ]);
      expect(_fixture.observedEvidence, isNotEmpty);
      expect(_fixture.observedEvidence.last.originEpoch, 2);
      expect(_fixture.observedEvidence.last.describes(book, chapter), isTrue);
    },
  );
}

void _registerDisplayContractTests() {
  test('source and displayed digests differ and edits bind both contracts', () {
    _fixture.transform = (paragraphs) =>
        paragraphs.map((p) => p.replaceAll('原始', '允许')).toList();
    _fixture.initialize();
    final observed = _fixture.read();
    expect(observed.paragraphs.first.text, '允许第一段');
    expect(observed.paragraphs.first.sourceDigest, versionTextDigest('原始第一段'));
    expect(
      observed.paragraphs.first.digest,
      isNot(observed.paragraphs.first.sourceDigest),
    );
    expect(
      () => _fixture.versions.adopt(
        'root',
        'wrong',
        expectedHead: null,
        edits: [
          _edit(observed, '修改', digest: observed.paragraphs.first.digest),
        ],
      ),
      throwsStateError,
    );
    expect(_fixture.count('blocks'), 2);
    _fixture.versions.adopt(
      'root',
      'right',
      expectedHead: null,
      edits: [_edit(observed, '采用正文')],
    );
    expect(_body(_fixture.read()), ['采用正文', '允许第二段']);
  });

  test(
    'policy changes invalidate stale drafts even when visible text is equal',
    () {
      _fixture.initialize();
      final observed = _fixture.read();
      final anchor = observed.anchor(observed.paragraphs.first.id, 0, 2);
      _fixture.policyVersion = 'policy-v2';
      expect(_fixture.read().resolves(anchor), isFalse);
      expect(
        () => _fixture.versions.adopt(
          'root',
          'stale',
          expectedHead: null,
          edits: [_edit(observed, '新文')],
        ),
        throwsStateError,
      );
      expect(_fixture.count('revisions'), 0);
      expect(_fixture.count('blocks'), 2);
    },
  );
}

void _registerWholeChapterPolicyTests() {
  test(
    'whole chapter policy sees joined boundaries and rejects adoption atomically',
    () {
      _fixture.transform = (paragraphs) {
        if (paragraphs.join('\n').contains('禁\n词')) throw StateError('整章命中');
        return paragraphs;
      };
      _fixture.initialize(paragraphs: ['允许', '词']);
      final before = _fixture.read();
      expect(
        () => _fixture.versions.adopt(
          'root',
          'blocked',
          expectedHead: null,
          edits: [_edit(before, '禁')],
        ),
        throwsStateError,
      );
      expect(_body(_fixture.read()), ['允许', '词']);
      expect(_fixture.versions.head('root'), isNull);
      expect(_fixture.count('blocks'), 2);
      expect(_fixture.count('revisions'), 0);
      expect(_fixture.count('patches'), 0);
      _fixture.versions.freeze('blocked-base', _book, [
        VersionSourceChapter(_chapter, ['禁', '词']),
      ]);
      _fixture.versions.fork('blocked-branch', 'blocked-base');
      expect(() => _fixture.read('blocked-branch'), throwsStateError);
    },
  );

  test(
    'display adapters cannot silently drop or resegment source paragraphs',
    () {
      _fixture.initialize();
      _fixture.transform = (_) => ['合并的正文'];
      expect(_fixture.read, throwsStateError);
      _fixture.transform = null;
      _fixture.policyVersion = '';
      expect(_fixture.read, throwsStateError);
    },
  );
}

void _registerAtomicityTests() {
  test(
    'stale head and bad second edit leave no partial blocks or revisions',
    () {
      _fixture.initialize();
      final before = _fixture.read();
      expect(
        () => _fixture.versions.adopt(
          'root',
          'atomic',
          expectedHead: null,
          edits: [
            _edit(before, '第一段已暂存'),
            _edit(
              before,
              '第二段不应提交',
              paragraph: 1,
              digest: versionTextDigest('错误基底'),
            ),
          ],
        ),
        throwsStateError,
      );
      expect(_fixture.count('blocks'), 2);
      expect(_fixture.count('revisions'), 0);
      _fixture.versions.adopt(
        'root',
        'r1',
        expectedHead: null,
        edits: [_edit(before, '唯一采用')],
      );
      expect(
        () => _fixture.versions.adopt(
          'root',
          'stale',
          expectedHead: null,
          edits: [_edit(before, '过期结果')],
        ),
        throwsStateError,
      );
      expect(_fixture.count('blocks'), 3);
      expect(_fixture.count('revisions'), 1);
      expect(_body(_fixture.read()), ['唯一采用', '原始第二段']);
    },
  );

  test('revocation during freeze rolls back body and catalog together', () {
    _fixture.denyAtGuard = 3;
    expect(() => _fixture.freeze(), throwsStateError);
    expect(_fixture.count('bases'), 0);
    expect(_fixture.count('chapters'), 0);
    expect(_fixture.count('paragraphs'), 0);
    expect(_fixture.count('blocks'), 0);
  });

  test('revocation after prospective display rolls back adopted body', () {
    _fixture.initialize();
    final before = _fixture.read();
    _fixture.transform = (paragraphs) {
      if (paragraphs.first == '撤权中的草稿') _fixture.denied = true;
      return paragraphs;
    };
    expect(
      () => _fixture.versions.adopt(
        'root',
        'revoked',
        expectedHead: null,
        edits: [_edit(before, '撤权中的草稿')],
      ),
      throwsStateError,
    );
    _fixture.denied = false;
    expect(_fixture.count('blocks'), 2);
    expect(_fixture.count('revisions'), 0);
    expect(_fixture.versions.head('root'), isNull);
    expect(_body(_fixture.read()), _body(before));
  });
}

void _registerIntegrityAndAnchorTests() {
  test(
    'missing or altered immutable blocks never become silently shorter text',
    () {
      _fixture.initialize();
      final first = _fixture.read().paragraphs.first.sourceDigest;
      _fixture.db.execute('DELETE FROM blocks WHERE hash=?', [first]);
      expect(_fixture.read, throwsFormatException);
      _fixture.db.execute('INSERT INTO blocks VALUES(?,?,?)', [
        'public:${_book.id}',
        first,
        '伪造正文',
      ]);
      expect(_fixture.read, throwsFormatException);
    },
  );

  test(
    'anchors preserve UTF-16 boundaries and reject edited or forged quotes',
    () {
      _fixture.initialize(paragraphs: ['甲😀乙']);
      final before = _fixture.read();
      final paragraph = before.paragraphs.single;
      final anchor = before.anchor(paragraph.id, 1, 3);
      expect(anchor.quote, '😀');
      expect(before.resolves(anchor), isTrue);
      expect(() => before.anchor(paragraph.id, 1, 2), throwsFormatException);
      expect(() => before.anchor(paragraph.id, 2, 3), throwsFormatException);
      expect(() => before.anchor(paragraph.id, 0, 0), throwsFormatException);
      final forged = VersionAnchor(
        baseId: anchor.baseId,
        chapterId: anchor.chapterId,
        paragraphId: anchor.paragraphId,
        displayVersion: anchor.displayVersion,
        paragraphDigest: anchor.paragraphDigest,
        start: anchor.start,
        end: anchor.end,
        quote: '伪造',
      );
      expect(before.resolves(forged), isFalse);
      _fixture.versions.adopt(
        'root',
        'edited',
        expectedHead: null,
        edits: [_edit(before, '甲😀乙，正文变化')],
      );
      expect(_fixture.read().resolves(anchor), isFalse);
      expect(before.resolves(anchor), isTrue);
    },
  );
}

void _registerLayoutAndPersistenceTests() {
  test(
    'paragraph boundaries and final text determine identity independently of layout',
    () {
      final original = VersionChapter(
        baseId: 'base',
        chapterId: 'chapter',
        revision: 'r1',
        displayPolicyVersion: 'policy',
        paragraphs: [
          const VersionParagraph('p1', '甲'),
          const VersionParagraph('p2', '乙'),
        ],
      );
      final sameText = VersionChapter(
        baseId: 'base',
        chapterId: 'chapter',
        revision: 'layout-or-fork-only',
        displayPolicyVersion: 'policy',
        paragraphs: original.paragraphs,
      );
      final changedBoundaries = VersionChapter(
        baseId: 'base',
        chapterId: 'chapter',
        revision: 'r1',
        displayPolicyVersion: 'policy',
        paragraphs: [const VersionParagraph('p1', '甲乙')],
      );
      expect(sameText.displayVersion, original.displayVersion);
      expect(changedBoundaries.displayVersion, isNot(original.displayVersion));
      expect(() => original.paragraphs.clear(), throwsUnsupportedError);
    },
  );

  test(
    'reopen retains frozen base, adopted revision and child snapshot',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'book-version-reopen-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final path = '${directory.path}${Platform.pathSeparator}prototype.sqlite';
      final first = _Fixture(sqlite3.open(path));
      try {
        first.initialize();
        first.versions.adopt(
          'root',
          'persisted',
          expectedHead: null,
          edits: [_edit(first.read(), '持久化正文')],
        );
        first.versions.fork('child', 'base', parentBranch: 'root');
      } finally {
        first.db.close();
      }
      final reopened = _Fixture(sqlite3.open(path));
      try {
        expect(reopened.versions.head('root'), 'persisted');
        expect(_body(reopened.read('child')), ['持久化正文', '原始第二段']);
        reopened.versions.fork('base-only', 'base');
        expect(_body(reopened.read('base-only')), ['原始第一段', '原始第二段']);
        expect(reopened.count('blocks'), 3);
      } finally {
        reopened.db.close();
      }
    },
  );
}
