import 'dart:io';
import 'package:flutter/services.dart';
import 'package:zero_player/features/books/data/aoaostar_book_catalog.dart';

/// Audit the migration input without bundling historical adult rules.
Future<AoaoStarBookCatalog> archiveBookCatalog() =>
    AoaoStarBookCatalog.load(bundle: _ArchiveBundle());

/// Windows integration tests have a host checkout. On devices these online
/// tests require the full profile, without packaging the historical archive.
Future<AoaoStarBookCatalog> nativeRuleTestCatalog() =>
    Platform.isWindows ? archiveBookCatalog() : AoaoStarBookCatalog.load();

class _ArchiveBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async {
    const root = String.fromEnvironment('PROJECT_ROOT', defaultValue: '.');
    final suffix = key.endsWith('.gz') ? '.gz' : '';
    return ByteData.sublistView(
      await File(
        '$root/assets/catalogs/books/legado/runtime.json$suffix',
      ).readAsBytes(),
    );
  }
}
