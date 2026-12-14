import 'dart:convert';

import '../../../core/network/cancellation_token.dart';
import '../../../core/persistence/app_database.dart';
import '../data/book_store.dart';
import '../domain/book.dart';
import '../domain/book_assistant.dart';
import '../domain/book_prompt_template.dart';

final class BookPromptHistory {
  BookPromptHistory._(
    this.generation,
    this.activeId,
    List<BookPromptTemplate> versions,
  ) : versions = List.unmodifiable(versions);

  final int generation;
  final String? activeId;
  final List<BookPromptTemplate> versions;
  BookPromptTemplate? get active => find(activeId);

  BookPromptTemplate? find(String? id) =>
      versions.where((template) => template.id == id).firstOrNull;

  Map<String, Object?> toJson() => {
    'version': 1,
    'generation': generation,
    'active': activeId,
    'history': versions.map((template) => template.toJson()).toList(),
  };
}

final class BookPromptTemplates {
  const BookPromptTemplates.global(this.db, {this.authorizeChange})
    : _store = null,
      _book = null;
  BookPromptTemplates.forBook(BookStore store, Book book)
    : db = store.db,
      _store = store,
      _book = book,
      authorizeChange = null;

  final AppDatabase db;
  final BookStore? _store;
  final Book? _book;
  final void Function()? authorizeChange;
  bool get bookScoped => _book != null;
  static const _historyLimit = 64;

  String _key(BookAssistantPurpose purpose) => _book == null
      ? 'books_prompt_defaults:v1:${purpose.name}'
      : 'books_prompt_templates:${_book.id}:${purpose.name}';

  Future<BookPromptHistory> load(
    BookAssistantPurpose purpose,
    void Function() check,
  ) async {
    check();
    final key = _key(purpose);
    final store = _store;
    final Object? raw;
    if (store == null) {
      final rows = await db.rows('SELECT value FROM app_meta WHERE key=?', [
        key,
      ]);
      raw = rows.isEmpty ? null : jsonDecode(rows.single['value'] as String);
    } else {
      final vault = store.vault;
      final book = _book!;
      await vault.ensureLoaded();
      check();
      final private = vault.isPrivate(book.id);
      final session = private ? vault.captureSession() : null;
      raw = await store.readBookValue(book, key);
      if (vault.isPrivate(book.id) != private) {
        throw const RequestCancelled();
      }
      if (session != null) vault.checkSession(session);
    }
    check();
    return _decode(purpose, raw);
  }

  Future<BookPromptTemplate?> effective(
    BookAssistantPurpose purpose,
    void Function() check,
  ) async {
    final local = await load(purpose, check);
    if (local.activeId != null || !bookScoped) return local.active;
    return (await BookPromptTemplates.global(db).load(purpose, check)).active;
  }

  Future<List<BookPromptTemplate>> availableVersions(
    BookAssistantPurpose purpose,
    void Function() check,
  ) async {
    final local = await load(purpose, check);
    if (!bookScoped) return local.versions;
    final defaults = await BookPromptTemplates.global(db).load(purpose, check);
    final seen = <String>{};
    return [
      for (final template in [...local.versions, ...defaults.versions])
        if (seen.add(template.id)) template,
    ];
  }

  Future<BookPromptTemplate?> resolve(
    BookAssistantPurpose purpose,
    BookPromptOverride? selection,
    void Function() check,
  ) => selection == null
      ? effective(purpose, check)
      : byRevision(purpose, selection.revision, check);

  Future<BookPromptTemplate?> byRevision(
    BookAssistantPurpose purpose,
    String? id,
    void Function() check,
  ) async {
    check();
    if (id == null) return null;
    final local = await load(purpose, check);
    final saved =
        local.find(id) ??
        (bookScoped
            ? (await BookPromptTemplates.global(
                db,
              ).load(purpose, check)).find(id)
            : null);
    if (saved == null) throw const FormatException('任务使用的提示词版本无法读取');
    return saved;
  }

  Future<BookPromptHistory> save({
    required BookPromptTemplate template,
    required BookPromptHistory previous,
    required void Function() check,
  }) => _activate(
    template.purpose,
    previous,
    template.id,
    check,
    draft: template,
  );

  Future<BookPromptHistory> activate({
    required BookAssistantPurpose purpose,
    required BookPromptHistory previous,
    required String? id,
    required void Function() check,
  }) => _activate(purpose, previous, id, check);

  Future<BookPromptHistory> _activate(
    BookAssistantPurpose purpose,
    BookPromptHistory previous,
    String? id,
    void Function() check, {
    BookPromptTemplate? draft,
  }) => db.atomic(
    () async {
      void require() {
        check();
        authorizeChange?.call();
      }

      final current = await load(purpose, require);
      if (current.generation != previous.generation) {
        throw const FormatException('提示词版本已变化，请重新打开后保存');
      }
      if (id == current.activeId) return current;
      final versions = [...current.versions];
      if (id != null && current.find(id) == null) {
        if (draft == null) throw const FormatException('提示词版本不存在');
        if (versions.length >= _historyLimit) {
          throw const FormatException('当前用途已保存 64 个提示词版本');
        }
        versions.insert(0, draft);
      }
      final next = BookPromptHistory._(current.generation + 1, id, versions);
      require();
      db.beforeCommit(require);
      final key = _key(purpose);
      if (_book case final book?) {
        await _store!.writeBookValue(book, key, next.toJson());
      } else {
        await db.setMetadata(
          key,
          jsonEncode(next.toJson()),
          MetadataDomain.books,
        );
      }
      return next;
    },
    tables: {'app_meta'},
    metadataDomains: {MetadataDomain.books},
  );

  static BookPromptHistory _decode(BookAssistantPurpose purpose, Object? raw) {
    if (raw == null) return BookPromptHistory._(0, null, const []);
    if (raw case {
      'version': 1,
      'generation': final int generation,
      'active': final String? active,
      'history': final List entries,
    } when generation > 0 && entries.length <= _historyLimit) {
      final versions = entries
          .map((entry) => BookPromptTemplate.decode(purpose, entry))
          .toList();
      final ids = versions.map((template) => template.id).toSet();
      if (ids.length == entries.length &&
          (active == null || ids.contains(active))) {
        return BookPromptHistory._(generation, active, versions);
      }
    }
    throw const FormatException('提示词历史记录无效');
  }
}
