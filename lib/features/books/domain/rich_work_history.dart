import 'dart:convert';

import 'book_story_entry.dart';
import 'book_text_version.dart';
import 'rich_document_access.dart';

const _invalid = FormatException('电子书分支记录无效');
final _digest = RegExp(r'^[0-9a-f]{64}$');
const _sectionLimit = 4000;
const _patchLimit = 12000;

/// Source coordinates always refer to the immutable document, including when a
/// later version updates a patch at the same coordinates.
final class RichWorkPatch {
  const RichWorkPatch._(
    this.section,
    this.displayDigest,
    this.start,
    this.end,
    this.quote,
    this.replacement,
  );

  final int section, start, end;
  final String displayDigest, quote, replacement;
  (int, int, int) get range => (section, start, end);

  factory RichWorkPatch.fromEdit(RichTextEdit edit) {
    final patch = RichWorkPatch.fromJson({
      'section': edit.section,
      'display': versionTextDigest(edit.displayed),
      'range': [edit.start, edit.end],
      'quote': edit.quote,
      'replacement': edit.replacement,
    });
    patch.resolve(edit.displayed);
    return patch;
  }

  factory RichWorkPatch.fromJson(Object? raw) {
    if (raw
        case {
          'section': final int section,
          'display': final String display,
          'range': [final int start, final int end],
          'quote': final String quote,
          'replacement': final String replacement,
        }
        when section >= 0 &&
            section < _sectionLimit &&
            _digest.hasMatch(display) &&
            start >= 0 &&
            end > start &&
            end - start == quote.length &&
            quote.length <= _patchLimit &&
            quote.trim().isNotEmpty &&
            replacement.length <= _patchLimit &&
            replacement.trim().isNotEmpty) {
      return RichWorkPatch._(section, display, start, end, quote, replacement);
    }
    throw _invalid;
  }

  Map<String, Object> toJson() => {
    'section': section,
    'display': displayDigest,
    'range': [start, end],
    'quote': quote,
    'replacement': replacement,
  };

  RichTextEdit resolve(String displayed) {
    if (end > displayed.length ||
        versionTextDigest(displayed) != displayDigest ||
        !versionTextBoundary(displayed, start) ||
        !versionTextBoundary(displayed, end) ||
        displayed.substring(start, end) != quote) {
      throw const FormatException('选区与原件的显示版本不匹配');
    }
    return (
      section: section,
      displayed: displayed,
      quote: quote,
      start: start,
      end: end,
      replacement: replacement,
    );
  }
}

typedef RichWorkBranch = ({String id, String name, String? head});
typedef RichWorkFact = ({int section, BookStoryEntry entry});

final class RichWorkRevision {
  RichWorkRevision._(this.parent, this.patch, this.fact);

  final String? parent;
  final RichWorkPatch? patch;
  final RichWorkFact? fact;

  late final String id = versionTextDigest(jsonEncode(toJson()));

  Map<String, Object?> toJson() => {
    'parent': parent,
    if (patch case final change?) 'patch': change.toJson(),
    if (fact case final note?) 'fact': [note.section, note.entry.toJson()],
  };

  factory RichWorkRevision._fromJson(Object? value) {
    if (value is! Map || !value.containsKey('parent')) throw _invalid;
    final parent = value['parent'];
    if (parent != null && (parent is! String || !_digest.hasMatch(parent))) {
      throw _invalid;
    }
    final rawPatch = value['patch'];
    final rawFact = value['fact'];
    if ((rawPatch == null) == (rawFact == null)) throw _invalid;
    if (rawPatch != null) {
      return RichWorkRevision._(
        parent as String?,
        RichWorkPatch.fromJson(rawPatch),
        null,
      );
    }
    if (rawFact case [
      final int section,
      final Object entry,
    ] when section >= 0 && section < _sectionLimit && parent != null) {
      return RichWorkRevision._(parent as String?, null, (
        section: section,
        entry: BookStoryEntry.fromJson(entry),
      ));
    }
    throw _invalid;
  }
}

typedef RichWorkView = ({
  List<RichWorkPatch> patches,
  Map<String, RichWorkFact> facts,
  String textDigest,
});

