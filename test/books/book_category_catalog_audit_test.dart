import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/core/persistence/installation_metadata.dart';
import 'package:zero_player/features/books/application/book_category_policy.dart';
import 'package:zero_player/features/books/data/book_import.dart';

// This is a bounded lexical audit of the selected bundled sources' saved
// static discovery labels. It does not fetch pages, execute discovery scripts,
// inspect user data, or establish that an unmatched source is safe. Keywords
// only select labels for review; a match alone is not an adult classification.
final _reviewTerms = RegExp(
  r'色情|情色|成人|肉文|肉漫|黄文|黄漫|黃文|黃漫|春宫|春宮|黄片|黃片|无码|無碼|'
  r'限制级|限制級|高\s*h|h\s*(?:文|小说|小說|漫)|情欲|情慾|hentai|nsfw|porn|'
  r'18\s*[+禁]|十八禁|r\s*18|强奸|強姦|性[爱愛]|自慰|乱伦|亂倫|艳情|豔情|'
  r'卖淫|賣淫|色欲|色慾|性爱|媚药|媚藥|淫乱|淫亂|禁忌之恋|禁忌之戀|群交|性奴|'
  r'bdsm|sm调教|sm調教',
  caseSensitive: false,
);

const _po18Id =
    '870b827acc3fd539dfef41d0a83dacf6699922b14f7ee3145abdc51de54d3f1c';
const _po18Restricted = {'不限·高H', '連載·高H', '完結·高H'};

// These matches are deliberately not inferred to be adult: two are ambiguous
// romance labels, while the third describes general adult education.
const _ambiguousOrOrdinary = <(String, String)>{
  ('2cd3bfc71dd8519440c0a5ef5881d1440870635e167ab843df8680ddffe92fc4', '禁忌之恋'),
  ('a8ab7fbe1df5ba8cbf622958009ec4be6145e217194cb0d897b1d543d0bd6d32', '禁忌之恋'),
  ('f0a6c5facb5c7d6d48154f9b1ebe05dbf89149a3e25c5c6e278123a7c79100ce', '成人教育'),
};

// The historical snapshot predates annotated host labels and dedicated
// search services. Keep its assertions and audit both current import modes.
const _education = (
  'ec59a27ad8a29a040924394d7ebbadb0618633c586dbd3b2563c953b4d6248df',
  '成人教育',
);
const _restrictedSource =
    '07ecca4dedcee2b67975e0452b0b474c4380064c918adc3ff13d2a1212465efc';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'bounded static category review uses the actual content policy offline',
    () async {
      final tempBase = await Directory.systemTemp.resolveSymbolicLinks();
      final root = await Directory.systemTemp.createTemp(
        'book-category-catalog-audit-',
      );
      final originalRoot = await root.resolveSymbolicLinks();
      final services = AppServices.scoped(root, AppDatabase.memory());
      var requests = 0;
      try {
        await HttpOverrides.runZoned(() async {
          await services.db.write(
            'INSERT OR REPLACE INTO app_meta(key,value) VALUES(?,?)',
            [installationAccessKey, upgradedInstallationAccess],
          );
          await services.settings.load();
          await services.supervision.load();
          await services.books.ensureSourceRiskLoaded();
          expect(services.contentPolicy.filterAdult, isTrue);
          await _verifyCatalog(services);
          expect(requests, 0);
        }, createHttpClient: (_) => _NoNetwork(() => requests++));
      } finally {
        try {
          await services.close();
        } finally {
          final actualRoot = await root.resolveSymbolicLinks();
          if (path.normalize(actualRoot).toLowerCase() !=
                  path.normalize(originalRoot).toLowerCase() ||
              path.normalize(path.dirname(actualRoot)).toLowerCase() !=
                  path.normalize(tempBase).toLowerCase() ||
              !path
                  .basename(actualRoot)
                  .startsWith('book-category-catalog-audit-')) {
            throw StateError(
              'Temporary audit directory escaped its expected parent',
            );
          }
          await root.delete(recursive: true);
        }
      }
    },
  );
}

