part of 'book_store.dart';

enum EditionReadingRecord { position, annotations, marks }

String editionReadingKey(Book book, String scope, EditionReadingRecord record) {
  if (!_editionScopePattern.hasMatch(scope)) {
    throw const FormatException('阅读版本标识无效');
  }
  return 'books_variants:${book.id}:reading:$scope:${record.name}';
}

final _editionScopePattern = RegExp(r'^[a-f0-9]{64}$');

extension BookStoreEditionReading on BookStore {
  Future<({String chapterId, double fraction, int? offset})?> editionPosition(
    Book book,
    String scope,
  ) async {
    final raw = await readBookValue(
      book,
      editionReadingKey(book, scope, EditionReadingRecord.position),
    );
    if (raw case {
      'chapter': final String chapter,
      'fraction': final num f,
    } when f.isFinite) {
      final offset = raw['offset'];
      return (
        chapterId: chapter,
        fraction: f.toDouble().clamp(0.0, 1.0),
        offset: offset is int && offset >= 0 ? offset : null,
      );
    }
    return null;
  }

  Future<void> _saveEditionPosition(
    Book book,
    BookChapter chapter,
    double fraction,
    int? offset,
    String scope,
    bool Function()? allowed,
  ) async {
    if (!fraction.isFinite || allowed?.call() == false) return;
    await db.atomic(
      () async {
        db.beforeCommit(() => _requireReadingWrite(allowed));
        await writeBookValue(
          book,
          editionReadingKey(book, scope, EditionReadingRecord.position),
          {
            'chapter': chapter.id,
            'fraction': fraction.clamp(0.0, 1.0),
            'offset': offset,
          },
        );
      },
      tables: {'app_meta'},
      metadataDomains: {MetadataDomain.books},
    );
  }
}

void _requireReadingWrite(bool Function()? allowed) {
  if (allowed?.call() == false) {
    throw const FormatException('当前内容策略限制访问');
  }
}
