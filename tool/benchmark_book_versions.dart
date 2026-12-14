import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:sqlite3/sqlite3.dart';
import 'package:zero_player/features/books/data/book_version_prototype.dart';

import '../test_support/book_version_fixture.dart';

/// Run serially with Flutter/platform work:
/// dart run tool/benchmark_book_versions.dart
/// Retains a fresh independent SQLite database and measured JSON for each run.
void main() {
  final root = Directory('build/phase-two-p0')..createSync(recursive: true);
  final output = root.createTempSync('versions-');
  final file = File('${output.path}/versions.sqlite');
  final fixture = BookVersionFixture();
  final memory = <String, Object>{'beforeOpen': _memory()};
  var db = sqlite3.open(file.path);
  try {
    final store = _store(db, fixture);
    final freezeWatch = Stopwatch()..start();
    store.freeze(BookVersionFixture.baseId, fixture.book, fixture.sources);
    freezeWatch.stop();
    store.fork('original', BookVersionFixture.baseId);
    final base = _storage(db, file);
    memory['afterBase'] = _memory();

    for (var i = 0; i < 100; i++) {
      store.fork(
        'empty-$i',
        BookVersionFixture.baseId,
        parentBranch: 'original',
      );
    }
    final empty = _storage(db, file);
    _require(empty['blockCount'] == base['blockCount'], '空分支复制了正文');
    _require(empty['bodyUtf8Bytes'] == base['bodyUtf8Bytes'], '空分支正文增量非零');
    memory['after100EmptyBranches'] = _memory();

    final provider = _SyntheticProvider();
    store.fork('working', BookVersionFixture.baseId, parentBranch: 'original');
    _adoptTwenty(store, fixture, provider);
    final edited = _storage(db, file);
    _require(_delta(edited, empty, 'blockCount') == 20, '修改块增量不等于20');
    memory['after20Edits'] = _memory();
    final branch = _deepFork(store);
    final deep = _storage(db, file);
    _require(deep['blockCount'] == edited['blockCount'], '深分支复制了正文');
    memory['after1000DeepForks'] = _memory();

    db.close();
    final reopenWatch = Stopwatch()..start();
    db = sqlite3.open(file.path);
    final reopened = _store(db, fixture);
    reopenWatch.stop();
    final beforeJumps = provider.calls;
    final timings = _locate(reopened, fixture, branch);
    _require(provider.calls == beforeJumps, '纯跳章发生生成调用');
    memory['afterLookups'] = _memory();
    final report = _report(
      fixture,
      provider,
      memory,
      base,
      empty,
      edited,
      deep,
      timings,
      freezeWatch.elapsedMicroseconds / 1000,
      reopenWatch.elapsedMicroseconds / 1000,
      beforeJumps,
    );
    final reportFile = File('${output.path}/measurement.json');
    reportFile.writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(report)}\n',
      flush: true,
    );
    stdout.writeln('P0 合成实验通过；证据：${reportFile.absolute.path}');
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(report));
  } finally {
    db.close();
  }
}

BookVersionPrototype _store(Database db, BookVersionFixture fixture) =>
    BookVersionPrototype(
      db,
      isPrivate: (_) => false,
      authorize: (book, chapter, evidence) {
        _require(book.id == fixture.book.id, '合成实验拒绝其他作品');
        _require(evidence == null, '合成实验不接入网络来源');
      },
      display: (_, _, texts) =>
          VersionDisplayText(texts, 'synthetic-policy-v1'),
    );

void _adoptTwenty(
  BookVersionPrototype store,
  BookVersionFixture fixture,
  _SyntheticProvider provider,
) {
  for (var i = 0; i < 20; i++) {
    final index = i == 19 ? BookVersionFixture.chapterCount - 1 : i * 487;
    final chapter = store.read('working', fixture.chapter(index).id);
    final paragraph = chapter.paragraphs[1];
    store.adopt(
      'working',
      'revision-$i',
      expectedHead: store.head('working'),
      edits: [
        VersionParagraphEdit(
          chapterId: chapter.chapterId,
          paragraphId: paragraph.id,
          expectedDigest: paragraph.sourceDigest!,
          expectedDisplayVersion: chapter.displayVersion,
          text: provider.generate(paragraph.text, i),
        ),
      ],
    );
  }
  _require(provider.calls == 20, '显式修改的假提供商调用数无效');
}

