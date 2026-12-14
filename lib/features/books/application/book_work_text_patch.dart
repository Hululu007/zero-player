part of 'book_chapter_variants.dart';

typedef _WorkTextPatch = ({
  String branch,
  String? parent,
  String? proof,
  String? display,
  int start,
  int end,
  String replacement,
  String? stageSummary,
});

// A work edition stores each accepted selection as an immutable replacement
// against the previous chapter. Only the replacement needs a new text block.
extension _BookWorkTextPatches on BookChapterVariants {
  static const _invalidPatch = FormatException('全书分支的正文补丁损坏');

  Future<String> _writeWorkTextPatch(_WorkTextPatch patch) =>
      _writeWorkRevision(_encodeWorkTextPatch(patch));

  Future<String> _writeWorkBase(String branch, BookReadingSnapshot snapshot) =>
      _writeWorkRevision({
        'workBase': [
          branch,
          snapshot.proofFingerprint,
          snapshot.chapter.displayVersion,
        ],
      });

  Future<String> _writeWorkRevision(Map<String, Object?> row) async {
    final revision = versionTextDigest(jsonEncode(row));
    final key = '$_prefix:edit:$revision';
    final existing = await books.store.readBookValue(book, key);
    if (existing == null) {
      await books.store.writeBookValue(book, key, row);
    } else if (jsonEncode(existing) != jsonEncode(row)) {
      throw _invalidPatch;
    }
    return revision;
  }

  Future<BookChapterRevision> _readWorkTextPatch(
    String branch,
    String revision,
    Map edit,
    CancellationToken token,
    void Function() require,
  ) async {
    final patches = <_WorkTextPatch>[];
    BookChapterRevision baseline;
    while (true) {
      require();
      if (patches.length >= BookWorkBranches._historyLimit) throw _invalidPatch;
      final patch = _decodeWorkTextPatch(edit, branch, revision);
      patches.add(patch);
      final parent = patch.parent;
      if (parent == null) {
        baseline = await _readPinnedWorkBase(
          patch.proof!,
          patch.display!,
          token,
        );
        break;
      }
      final row = await books.store.readBookValue(
        book,
        '$_prefix:edit:$parent',
      );
      if (row is! Map) throw _invalidPatch;
      if (!row.containsKey('workPatch')) {
        baseline = row.containsKey('workBase')
            ? await _readWorkBase(branch, parent, row, token)
            : await _readSingleRangeRevision(branch, parent, row, token, null);
        break;
      }
      revision = parent;
      edit = row;
    }
    var text = baseline.modified;
    for (final patch in patches.reversed) {
      require();
      final replacement = await _readVariantText(patch.replacement);
      if (!versionTextBoundary(text, patch.start) ||
          !versionTextBoundary(text, patch.end) ||
          patch.stageSummary != null &&
              (patch.start != 0 || patch.end != text.length) ||
          replacement.trim().isEmpty ||
          replacement.length > BookChapterVariants.maxReplacementLength) {
        throw _invalidPatch;
      }
      text = text.replaceRange(patch.start, patch.end, replacement);
    }
    return (
      original: baseline.original,
      modified: text,
      sourceDigest: baseline.sourceDigest,
      proofFingerprint: baseline.proofFingerprint,
      stageSummary: patches.first.stageSummary,
    );
  }

  Future<BookChapterRevision> _readWorkBase(
    String branch,
    String revision,
    Map row,
    CancellationToken token,
  ) async {
    if (row
        case {
          'workBase': [
            final String owner,
            final String proof,
            final String display,
          ],
        }
        when owner == branch &&
            _workHash.hasMatch(proof) &&
            _workHash.hasMatch(display) &&
            versionTextDigest(jsonEncode(row)) == revision) {
      return _readPinnedWorkBase(proof, display, token);
    }
    throw _invalidPatch;
  }

  Future<BookChapterRevision> _readPinnedWorkBase(
    String proof,
    String display,
    CancellationToken token,
  ) async {
    final snapshot = await BookReadingSnapshotReader(
      books,
    ).readBranch(book, chapter, token, fingerprint: proof);
    if (snapshot.chapter.displayVersion != display) {
      throw const FormatException('分支底本的显示版本已变化');
    }
    return (
      original: snapshot.body,
      modified: snapshot.body,
      sourceDigest: snapshot.chapter.revision,
      proofFingerprint: snapshot.proofFingerprint,
      stageSummary: null,
    );
  }

  _WorkTextPatch _decodeWorkTextPatch(Map row, String branch, String revision) {
    if (row
        case {
          'workPatch': [
            final String owner,
            final String? parent,
            final String? proof,
            final String? display,
            final int start,
            final int end,
            final String replacement,
          ],
        }
        when owner == branch &&
            _workHash.hasMatch(owner) &&
            start >= 0 &&
            end > start &&
            _workHash.hasMatch(replacement) &&
            (parent == null
                ? proof != null &&
                      display != null &&
                      _workHash.hasMatch(proof) &&
                      _workHash.hasMatch(display)
                : _workHash.hasMatch(parent) &&
                      proof == null &&
                      display == null) &&
            versionTextDigest(jsonEncode(row)) == revision) {
      return (
        branch: owner,
        parent: parent,
        proof: proof,
        display: display,
        start: start,
        end: end,
        replacement: replacement,
        stageSummary: row.containsKey('stageSummary')
            ? BookWorkStageDraft.readSummary(row['stageSummary'])
            : null,
      );
    }
    throw _invalidPatch;
  }

  Map<String, Object?> _encodeWorkTextPatch(_WorkTextPatch patch) => {
    'workPatch': [
      patch.branch,
      patch.parent,
      patch.proof,
      patch.display,
      patch.start,
      patch.end,
      patch.replacement,
    ],
    'stageSummary': ?patch.stageSummary,
  };
}
