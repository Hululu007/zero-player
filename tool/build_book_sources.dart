// Build the offline audit snapshot. Only build_channel_resources.dart may
// export filtered rules or generate application profiles.
// No embedded source expressions, URLs or publisher scripts are executed.
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_source_risk.dart';

const _root = 'assets/catalogs/books';
const _catalog = '$_root/legado';
const _ledger =
    'test_support/book_source_audit/legado-source-ledger-20261115.json';
const _hosts = 'lib/features/books/domain/book_source_observed_hosts.dart';
const _pretty = JsonEncoder.withIndent('  ');

dynamic _json(String path) => jsonDecode(File(path).readAsStringSync());

void main(List<String> args) {
  if (args.isNotEmpty && (args.length != 1 || args.single != '--check')) {
    throw ArgumentError('Use --check to verify without writing.');
  }
  final manifest = _json('$_catalog/manifest.json') as Map;
  final archive = File('$_catalog/catalog.json.bz2').readAsBytesSync();
  final digest = sha256.convert(archive).toString();
  if (manifest['archiveSha256'] != digest) {
    throw const FormatException('Original archive hash mismatch');
  }
  final data =
      jsonDecode(utf8.decode(BZip2Decoder().decodeBytes(archive))) as Map;
  final rows = data['records'] as List;
  final packs = (manifest['packs'] as List).cast<Map>();
  final refs = <String, List<int>>{};
  for (final pack in packs) {
    final id = pack['id'] as String;
    refs[id] = (data['packs'][id] as List).cast<int>();
    if (refs[id]!.length != pack['count']) {
      throw FormatException('Invalid pack $id');
    }
  }
  final exclusions = _json('tool/book_source_exclusions.json') as Map;
  final withheld = <String>{
    ...(exclusions['unavailableHosts'] as List).cast<String>(),
    ...(exclusions['withheldHosts'] as List).cast<String>(),
  };
  bool include(BookSource source) =>
      !withheld.contains(source.endpoint.host) &&
      !quarantinedBookSource(source) &&
      !source.mediaHosts.any(
        (host) => quarantinedBookHost(host) || withheld.contains(host),
      );

  final verified =
      [
            ...(_json('$_root/verified.json') as List).cast<Map>(),
            ...(_json('$_root/website-sources.json') as List).cast<Map>(),
            for (final row
                in _json('$_root/reviewed-domain-updates.json')['updates']
                    as List)
              row['source'] as Map,
          ]
          .map((row) => BookSource.fromJson(row, builtin: true))
          .where((s) => s.kind == BookKind.text)
          .toList();
  for (final source in verified) {
    if (!include(source)) {
      throw StateError('Review built-in ${source.endpoint.host}');
    }
  }

  final observed = _observedHosts(digest)
    ..addAll(verified.map((s) => s.endpoint.host));
  observed.removeAll(withheld);
  observed.removeAll((exclusions['pendingHosts'] as List).cast<String>());
  final outputs = <String, List<int>>{};
  final parsed = parseBookSourceRecords(
    refs.values.expand((indices) => indices.map((i) => rows[i])),
  );
  // Deduplicate before filtering. A rejected latest version must not silently
  // reinstall its predecessor. Keep merged adult evidence even for single packs.
  final selected = {for (final s in parsed.sources.where(include)) s.id: s};
  final records = <Map<String, Object?>>[];
  final positions = <String, int>{};
  int index(BookSource source) {
    final row = source.toJson();
    if (selected[source.id]!.adultEvidence) row['adultEvidence'] = true;
    return positions.putIfAbsent(jsonEncode(row), () {
      records.add(row);
      return records.length - 1;
    });
  }

  final all = selected.values.map(index).toList();
  final membership = <String, List<int>>{};
  for (final entry in refs.entries) {
    final candidates = parseBookSourceRecords(entry.value.map((i) => rows[i]));
    membership[entry.key] = [
      for (final s in candidates.sources)
        if (selected.containsKey(s.id) && include(s)) index(s),
    ];
  }
  final runtime = gzip.encode(
    utf8.encode(
      jsonEncode({'records': records, 'all': all, 'packs': membership}),
    ),
  );
  outputs['$_catalog/runtime.json.gz'] = runtime;
  final info = {
    'repository': manifest['repository'],
    'revision': manifest['revision'],
    'upstreamSha256': digest,
    'archiveSha256': sha256.convert(runtime).toString(),
    'records': all.length,
    'packs': [
      for (final p in packs)
        {
          'id': p['id'],
          'name': p['name'],
          'count': membership[p['id']]!.length,
        },
    ],
  };
  outputs['$_catalog/runtime.json'] = utf8.encode('${_pretty.convert(info)}\n');
  final external = {
    for (final s in selected.values)
      if (s.kind == BookKind.text) s.id: s,
    for (final s in verified) s.id: s,
  };
  final used = {for (final s in external.values) s.endpoint.host};
  final hosts = observed.intersection(used).toList()..sort();
  outputs[_hosts] = utf8.encode(
    [
      '// Generated by tool/build_book_sources.dart. For browsing, never authorization.',
      'const observedBookHosts = <String>{',
      for (final host in hosts) "  '$host',",
      '};',
      '',
    ].join('\n'),
  );
  for (final entry in outputs.entries) {
    final file = File(entry.key);
    if (args.isEmpty) {
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(entry.value);
    } else if (!file.existsSync() ||
        sha256.convert(file.readAsBytesSync()) != sha256.convert(entry.value)) {
      stderr.writeln('Stale output: ${entry.key}');
      exitCode = 1;
    }
  }
  stdout.writeln(_pretty.convert(info));
}

Set<String> _observedHosts(String digest) {
  final ledger = _json(_ledger) as Map;
  if (ledger['input_sha256']['$_catalog/catalog.json.bz2'] != digest) {
    throw const FormatException('Review the new archive before rebuilding');
  }
  final observed = <String>{};
  final uncertain = <String>{};
  for (final row in (ledger['sources'] as List).cast<Map>()) {
    final host = row['endpoint_host'] as String;
    final clues = row['review_clues'] as Map;
    if (clues['amsi_detection_recorded'] == true ||
        clues['community_exact_endpoint_current_selected_raw'] == true ||
        clues['community_listed_parent_of_endpoint_current_selected_raw'] ==
            true ||
        clues['gambling_text_clue_recorded'] == true) {
      uncertain.add(host);
    }
    final samples = (row['network_observations'] as List).cast<Map>();
    if (samples.any((s) => s['http_status'] == 200 && s['method'] == 'GET')) {
      observed.add(host);
    }
  }
  return observed.difference(uncertain);
}
