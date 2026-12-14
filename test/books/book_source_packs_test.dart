import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import '../../test_support/archive_book_catalog.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_source_category.dart';
import 'package:zero_player/features/books/domain/book_source_risk.dart';
import 'package:zero_player/features/books/domain/bundled_book_policy.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('only the curated runtime snapshot is bundled', () async {
    final assets = (await AssetManifest.loadFromAssetBundle(
      rootBundle,
    )).listAssets();
    expect(
      assets.where((a) => a.startsWith('assets/catalogs/books/legado/')),
      isEmpty,
    );
    expect(
      assets,
      containsAll([
        'assets/channels/green.runtime.json',
        'assets/channels/green.runtime.json.gz',
      ]),
    );
    expect(
      assets.any(
        (a) =>
            a.contains('book_source_exclusions') ||
            a.startsWith('resources/book_sources/'),
      ),
      isFalse,
    );
  });

  test(
    'module exports have disjoint identities and exclude restricted rules',
    () async {
      final exclusions =
          jsonDecode(
                await File('tool/book_source_exclusions.json').readAsString(),
              )
              as Map;
      final withheld = {
        ...exclusions['unavailableHosts'] as List,
        ...exclusions['withheldHosts'] as List,
      };
      final catalog = await archiveBookCatalog();
      final all = (await catalog.read()).sources;
      final ids = <String>{};
      void check(BookSource source) {
        expect(quarantinedBookSource(source), isFalse, reason: source.id);
        expect(
          [source.endpoint.host, ...source.mediaHosts].any(withheld.contains),
          isFalse,
          reason: source.id,
        );
      }

      for (final source in all) {
        check(source);
      }
      const modules = {
        BookKind.text: 'novels',
        BookKind.audio: 'audiobooks',
        BookKind.comic: 'comics',
      };
      for (final entry in modules.entries) {
        final pack = await readBookSourceFile(
          'resources/channels/${entry.value}/sources.zip',
        );
        expect(pack.duplicates + pack.rejected, 0);
        expect(pack.sources, isNotEmpty);
        for (final source in pack.sources) {
          check(source);
          expect(source.kind, entry.key);
          expect(source.builtin, isFalse);
          expect(ids.add(source.id), isTrue, reason: source.id);
          expect(distributableBookSource(source), isTrue, reason: source.id);
        }
      }
      final excluded = all
          .where((s) => !distributableBookSource(s))
          .map((s) => s.id)
          .toSet();
      expect(excluded, isNotEmpty);
      expect(ids.intersection(excluded), isEmpty);
      final profile =
          jsonDecode(
                utf8.decode(
                  gzip.decode(
                    await File(
                      'assets/channels/green.runtime.json.gz',
                    ).readAsBytes(),
                  ),
                ),
              )
              as Map;
      expect(
        ids,
        containsAll(
          (profile['records'] as List).cast<Map>().map(
            (r) => BookSource.fromJson(r).id,
          ),
        ),
      );
    },
  );

  test('a mixed discovery label is a grouping hint, not a publisher ban', () {
    BookSource sample(String title) => BookSource.fromJson({
      'name': '综合阅读',
      'url': 'https://mixed.example/',
      'kind': 'text',
      'format': 'feed',
      'discoveryCategories': [
        {'title': title, 'url': '/books'},
      ],
    });
    final mixed = sample('高辣小说');
    expect(bookSourceCategory(mixed), BookSourceCategory.sensitive);
    expect(adultBookSource(mixed), isFalse);
    expect(bookSourceCategory(sample('青春言情')), BookSourceCategory.pending);
  });
}
