import 'dart:convert';

import '../../../core/persistence/metadata_domain.dart';
import '../data/book_store.dart';
import '../domain/book.dart';
import '../domain/book_adopted_translation.dart';
import '../domain/book_text_version.dart';
import '../domain/book_translation_dependencies.dart';
import 'book_reading_assistant.dart';
import 'book_text_model_request.dart';
import 'book_translation_glossary.dart';
import 'book_whole_translation.dart';

final class BookTranslationTask {
  const BookTranslationTask({
    required this.id,
    required this.providerId,
    required this.language,
    required this.chapterId,
    required this.chapterCount,
    required this.completedChapters,
    required this.completed,
    required this.updated,
    required this.attempt,
    this.glossaryRevision,
    this.promptRevision,
    this.displayVersion,
    this.sourceLanguage,
    this.dependencies = BookTranslationDependencies.empty,
  });

  final String id, providerId, language;
  final String? chapterId;
  final String? glossaryRevision;
  final String? promptRevision;
  final String? displayVersion;
  final String? sourceLanguage;
  final BookTranslationDependencies dependencies;
  final int chapterCount, completedChapters, updated, attempt;
  final bool completed;
  bool get whole => chapterId == null;
  bool get configured => displayVersion != null;
  ChapterTranslationSettings get settings => chapterTranslationSettings(
    providerId,
    glossaryRevision ?? BookGlossarySnapshot.empty.revision,
    promptRevision,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'provider': providerId,
    'language': language,
    'chapter': chapterId,
    'total': chapterCount,
    'progress': completedChapters,
    'complete': completed,
    'updated': updated,
    'attempt': attempt,
    if (glossaryRevision != null) 'glossary': glossaryRevision,
    if (promptRevision != null) 'promptTemplate': promptRevision,
    if (displayVersion != null) 'displayVersion': displayVersion,
    if (sourceLanguage != null) 'sourceLanguage': sourceLanguage,
    if (!dependencies.isEmpty) 'chapterDependencies': dependencies.toJson(),
  };

  static BookTranslationTask decode(Object? raw) {
    final glossary = raw is Map ? raw['glossary'] : null;
    final prompt = raw is Map ? raw['promptTemplate'] : null;
    final display = raw is Map ? raw['displayVersion'] : null;
    final source = raw is Map ? raw['sourceLanguage'] : null;
    final dependencies = BookTranslationDependencies.decode(
      raw is Map ? raw['chapterDependencies'] : null,
    );
    if (raw
        case {
          'id': final String id,
          'provider': final String provider,
          'language': final String language,
          'chapter': final String? chapter,
          'total': final int total,
          'progress': final int progress,
          'complete': final bool complete,
          'updated': final int updated,
          'attempt': final int attempt,
        }
        when _validText(provider, language) &&
            _digest.hasMatch(id) &&
            _optionalDigest(glossary) &&
            _optionalDigest(prompt) &&
            _optionalDigest(display) &&
            (source == null ||
                display is String &&
                    source is String &&
                    BookAzureTranslationRequest.sourceCode(source) == source) &&
            (display == null || glossary is String) &&
            (dependencies.isEmpty || chapter == null && display is String) &&
            updated > 0 &&
            attempt > 0 &&
            total > 0 &&
            (chapter == null || (chapter.isNotEmpty && total == 1)) &&
            progress >= 0 &&
            progress <= total &&
            (!complete || progress == total)) {
      return BookTranslationTask(
        id: id,
        providerId: provider,
        language: language,
        chapterId: chapter,
        chapterCount: total,
        completedChapters: progress,
        completed: complete,
        updated: updated,
        attempt: attempt,
        glossaryRevision: glossary as String?,
        promptRevision: prompt as String?,
        displayVersion: display as String?,
        sourceLanguage: source as String?,
        dependencies: dependencies,
      );
    }
    throw const FormatException('翻译任务记录损坏');
  }
}

/// Saves the task scope and progress in the same protection domain as its book.
/// Results and request identities are owned by BookReadingAssistant.
final class BookTranslationTasks {
  const BookTranslationTasks(this.store);
  final BookStore store;

  static const _prefix = 'books_translation_tasks:';
  static String storageKey(Book book) => '$_prefix${book.id}';

  Future<Set<String>> publicBookIds() =>
      store.publicBookIdsWithMetadata(_prefix);

  Future<List<BookTranslationTask>> list(
    Book book,
    void Function() check,
  ) async {
    check();
    final raw = await store.readBookValue(book, storageKey(book));
    check();
    if (raw == null) return const [];
    if (raw is! List) throw const FormatException('翻译任务记录无效');
    return raw.map(BookTranslationTask.decode).toList()
      ..sort((a, b) => b.updated.compareTo(a.updated));
  }

