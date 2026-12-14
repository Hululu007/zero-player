import 'dart:convert';

import '../domain/book.dart';
import '../domain/book_adopted_translation_history.dart';
import '../domain/book_work_archive.dart';
import 'book_adopted_translation_store.dart';
import 'book_store.dart';
import 'book_work_archive_file.dart';

Future<List<ArchivedChapterTranslation>> writeArchivedTranslations(
  BookStore store,
  Book book,
  Iterable<ArchivedWorkBranch> branches,
  BookWorkArchiveWriter writer, {
  required bool recovered,
  required void Function() check,
  required void Function(String) requireText,
}) async {
  check();
  if (await store.isPrivateBook(book.id)) {
    throw const FormatException('私密作品不能保存到普通作品包');
  }
  final prefix = BookAdoptedTranslationStore.keyPrefix(book);
  final keys = await store.db.rows(
    'SELECT key FROM app_meta WHERE key GLOB ? ORDER BY key',
    ['$prefix*'],
  );
  check();
  if (keys.isEmpty) return const [];
  final chapters = {
    for (final item in _archiveTranslationChapters(branches))
      (recovered ? BookWorkArchive.recoveredChapter(book, item).id : item.id):
          item.id,
  };
  final records = <ArchivedChapterTranslation>[];
  for (final row in keys) {
    check();
    final key = row['key'] as String;
    if (key.substring(prefix.length).split(':')
        case [final localId, final source]
        when chapters.containsKey(localId) &&
            BookWorkArchive.hash.hasMatch(source)) {
      final translations = BookAdoptedTranslationStore.decodeHistories(
        await store.readBookValue(book, key),
        source,
      );
      check();
      if (translations.isEmpty) continue;
      _requireTranslationText(translations, requireText);
      final payload = await writer.store(
        jsonEncode(BookAdoptedTranslationStore.encodeHistories(translations)),
      );
      records.add((
        chapter: chapters[localId]!,
        source: source,
        payload: payload,
        hasRevisions: translations.any((item) => item.hasRevisions),
        hasOrigins: translations.any((item) => item.hasOrigins),
      ));
    }
  }
  return records;
}

Future<List<AdoptedTranslationHistory>> readArchivedTranslations(
  BookWorkArchiveReader reader,
  ArchivedChapterTranslation reference,
  void Function() check,
  void Function(String) requireText,
) async {
  check();
  final raw = jsonDecode(await reader.text(reference.payload));
  check();
  final records = BookAdoptedTranslationStore.decodeHistories(
    raw,
    reference.source,
  );
  if (records.isEmpty ||
      records.any((item) => item.hasRevisions) != reference.hasRevisions ||
      records.any((item) => item.hasOrigins) != reference.hasOrigins) {
    throw const FormatException('作品包译文正文无效');
  }
  _requireTranslationText(records, requireText);
  return records;
}

Future<void> restoreArchivedTranslations(
  BookStore store,
  Book book,
  BookWorkArchiveReader reader,
  void Function() check,
  void Function(String) requireText, {
  required bool apply,
}) async {
  if (reader.work.translations.isEmpty) return;
  final adopted = BookAdoptedTranslationStore(store);
  final chapters = {
    for (final item in _archiveTranslationChapters(reader.work.branches))
      item.id: BookWorkArchive.recoveredChapter(book, item),
  };
  for (final item in reader.work.translations) {
    final records = await readArchivedTranslations(
      reader,
      item,
      check,
      requireText,
    );
    if (apply) {
      await adopted.restore(
        book,
        chapters[item.chapter]!,
        item.source,
        records,
      );
    }
  }
}

Iterable<ArchivedWorkChapter> _archiveTranslationChapters(
  Iterable<ArchivedWorkBranch> branches,
) sync* {
  final catalogs = Set<List<ArchivedWorkChapter>>.identity();
  for (final branch in branches) {
    if (catalogs.add(branch.chapters)) yield* branch.chapters;
  }
}

void _requireTranslationText(
  List<AdoptedTranslationHistory> records,
  void Function(String) requireText,
) {
  for (final record in records) {
    for (final text in record.storedTexts) {
      requireText(text);
    }
  }
}
