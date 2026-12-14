import 'dart:convert';

import '../../../core/persistence/metadata_domain.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../domain/book.dart';
import '../domain/book_text_version.dart';
import 'book_store.dart';

/// A draft begins from one exact selection. The original excerpt is retained
/// under the source book's protection even when the draft is edited.
final class BookCreativeDrafts {
  BookCreativeDrafts({
    required this.store,
    required this.book,
    required this.selection,
    required this.check,
    required this.validateSource,
  });

  final BookStore store;
  final Book book;
  final VersionAnchor selection;
  final void Function(String text) check;
  final Future<void> Function() validateSource;

  static const maxTextLength = 12000;
  static const _maxDrafts = 50;
  static const _maxHistoryBytes = 1 << 20;
  static String storageKey(Book book) => 'books_creative:${book.id}';
  String get _key => storageKey(book);

  static Map<String, Object?> validateSnapshot(Object? raw) {
    if (raw == null) return {};
    if (raw is! Map || raw.length > _maxDrafts) {
      throw const FormatException('创意副本记录损坏');
    }
    final digest = RegExp(r'^[0-9a-f]{64}$');
    final result = <String, Object?>{};
    var historyBytes = 0;
    for (final entry in raw.entries) {
      if (entry
          case MapEntry(
            key: final String id,
            value: {
              'original': final String original,
              'draft': final String draft,
            },
          )
          when digest.hasMatch(id) &&
              original.trim().isNotEmpty &&
              draft.trim().isNotEmpty &&
              original.length <= maxTextLength &&
              draft.length <= maxTextLength) {
        final versions = _history((entry.value as Map)['history']);
        if (versions.isNotEmpty) {
          historyBytes += utf8.encode(jsonEncode(versions)).length;
          if (historyBytes > _maxHistoryBytes) {
            throw const FormatException('本书的草稿历史超过容量上限');
          }
        }
        result[id] = {
          'original': original,
          'draft': draft,
          if (versions.isNotEmpty) 'history': versions,
        };
      } else {
        throw const FormatException('创意副本记录损坏');
      }
    }
    return result;
  }

  static List<String> _history(Object? raw) {
    if (raw == null) return const [];
    if (raw is! List) throw const FormatException('草稿历史记录损坏');
    final versions = <String>[];
    for (final item in raw) {
      if (item is! String ||
          item.trim().isEmpty ||
          item.length > maxTextLength) {
        throw const FormatException('草稿历史记录损坏');
      }
      versions.add(item);
    }
    return versions;
  }

  static Map<String, Object?> mergeSnapshots(Object? stored, Object? incoming) {
    final merged = validateSnapshot(stored);
    for (final item in validateSnapshot(incoming).entries) {
      if (merged[item.key] case final existing?
          when jsonEncode(existing) != jsonEncode(item.value)) {
        throw const FormatException('书架已有不同的创意副本，无法合并这个作品包');
      }
      merged[item.key] = item.value;
    }
    return validateSnapshot(merged);
  }

  static void requireSnapshotText(
    Map<String, Object?> drafts,
    void Function(String) require,
  ) {
    for (final item in drafts.values.cast<Map>()) {
      require(item['original'] as String);
      require(item['draft'] as String);
      for (final version in _history(item['history'])) {
        require(version);
      }
    }
  }

  String get _id => versionTextDigest(
    [
      selection.baseId,
      selection.chapterId,
      selection.paragraphId,
      selection.displayVersion,
      selection.start,
      selection.end,
    ].join('\u0000'),
  );

  Future<String?> open({bool createCopy = false}) => _access((records) async {
    if (_previous(records) case final previous?) return previous;
    if (!createCopy) return null;
    await _update(records, selection.quote);
    return selection.quote;
  });

  Future<void> save(String draft, {required String? expected}) async {
    await _access((records) async {
      final previous = _previous(records);
      if (previous != expected) {
        throw const FormatException('草稿已被更新，请返回阅读器后重新打开');
      }
      await _update(records, draft, previous: previous);
    });
  }

  Future<List<String>> revisionHistory() => _access((records) async {
    if (_previous(records) == null) return const [];
    final versions = _history((records[_id] as Map)['history']);
    for (final version in versions) {
      check(version);
    }
    return List<String>.unmodifiable(versions);
  });

  String? _previous(Map<String, Object?> records) {
    final entry = records[_id];
    if (entry == null) return null;
    if (entry case {
      'original': final String original,
      'draft': final String draft,
    } when original == selection.quote && draft.length <= maxTextLength) {
      check(draft);
      return draft;
    }
    throw const FormatException('创意副本记录损坏');
  }

  Future<void> _update(
    Map<String, Object?> records,
    String draft, {
    String? previous,
  }) async {
    if (draft.trim().isEmpty || draft.length > maxTextLength) {
      throw const FormatException('试写内容为空或超过长度限制');
    }
    if (!records.containsKey(_id) && records.length >= _maxDrafts) {
      throw const FormatException('这本书的选区草稿已达到数量上限');
    }
    check(draft);
    if (draft == previous) return;
    final history = [
      if (previous != null) ..._history((records[_id] as Map)['history']),
      ?previous,
    ];
    store.db.beforeCommit(() => check(draft));
    records[_id] = {
      'original': selection.quote,
      'draft': draft,
      if (history.isNotEmpty) 'history': history,
    };
    await store.writeBookValue(book, _key, validateSnapshot(records));
  }

  Future<T> _access<T>(Future<T> Function(Map<String, Object?>) action) async {
    if (selection.quote.trim().isEmpty ||
        selection.quote.length > maxTextLength) {
      throw const FormatException('请选择不超过 12000 字符的正文');
    }
    check(selection.quote);
    final vault = store.vault;
    await vault.ensureLoaded();
    final private = vault.isPrivate(book.id);
    final session = private ? vault.captureSession() : null;
    void require() {
      check(selection.quote);
      if (private != vault.isPrivate(book.id)) throw const ContentBlocked();
      if (session != null) vault.checkSession(session);
    }

    return store.db.atomic(
      () async {
        require();
        await validateSource();
        require();
        final raw = await store.readBookValue(book, _key);
        if (raw != null && raw is! Map<String, Object?>) {
          throw const FormatException('创意副本记录损坏');
        }
        require();
        store.db.beforeCommit(require);
        return action({...?raw as Map<String, Object?>?});
      },
      tables: {'app_meta'},
      metadataDomains: {MetadataDomain.books},
    );
  }
}