String _deepFork(BookVersionPrototype store) {
  var parent = 'working';
  for (var i = 0; i < 1000; i++) {
    final id = 'deep-$i';
    store.fork(id, BookVersionFixture.baseId, parentBranch: parent);
    parent = id;
  }
  return parent;
}

Map<String, Object> _locate(
  BookVersionPrototype store,
  BookVersionFixture fixture,
  String branch,
) {
  final lastId = fixture.chapter(BookVersionFixture.chapterCount - 1).id;
  final firstWatch = Stopwatch()..start();
  final first = store.read(branch, lastId);
  final displayVersion = first.displayVersion;
  firstWatch.stop();
  _require(first.paragraphs[1].text.endsWith('合成修改 19。'), '深分支末章覆盖未命中');
  _require(displayVersion.length == 64, '显示版本无效');

  final random = Random(20261127);
  final samples = <double>[];
  final deepLastSamples = <double>[];
  for (var i = 0; i < 1000; i++) {
    final index = random.nextInt(BookVersionFixture.chapterCount);
    final chapterId = fixture.chapter(index).id;
    final watch = Stopwatch()..start();
    final chapter = store.read(branch, chapterId);
    final digest = chapter.displayVersion;
    watch.stop();
    _require(chapter.chapterId == chapterId && digest.length == 64, '随机定位失败');
    samples.add(watch.elapsedMicroseconds / 1000);
    final lastWatch = Stopwatch()..start();
    final last = store.read(branch, lastId);
    final lastVersion = last.displayVersion;
    lastWatch.stop();
    _require(lastVersion == displayVersion, '重复末章定位版本变化');
    deepLastSamples.add(lastWatch.elapsedMicroseconds / 1000);
  }
  return {
    'firstLastChapterLookupMs': firstWatch.elapsedMicroseconds / 1000,
    'randomLookup': _latency(samples),
    'deepLastChapterLookup': _latency(deepLastSamples),
    'candidateP95TargetMs': 300,
    'candidateTargetMet': (_latency(samples)['p95Ms']! as double) <= 300,
    'measuredOperation':
        'read + source/authorization + block digest + displayVersion',
  };
}

Map<String, Object> _storage(Database db, File file) {
  final blocks = db
      .select(
        'SELECT COUNT(*) AS count,COALESCE(SUM(length(CAST(body AS BLOB))),0) '
        'AS bytes FROM blocks',
      )
      .single;
  final objects = db.select(
    "SELECT name,type FROM sqlite_master WHERE type IN ('table','index')",
  );
  final result = <String, Object>{
    'blocksTableSql':
        db
                .select("SELECT sql FROM sqlite_master WHERE name='blocks'")
                .single['sql']
            as String,
    'blockCount': blocks['count'] as int,
    'bodyUtf8Bytes': blocks['bytes'] as int,
    'databaseFileBytes': file.lengthSync(),
    'databasePageBytes': _pragma(db, 'page_count') * _pragma(db, 'page_size'),
    'freelistPages': _pragma(db, 'freelist_count'),
    for (final table in [
      'bases',
      'chapters',
      'paragraphs',
      'branches',
      'revisions',
      'patches',
    ])
      '${table}Rows':
          db.select('SELECT COUNT(*) AS n FROM $table').single['n'] as int,
  };
  try {
    final pages = db.select(
      'SELECT name,SUM(pgsize) AS bytes FROM dbstat GROUP BY name',
    );
    final sizes = {for (final row in pages) row['name']: row['bytes'] as int};
    result['dbstatObjectBytes'] = sizes;
    final indexBytes = objects
        .where((object) => object['type'] == 'index')
        .fold<int>(0, (sum, object) => sum + (sizes[object['name']] ?? 0));
    final tableBytes = objects
        .where((object) => object['type'] == 'table')
        .fold<int>(0, (sum, object) => sum + (sizes[object['name']] ?? 0));
    result['tablePageBytes'] = tableBytes;
    result['separateIndexPageBytes'] = indexBytes;
    result['unclassifiedPageBytes'] =
        (result['databasePageBytes']! as int) - tableBytes - indexBytes;
    result['indexMeasurement'] =
        'dbstat allocated pages; WITHOUT ROWID primary keys are in table pages';
  } on SqliteException catch (error) {
    result['indexMeasurement'] = 'dbstat unavailable: ${error.message}';
  }
  return result;
}