/// Branches share immutable revision records and never store copies of the
/// original document. The same manifest is used in the library and work file.
final class RichWorkHistory {
  RichWorkHistory.empty(this.source)
    : branches = const {},
      revisions = const {};

  RichWorkHistory._(
    this.source,
    Map<String, RichWorkBranch> branches,
    Map<String, RichWorkRevision> revisions,
  ) : branches = Map.unmodifiable(branches),
      revisions = Map.unmodifiable(revisions);

  final String source;
  final Map<String, RichWorkBranch> branches;
  final Map<String, RichWorkRevision> revisions;

  static const _maxBranches = 100;
  static const _maxRevisions = 600;
  static const _maxManifestBytes = 2 << 20;

  factory RichWorkHistory.fromJson(Object? raw, String source) {
    if (!_digest.hasMatch(source)) throw _invalid;
    if (raw == null) return RichWorkHistory.empty(source);
    if (raw
        case {
          'source': final String original,
          'branches': final List branches,
          'revisions': final List revisions,
        }
        when original == source &&
            branches.length <= _maxBranches &&
            revisions.length <= _maxRevisions) {
      final graph = <String, RichWorkRevision>{};
      for (final row in revisions) {
        final revision = RichWorkRevision._fromJson(row);
        final id = revision.id;
        if (graph.containsKey(id) ||
            (revision.parent != null && !graph.containsKey(revision.parent))) {
          throw _invalid;
        }
        graph[id] = revision;
      }
      final heads = <String, RichWorkBranch>{};
      for (final raw in branches) {
        if (raw case [
          final String name,
          final String? head,
        ] when _validName(name) && (head == null || graph.containsKey(head))) {
          final id = _branchId(source, name);
          if (heads.containsKey(id)) throw _invalid;
          heads[id] = (id: id, name: name, head: head);
        } else {
          throw _invalid;
        }
      }
      final history = RichWorkHistory._(source, heads, graph);
      history._checkSize();
      final reachable = <String>{};
      for (final branch in history.branches.values) {
        reachable.addAll(
          history.lineage(branch.head).map((version) => version.id),
        );
        history.view(branch.head);
      }
      if (reachable.length != graph.length) throw _invalid;
      return history;
    }
    throw _invalid;
  }

  Map<String, Object> toJson() => {
    'source': source,
    'branches': [
      for (final row in branches.values) [row.name, row.head],
    ],
    'revisions': [for (final row in revisions.values) row.toJson()],
  };

  Iterable<RichWorkRevision> lineage(String? head) sync* {
    for (var id = head; id != null;) {
      final revision = revisions[id];
      if (revision == null) throw _invalid;
      yield revision;
      id = revision.parent;
    }
  }

  RichWorkView view(String? head) {
    final patches = <(int, int, int), RichWorkPatch>{};
    final facts = <String, RichWorkFact>{};
    for (final version in lineage(head)) {
      if (version.patch case final patch?) {
        patches.putIfAbsent(patch.range, () => patch);
      }
      if (version.fact case final fact?) {
        facts.putIfAbsent(fact.entry.id, () => fact);
      }
    }
    final edits = patches.values.toList()
      ..sort(
        (left, right) => left.section == right.section
            ? left.start.compareTo(right.start)
            : left.section.compareTo(right.section),
      );
    RichWorkPatch? previous;
    for (final patch in edits) {
      if (previous != null &&
          patch.section == previous.section &&
          (patch.start < previous.end ||
              patch.displayDigest != previous.displayDigest)) {
        throw const FormatException('改写与此分支的选区重叠，请选择同一选区或另建分支');
      }
      previous = patch;
    }
    final digest = versionTextDigest(
      jsonEncode([source, for (final patch in edits) patch.toJson()]),
    );
    return (
      patches: List.unmodifiable(edits),
      facts: Map.unmodifiable(facts),
      textDigest: digest,
    );
  }

  RichWorkHistory create(String name, {String? from}) {
    final label = name.trim();
    if (!_validName(label) || (from != null && !revisions.containsKey(from))) {
      throw const FormatException('请输入有效的分支名称');
    }
    final id = _branchId(source, label);
    if (branches.containsKey(id)) throw const FormatException('已有同名分支');
    final history = RichWorkHistory._(source, {
      ...branches,
      id: (id: id, name: label, head: from),
    }, revisions);
    history._checkSize();
    return history;
  }