  Future<BookTranslationTask> begin({
    required Book book,
    required List<BookChapter> chapters,
    required bool whole,
    required String provider,
    required String language,
    required void Function() check,
    String? glossaryRevision,
    String? promptRevision,
    String? displayVersion,
    String? sourceLanguage,
    BookTranslationDependencies dependencies =
        BookTranslationDependencies.empty,
  }) async {
    final target = language.trim();
    final source = BookAzureTranslationRequest.sourceCode(sourceLanguage);
    if (chapters.isEmpty ||
        !whole && chapters.length != 1 ||
        !_validText(provider, target) ||
        !_optionalDigest(glossaryRevision) ||
        !_optionalDigest(promptRevision) ||
        !_optionalDigest(displayVersion) ||
        source != null && displayVersion == null ||
        !dependencies.isEmpty && (!whole || displayVersion == null) ||
        (displayVersion != null && glossaryRevision == null)) {
      throw const FormatException('请选择有效的翻译范围或目标语言');
    }
    final id = versionTextDigest(
      jsonEncode([
        provider,
        target,
        whole,
        ...chapters.map((chapter) => chapter.id),
        if (glossaryRevision != null) ['glossary', glossaryRevision],
        if (promptRevision != null) ['promptTemplate', promptRevision],
        if (displayVersion != null) ['displayVersion', displayVersion],
        if (source != null) ['sourceLanguage', source],
        if (!dependencies.isEmpty)
          ['chapterDependencies', dependencies.identity],
      ]),
    );
    final task = await _update(
      book,
      check,
      id,
      (previous) => BookTranslationTask(
        id: id,
        providerId: provider,
        language: target,
        chapterId: whole ? null : chapters.single.id,
        chapterCount: chapters.length,
        completedChapters: displayVersion == null
            ? 0
            : previous?.completedChapters ?? 0,
        completed: false,
        updated: DateTime.now().millisecondsSinceEpoch,
        attempt: (previous?.attempt ?? 0) + 1,
        glossaryRevision: glossaryRevision,
        promptRevision: promptRevision,
        displayVersion: displayVersion,
        sourceLanguage: source,
        dependencies: dependencies,
      ),
    );
    return task!;
  }

  Future<void> track({
    required Book book,
    required List<BookChapter> chapters,
    required bool whole,
    required String provider,
    required String language,
    required void Function() check,
    required Stream<BookTranslationProgress> work,
    required void Function(BookTranslationProgress) report,
    String? glossaryRevision,
    String? promptRevision,
    String? displayVersion,
    String? sourceLanguage,
    BookTranslationDependencies dependencies =
        BookTranslationDependencies.empty,
    bool allowIncomplete = false,
    void Function(BookTranslationTask)? started,
  }) async {
    final task = await begin(
      book: book,
      chapters: chapters,
      whole: whole,
      provider: provider,
      language: language,
      check: check,
      glossaryRevision: glossaryRevision,
      promptRevision: promptRevision,
      displayVersion: displayVersion,
      sourceLanguage: sourceLanguage,
      dependencies: dependencies,
    );
    started?.call(task);
    var completed = 0;
    await for (final item in work) {
      check();
      if (item.block.index + 1 == item.block.total) {
        completed = item.chapterIndex + 1;
        await progress(book, task, completed, check);
      }
      check();
      report(item);
    }
    if (completed != task.chapterCount) {
      if (allowIncomplete) return;
      throw const FormatException('翻译任务尚有未完成的章节');
    }
    await progress(book, task, completed, check, complete: true);
  }

  Future<void> progress(
    Book book,
    BookTranslationTask task,
    int completedChapters,
    void Function() check, {
    bool complete = false,
  }) async {
    await _update(book, check, task.id, (previous) {
      if (previous == null ||
          previous.attempt != task.attempt ||
          previous.completed ||
          previous.completedChapters > completedChapters) {
        return null;
      }
      return BookTranslationTask(
        id: task.id,
        providerId: task.providerId,
        language: task.language,
        chapterId: task.chapterId,
        chapterCount: task.chapterCount,
        completedChapters: completedChapters,
        completed: complete,
        updated: DateTime.now().millisecondsSinceEpoch,
        attempt: task.attempt,
        glossaryRevision: task.glossaryRevision,
        promptRevision: task.promptRevision,
        displayVersion: task.displayVersion,
        sourceLanguage: task.sourceLanguage,
        dependencies: task.dependencies,
      );
    });
  }

  Future<BookTranslationTask?> _update(
    Book book,
    void Function() check,
    String id,
    BookTranslationTask? Function(BookTranslationTask?) change,
  ) => store.db.atomic(
    () async {
      final existing = await list(book, check);
      final task = change(
        existing.where((entry) => entry.id == id).firstOrNull,
      );
      if (task == null) return null;
      final updated = task.toJson();
      BookTranslationTask.decode(updated);
      await store.writeBookValue(book, storageKey(book), [
        updated,
        for (final item in existing)
          if (item.id != task.id) item.toJson(),
      ]);
      store.db.beforeCommit(check);
      return task;
    },
    tables: {'app_meta'},
    metadataDomains: {MetadataDomain.books},
  );
}

final _digest = RegExp(r'^[a-f0-9]{64}$');
bool _optionalDigest(Object? value) =>
    value == null || value is String && _digest.hasMatch(value);
final _provider = RegExp(r'^[a-zA-Z0-9._-]{1,96}$');
bool _validText(String provider, String language) =>
    _provider.hasMatch(provider) &&
    language.isNotEmpty &&
    language.length <= BookReadingAssistant.maxInputLength;