Map<String, Object> _report(
  BookVersionFixture fixture,
  _SyntheticProvider provider,
  Map<String, Object> memory,
  Map<String, Object> base,
  Map<String, Object> empty,
  Map<String, Object> edited,
  Map<String, Object> deep,
  Map<String, Object> timings,
  double freezeMs,
  double reopenMs,
  int callsBeforeJumps,
) => {
  'schemaVersion': 1,
  'measuredAtUtc': DateTime.now().toUtc().toIso8601String(),
  'runtime': Platform.version,
  'os': Platform.operatingSystemVersion,
  'fixture': fixture.sizeSummary(),
  'storage': {
    'base': base,
    'after100EmptyBranches': empty,
    'emptyBranchBlockDelta': _delta(empty, base, 'blockCount'),
    'emptyBranchBodyByteDelta': _delta(empty, base, 'bodyUtf8Bytes'),
    'after20ParagraphEdits': edited,
    'editBlockDelta': _delta(edited, empty, 'blockCount'),
    'editBodyByteDelta': _delta(edited, empty, 'bodyUtf8Bytes'),
    'after1000DeepForks': deep,
    'deepForkBlockDelta': _delta(deep, edited, 'blockCount'),
  },
  'memoryBytes': memory,
  'freezeMs': freezeMs,
  'reopenMs': reopenMs,
  'lookup': timings,
  'provider': {
    'kind': 'deterministic in-process fake; no network or paid model',
    'explicitEditCalls': callsBeforeJumps,
    'callsAfterLookups': provider.calls,
    'pureJumpGenerationCallDelta': provider.calls - callsBeforeJumps,
    'remoteCalls': 0,
  },
  'limitations': [
    'One local Dart JIT run; OS file cache was not flushed. First lookup is '
        'after DB close/reopen, not a cold machine start.',
    'RSS/maxRSS are process-wide runtime+SQLite values, not isolated retained '
        'heap or device memory estimates.',
    '1000 chained empty forks flatten to one immutable head with 20 revisions; '
        'this does not measure a 1000-revision overlay chain.',
    'No layout, UI, device, real provider or private-vault performance measured.',
    'Provider count belongs to the experiment harness; read has no generation '
        'interface. Only explicit adoption preparation invokes the fake.',
    'Index values are allocated separate index pages, excluding keys embedded '
        'in WITHOUT ROWID tables; file bytes include SQLite allocation slack.',
  ],
};

Map<String, Object> _latency(List<double> samples) {
  final sorted = samples.toList()..sort();
  return {
    'samples': sorted.length,
    'p50Ms': sorted[(sorted.length * .50).ceil() - 1],
    'p95Ms': sorted[(sorted.length * .95).ceil() - 1],
    'maximumMs': sorted.last,
  };
}

Map<String, int> _memory() => {
  'currentRss': ProcessInfo.currentRss,
  'maxRss': ProcessInfo.maxRss,
};

int _pragma(Database db, String name) =>
    db.select('PRAGMA $name').single.values.first as int;

int _delta(Map<String, Object> after, Map<String, Object> before, String key) =>
    (after[key]! as int) - (before[key]! as int);

void _require(bool condition, String message) {
  if (!condition) throw StateError(message);
}

final class _SyntheticProvider {
  var calls = 0;
  String generate(String text, int scene) {
    calls++;
    return '$text\n合成修改 $scene。';
  }
}
