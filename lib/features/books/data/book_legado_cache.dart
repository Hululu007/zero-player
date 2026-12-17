import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../../core/network/cancellation_token.dart';
import '../../../core/persistence/app_database.dart';
import '../domain/book.dart';
import 'book_download_evidence.dart';
import 'book_site_revision.dart';
import 'legado/legado_cache.dart';

/// A local slot outside the backup domains. Script keys are always data,
/// never file paths, SQL fragments or user metadata keys.
final class BookLegadoCache implements LegadoCacheStorage {
  BookLegadoCache(this.db, BookSource source, String policy)
    : id = source.id,
      stamp =
          '${bookDownloadSourceFingerprint(source)}:${sha256.convert(utf8.encode(policy))}';
  final AppDatabase db;
  final String id, stamp;
  String? _revision;
  String get _key => 'legado_cache_v1:$id';

  @override
  Future<String?> load() async {
    _revision = await BookSiteRevisions(db).get(id);
    if (_revision == null) return null;
    final records = await db.rows(
      'SELECT value FROM app_meta WHERE key=? AND length(value)<=1048576',
      [_key],
    );
    if (records.isEmpty) return null;
    try {
      final value = jsonDecode(records.first['value'] as String);
      if (value case [String revision, String fingerprint, Map data]) {
        if (revision == _revision && fingerprint == stamp) {
          return jsonEncode(data);
        }
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  @override
  Future<void> save(String data, void Function() check) async {
    final revision = _revision;
    if (revision == null) return;
    await db.transaction(() async {
      if (await BookSiteRevisions(db).get(id) != revision) {
        throw const RequestCancelled();
      }
      check();
      if (data == '{}') {
        await db.customStatement('DELETE FROM app_meta WHERE key=?', [_key]);
      } else {
        final value = jsonEncode([revision, stamp, jsonDecode(data)]);
        if (value.length > 1024 * 1024) throw const FormatException('书源缓存超出限制');
        await db.customStatement(
          'INSERT OR REPLACE INTO app_meta(key,value) VALUES(?,?)',
          [_key, value],
        );
        await db.customStatement(
          "DELETE FROM app_meta WHERE rowid IN (SELECT rowid FROM app_meta WHERE key GLOB 'legado_cache_v1:*' ORDER BY rowid DESC LIMIT -1 OFFSET 32)",
        );
      }
      db.beforeCommit(check);
    });
  }
}