  RichWorkBranch named(String name) =>
      branches[_branchId(source, name.trim())]!;

  RichWorkHistory adopt(RichWorkBranch branch, RichWorkPatch patch) =>
      _append(branch, RichWorkRevision._(branch.head, patch, null));

  RichWorkHistory saveStory(
    RichWorkBranch branch,
    int section,
    BookStoryEntry entry, {
    String? expected,
    bool? locked,
  }) {
    if (branch.head == null || section < 0 || section >= _sectionLimit) {
      throw _invalid;
    }
    final current = view(branch.head);
    final prior = current.facts[entry.id];
    if (prior?.entry.digest != expected ||
        entry.id.isNotEmpty && prior == null ||
        locked != null && prior == null) {
      throw const FormatException('设定已变化，请重新打开');
    }
    if (locked == null && prior?.entry.locked == true) {
      throw const FormatException('请先解锁该条目');
    }
    final id =
        prior?.entry.id ??
        versionTextDigest(
          jsonEncode([
            branch.head,
            section,
            entry.subject,
            current.facts.length,
          ]),
        );
    final note = locked == null
        ? entry.identify(id, current.textDigest, locked: false)
        : prior!.entry.identify(id, prior.entry.revision, locked: locked);
    return _append(
      branch,
      RichWorkRevision._(branch.head, null, (
        section: prior?.section ?? section,
        entry: BookStoryEntry.fromJson(note.toJson()),
      )),
    );
  }

  RichWorkHistory _append(RichWorkBranch branch, RichWorkRevision revision) {
    if (branches[branch.id] != branch) {
      throw const FormatException('分支已变化，请重新打开');
    }
    final id = revision.id;
    final history = RichWorkHistory._(
      source,
      {...branches, branch.id: (id: branch.id, name: branch.name, head: id)},
      {...revisions, id: revision},
    );
    history.view(id);
    history._checkSize();
    return history;
  }

  RichWorkHistory merge(RichWorkHistory incoming) {
    if (incoming.source != source) throw _invalid;
    final all = Map<String, RichWorkBranch>.of(branches);
    for (final next in incoming.branches.values) {
      final old = all[next.id];
      if (old == null || incoming._includes(next.head, old.head)) {
        all[next.id] = next;
      } else if (!_includes(old.head, next.head)) {
        throw const FormatException('书库已有不同的同名分支，无法合并作品包');
      }
    }
    final history = RichWorkHistory._(source, all, {
      ...revisions,
      ...incoming.revisions,
    });
    history._checkSize();
    return history;
  }

  bool _includes(String? head, String? older) =>
      older == null || lineage(head).any((node) => node.id == older);

  void requireAllowed(void Function(String) check) {
    for (final branch in branches.values) {
      check(branch.name);
    }
    for (final version in revisions.values) {
      if (version.patch case final patch?) {
        check(patch.quote);
        check(patch.replacement);
      }
      if (version.fact case final fact?) check(fact.entry.searchable);
    }
  }

  void requireSections(int count) {
    for (final revision in revisions.values) {
      final active = revision.fact?.entry.activeChapters;
      if ((revision.patch?.section ?? revision.fact!.section) >= count) {
        throw const FormatException('分支历史引用了原件中不存在的章节');
      }
      if (active != null &&
          (active.first > count || (active.last ?? 0) > count)) {
        throw const FormatException('设定的生效范围超出原件目录');
      }
    }
  }

  void _checkSize() {
    if (branches.length > _maxBranches ||
        revisions.length > _maxRevisions ||
        utf8.encode(jsonEncode(toJson())).length > _maxManifestBytes) {
      throw const FormatException('电子书分支历史已达到作品包容量上限');
    }
  }

  static String _branchId(String source, String name) =>
      versionTextDigest(jsonEncode([source, name]));

  static final _controls = RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]');
  static bool _validName(String label) =>
      label.isNotEmpty &&
      label == label.trim() &&
      label.length <= 80 &&
      !_controls.hasMatch(label);
}