Future<void> _verifyCatalog(AppServices services) async {
  final bytes = await File(
    'assets/catalogs/books/legado/catalog.json.bz2',
  ).readAsBytes();
  final catalog =
      jsonDecode(utf8.decode(BZip2Decoder().decodeBytes(bytes))) as Map;
  final records = catalog['records'] as List;
  final packs = catalog['packs'] as Map;
  final manifest =
      jsonDecode(
            await File(
              'assets/catalogs/books/legado/manifest.json',
            ).readAsString(),
          )
          as Map;
  final packed = [
    for (final pack in manifest['packs'] as List)
      for (final index in packs[pack['id']] as List) records[index as int],
  ];
  final ledger =
      jsonDecode(
            await File(
              'test_support/book_source_audit/legado-source-ledger-20261115.json',
            ).readAsString(),
          )
          as Map;
  final byId = <String, Map>{
    for (final row in ledger['sources'] as List)
      (row as Map)['source_id'] as String: row,
  };
  final imported = parseBookSourceRecords([
    for (final entry in byId.values)
      records[entry['selected_record_index'] as int],
  ]);
  expect(imported.sources.length, 2139);
  expect(
    imported.sources.map((source) => source.id).toSet(),
    byId.keys.toSet(),
  );

  _checkLabels(
    services,
    imported,
    byId,
    categories: 44109,
    candidates: 136,
    ordinary: _ambiguousOrOrdinary,
  );

  for (final staged in [false, true]) {
    final current = parseBookSourceRecords(packed, stageSearchSites: staged);
    final ids = current.sources.map((s) => s.id).toSet();
    expect(ids, containsAll(byId.keys));
    final added = ids.difference(byId.keys.toSet()).toList()..sort();
    final files = current.sources
        .where((source) => source.legado?.webFile == true)
        .toList();
    final fileIds = files.map((source) => source.id).toSet();
    final indexed = files
        .where((s) => s.legado!.fileIndex)
        .map((s) => s.id)
        .toSet();
    expect(indexed, hasLength(6));
    expect(fileIds.difference(indexed), hasLength(staged ? 18 : 17));
    expect(added, containsAll(fileIds));
    for (final source in files) {
      expect(source.hasLegadoDownloads, isTrue);
      expect(source.needsScriptReview, isTrue);
    }
    final existing = added.where((id) => !fileIds.contains(id)).toList();
    expect(existing, hasLength(staged ? 181 : 92));
    // Pin the added source IDs independently so one replacement cannot
    // silently pass by keeping the same source/category counts.
    expect(
      sha256.convert(utf8.encode(jsonEncode(existing))).toString(),
      staged
          ? '9dd48bda496addef378c8f427d0e7597859b6237aa48627ad51b3caaaa66ff46'
          : 'e19f4b5fcdac3455f5383f49586a132785b51a7854e17b006e4ec1af3d895a6e',
    );
    expect(
      sha256
          .convert(
            utf8.encode(
              jsonEncode(added.where((id) => !indexed.contains(id)).toList()),
            ),
          )
          .toString(),
      staged
          ? '9873200813d48c22532227341db6f47602c58dc3d82a9c4002be3e516861c619'
          : 'e96e6c00dd24a423baae189a7a50382aeae1af7836d1b6212386fc330f4632f8',
    );
    expect(
      sha256.convert(utf8.encode(jsonEncode(added))).toString(),
      staged
          ? 'd8ba2a1ab099d3827e759ce30d83b46981353c5d902669c435450a0c311e8e9a'
          : 'f5136cddc90f4aa9667d8b97f315a23d0ab56175a8680c283bbd08450733b23f',
    );
    expect(parseBookSourceRecord(records[2251]).id, _education.$1);
    if (staged) {
      final restricted = parseBookSourceRecord(
        records[4186],
        stageSearchSites: true,
      );
      expect(restricted.id, _restrictedSource);
      expect(restricted.needsScriptReview, isTrue);
      expect(services.books.sourceAllowed(restricted), isFalse);
    }
    _checkLabels(
      services,
      current,
      byId,
      categories: staged ? 49696 : 47067,
      candidates: staged ? 141 : 137,
      ordinary: {..._ambiguousOrOrdinary, _education},
      restrictedMatches: staged ? 4 : 0,
    );
  }
}

void _checkLabels(
  AppServices services,
  BookSourceImport imported,
  Map<String, Map> byId, {
  required int categories,
  required int candidates,
  required Set<(String, String)> ordinary,
  int restrictedMatches = 0,
}) {
  var categoryCount = 0;
  var restrictedCount = 0;
  var candidateCount = 0;
  var po18Matches = 0;
  final exceptionsSeen = <(String, String)>{};
  final unexpected = <(String, int, String)>[];
  for (final source in imported.sources) {
    final sourceAllowed = services.books.sourceAllowed(source);
    final categories = [
      ...?source.legado?.categories,
      ...source.discoveryCategories,
    ];
    categoryCount += categories.length;
    for (final category in categories) {
      if (!_reviewTerms.hasMatch('${category.title} ${category.group}')) {
        continue;
      }
      candidateCount++;
      final allowed = bookCategoryAllowed(services.contentPolicy, category);
      final key = (source.id, category.title);
      if (source.id == _restrictedSource) {
        restrictedCount++;
        expect(sourceAllowed, isFalse);
        expect(allowed, isFalse);
      }
      if (ordinary.contains(key)) {
        exceptionsSeen.add(key);
        expect(allowed, isTrue, reason: 'ordinary or ambiguous catalog label');
      }
      if (source.id == _po18Id && _po18Restricted.contains(category.title)) {
        po18Matches++;
        expect(allowed, isFalse, reason: 'explicit mixed catalog label');
      }
      if (sourceAllowed && allowed && !ordinary.contains(key)) {
        unexpected.add((
          source.id,
          byId[source.id]?['selected_record_index'] as int? ?? -1,
          category.title,
        ));
      }
    }
  }
  expect(categoryCount, categories);
  expect(candidateCount, candidates);
  expect(restrictedCount, restrictedMatches);
  expect(po18Matches, 3);
  expect(exceptionsSeen, ordinary);
  if (unexpected.isNotEmpty) {
    final first = unexpected.first;
    fail(
      'Unreviewed category: source ${first.$1}, record ${first.$2}, '
      'label ${first.$3}; total ${unexpected.length}.',
    );
  }
}

final class _NoNetwork implements HttpClient {
  _NoNetwork(this.record);
  final void Function() record;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri uri) {
    record();
    throw StateError('Network is disabled for this offline audit');
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.isSetter) return null;
    return super.noSuchMethod(invocation);
  }
}
