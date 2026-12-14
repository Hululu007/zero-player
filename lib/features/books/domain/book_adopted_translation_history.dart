import 'book_adopted_translation.dart';

typedef AdoptedTranslationRevision = ({
  int number,
  bool proofread,
  AdoptedChapterTranslation value,
});

typedef AdoptedTranslationRevisionLabel = ({int number, bool proofread});

typedef _TranslationChange = ({
  AdoptedChapterTranslation? adopted,
  Map<int, String> edits,
});

/// Each language keeps its first adoption and the changes that followed it.
/// Proofreading records only the paragraphs the reader changed.
final class AdoptedTranslationHistory {
  AdoptedTranslationHistory.initial(AdoptedChapterTranslation value)
    : this._(value, const [], value);

  AdoptedTranslationHistory._(this.initial, this._changes, this._value);

  final AdoptedChapterTranslation initial, _value;
  final List<_TranslationChange> _changes;

  String get language => initial.language;
  String get source => initial.source;
  bool get hasRevisions => _changes.isNotEmpty;
  bool get hasOrigins =>
      initial.origin != null ||
      _changes.any((change) => change.adopted?.origin != null);

  AdoptedTranslationRevision get current => (
    number: _changes.length + 1,
    proofread: hasRevisions && _changes.last.adopted == null,
    value: _value,
  );

  List<AdoptedTranslationRevisionLabel> get labels => [
    for (var index = _changes.length - 1; index >= 0; index--)
      (number: index + 2, proofread: _changes[index].adopted == null),
    (number: 1, proofread: false),
  ];

  AdoptedTranslationRevision? revision(int number) {
    if (number < 1 || number > _changes.length + 1) return null;
    if (number == _changes.length + 1) return current;
    final draft = _TranslationDraft(initial);
    for (final change in _changes.take(number - 1)) {
      draft.apply(change);
    }
    return (
      number: number,
      proofread: number > 1 && _changes[number - 2].adopted == null,
      value: draft.materialize(),
    );
  }

  Iterable<String> get storedTexts sync* {
    yield language;
    for (final block in initial.blocks) {
      yield block.text;
    }
    for (final change in _changes) {
      if (change.adopted case final adoption?) {
        for (final block in adoption.blocks) {
          yield block.text;
        }
      } else {
        yield* change.edits.values;
      }
    }
  }

  AdoptedTranslationHistory adopt(
    AdoptedChapterTranslation value, {
    bool keepProofreading = false,
  }) {
    if (value.language != language || value.source != source) throw _invalid;
    if (value.sameRevision(_value)) return this;
    if (keepProofreading && current.proofread) {
      final latestAdoption =
          _changes.reversed
              .map((change) => change.adopted)
              .nonNulls
              .firstOrNull ??
          initial;
      if (value.sameRevision(latestAdoption)) return this;
    }
    return _append((adopted: value, edits: const {}));
  }

  AdoptedTranslationHistory correct(Map<int, String> edits) {
    final changed = <int, String>{};
    for (final entry in edits.entries) {
      final index = entry.key;
      final text = entry.value;
      if (index < 0 ||
          index >= _value.blocks.length ||
          !AdoptedChapterTranslation.validBlockText(text)) {
        throw const FormatException('请填写有效的段落译文，每段最多 24,000 字符');
      }
      if (text != _value.blocks[index].text) changed[index] = text;
    }
    if (changed.isEmpty) return this;
    return _append((adopted: null, edits: Map.unmodifiable(changed)));
  }

  AdoptedTranslationHistory _append(_TranslationChange change) =>
      AdoptedTranslationHistory._(initial, [
        ..._changes,
        change,
      ], change.adopted ?? _withEdits(_value, change.edits));

  List<Object> toJson() => [
    initial.toJson(),
    for (final change in _changes)
      if (change.adopted case final adopted?)
        ['adopted', adopted.toJson()]
      else
        [
          'proofread',
          [
            for (final index in change.edits.keys.toList()..sort())
              [index, change.edits[index]!],
          ],
        ],
  ];

  static AdoptedTranslationHistory decode(Object? raw) {
    if (raw is! List || raw.isEmpty) throw _invalid;
    final initial = AdoptedChapterTranslation.decode(raw.first);
    final changes = <_TranslationChange>[];
    final draft = _TranslationDraft(initial);
    for (final row in raw.skip(1)) {
      final _TranslationChange change;
      if (row case ['adopted', final data]) {
        final adopted = AdoptedChapterTranslation.decode(data);
        if (adopted.language != initial.language ||
            adopted.source != initial.source) {
          throw _invalid;
        }
        change = (adopted: adopted, edits: const {});
      } else if (row case [
        'proofread',
        final List edits,
      ] when edits.isNotEmpty) {
        change = (adopted: null, edits: _decodeEdits(edits, draft));
      } else {
        throw _invalid;
      }
      draft.apply(change);
      changes.add(change);
    }
    return AdoptedTranslationHistory._(initial, changes, draft.materialize());
  }

  static Map<int, String> _decodeEdits(List edits, _TranslationDraft previous) {
    final changes = <int, String>{};
    var last = -1;
    for (final row in edits) {
      if (row case [final int index, final String text]
          when index > last &&
              index < previous.length &&
              AdoptedChapterTranslation.validBlockText(text) &&
              previous.textAt(index) != text) {
        changes[index] = text;
        last = index;
      } else {
        throw _invalid;
      }
    }
    return changes;
  }

  static const _invalid = FormatException('已采用译文的修订记录无效');
}

final class _TranslationDraft {
  _TranslationDraft(this._base);
  AdoptedChapterTranslation _base;
  final _edited = <int, String>{};

  int get length => _base.blocks.length;
  String textAt(int index) => _edited[index] ?? _base.blocks[index].text;

  void apply(_TranslationChange change) {
    if (change.adopted case final adopted?) {
      _base = adopted;
      _edited.clear();
    } else {
      _edited.addAll(change.edits);
    }
  }

  AdoptedChapterTranslation materialize() =>
      _edited.isEmpty ? _base : _withEdits(_base, _edited);
}

AdoptedChapterTranslation _withEdits(
  AdoptedChapterTranslation previous,
  Map<int, String> edits,
) => AdoptedChapterTranslation(previous.language, previous.source, [
  for (final (index, block) in previous.blocks.indexed)
    (start: block.start, end: block.end, text: edits[index] ?? block.text),
], origin: previous.origin);
