part of 'audit_book_source_ledger.dart';

final class _EvidenceIndex {
  final network = <String, List<HostObservation>>{};
  final amsi = <String, List<HostObservation>>{};
  final registry = <String, List<HostObservation>>{};

  void add(
    Map<String, List<HostObservation>> destination,
    String host,
    Set<String> ids,
    Set<int> indices,
    Map<String, Object?> value,
  ) {
    if (host.isEmpty || (ids.isEmpty && indices.isEmpty)) return;
    destination
        .putIfAbsent(host, () => [])
        .add(HostObservation(host, ids, indices, value));
  }
}

void _addHead(_EvidenceIndex index, String file, Map row, {Map? measurement}) {
  final host = row['host'] as String;
  final observed = measurement ?? row;
  final ids = _ids(row['selected_source_ids']);
  final indices = _indices(row['record_indices']);
  final path = (row['path'] as String?) ?? '/';
  final head = Map.of(observed)..remove('sample');
  index.add(
    index.network,
    host,
    ids,
    indices,
    networkObservation(evidence: file, method: 'HEAD', path: path, row: head),
  );
  final sample = observed['sample'];
  if (sample is Map) {
    index.add(
      index.network,
      host,
      ids,
      indices,
      networkObservation(
        evidence: file,
        method: 'GET',
        path: path,
        row: {...sample, 'sample': sample},
      ),
    );
  }
}

void _addGet(
  _EvidenceIndex index,
  String file,
  Map row,
  Set<String> ids,
  Set<int> indices, {
  String path = '/',
  bool includeAmsi = false,
}) {
  final host = row['host'] as String;
  index.add(
    index.network,
    host,
    ids,
    indices,
    networkObservation(evidence: file, method: 'GET', path: path, row: row),
  );
  if (includeAmsi) {
    index.add(index.amsi, host, ids, indices, _amsiObservation(file, row));
  }
}

_EvidenceIndex _readEvidence(Map<String, Map> data) {
  final index = _EvidenceIndex();
  _addRootChecks(index, data);
  _addLaterHeadChecks(index, data[_laterHead]!);
  _addWooHomeChecks(index, data[_wooHome]!);
  _addRecoveredAmsi(index, data[_recoveredAmsi]!, data[_laterHead]!);
  _addAmsiRechecks(index, data);
  _addIqiyiChecks(index, data[_iqiyi]!);
  _addTargetedChecks(index, data);
  _addRegistryChecks(index, data[_registry]!);
  return index;
}

void _addRecoveredAmsi(_EvidenceIndex index, Map evidence, Map headEvidence) {
  final heads = {
    for (final row in (headEvidence['results'] as List).cast<Map>())
      row['host']: row,
  };
  final samples = (evidence['results'] as List).cast<Map>();
  if (samples.length != 40 ||
      samples.map((r) => r['host']).toSet().length != 40) {
    throw const FormatException('recovered AMSI host coverage mismatch');
  }
  for (final sample in samples) {
    final head = heads[sample['host']];
    final ids = _ids(sample['selected_source_ids']);
    final expectedIds = head == null
        ? <String>{}
        : {
            for (final row in (head['selected_sources'] as List).cast<Map>())
              row['source_id'] as String,
          };
    if (head == null ||
        (head['latest_head'] as Map)['http_status'] != 200 ||
        ids.length != expectedIds.length ||
        !ids.containsAll(expectedIds) ||
        jsonEncode(sample['record_indices']) !=
            jsonEncode(head['record_indices'])) {
      throw const FormatException('recovered AMSI source association mismatch');
    }
    _addGet(index, _recoveredAmsi, sample, ids, {}, includeAmsi: true);
  }
}

void _addLaterHeadChecks(_EvidenceIndex index, Map evidence) {
  for (final row in (evidence['results'] as List).cast<Map>()) {
    final host = row['host'] as String;
    final head = row['latest_head'] as Map;
    final dns = row['dns'] as Map;
    for (final source in (row['selected_sources'] as List).cast<Map>()) {
      final id = source['source_id'] as String;
      final selectedIndex = source['record_index'] as int;
      final identity = {'historical_selected_record_index': selectedIndex};
      index.add(
        index.network,
        host,
        {id},
        {},
        {
          ...networkObservation(
            evidence: _laterHead,
            method: 'HEAD',
            path: '/',
            row: head,
          ),
          ...identity,
          'recorded_classification': head['classification'],
          'redirect_category': head['redirect_category'],
          'redirect_followed': false,
          'readability_verified': null,
          'site_security_verified': null,
        },
      );
      index.add(
        index.registry,
        host,
        {id},
        {},
        {
          'evidence': _laterHead,
          'observation_kind': 'later_native_dns_exact_endpoint_host',
          'queried_host': host,
          ...identity,
          'verdict': dns['verdict'],
          'observations': dns['observations'],
          'permanent_failure_inferred': null,
        },
      );
    }
  }
}

void _addWooHomeChecks(_EvidenceIndex index, Map evidence) {
  final host = evidence['host'] as String;
  for (final source in (evidence['selected_sources'] as List).cast<Map>()) {
    for (final sample in (evidence['observations'] as List).cast<Map>()) {
      final meta = sample['metadata'] as Map;
      index.add(
        index.network,
        host,
        {source['source_id'] as String},
        {},
        {
          ...networkObservation(
            evidence: _wooHome,
            method: 'GET',
            path: '/',
            row: {
              'observed_at': sample['observed_at_utc'],
              'http_status': sample['http_status'],
              'sample_bytes': sample['sample_bytes'],
              'sample_sha256': sample['sample_sha256'],
              'truncated': sample['truncated'],
            },
          ),
          'historical_selected_record_index': source['record_index'],
          'adult_text_clue_recorded': meta['visible_adult_business_clue'],
          'adult_description_clue_recorded':
              meta['description_indicates_adult_audience'],
          'site_security_verified': null,
        },
      );
    }
  }
}

void _addAmsiRechecks(_EvidenceIndex index, Map<String, Map> data) {
  for (final row in (data[_amsiClusters]!['results'] as List).cast<Map>()) {
    _addGet(
      index,
      _amsiClusters,
      row,
      _ids(row['selected_source_ids']),
      _indices(row['record_indices']),
      includeAmsi: true,
    );
  }
  for (final file in [_amsi4qo, _amsi4qoDecoded]) {
    final row = data[file]!;
    _addGet(
      index,
      file,
      row,
      _ids(row['selected_source_ids']),
      _indices(row['record_indices']),
      includeAmsi: true,
    );
  }
}

void _addRootChecks(_EvidenceIndex index, Map<String, Map> data) {
  for (final row in (data[_head]!['results'] as List).cast<Map>()) {
    _addHead(index, _head, row);
  }
  for (final row in (data[_recheck]!['results'] as List).cast<Map>()) {
    _addHead(index, _recheck, row, measurement: row['recheck'] as Map);
  }
  for (final row in (data[_targeted]!['observations'] as List).cast<Map>()) {
    _addHead(index, _targeted, row);
  }
  for (final row in (data[_fqxs]!['results'] as List).cast<Map>()) {
    _addHead(index, _fqxs, row);
  }
  for (final file in _amsiFiles) {
    for (final row in (data[file]!['results'] as List).cast<Map>()) {
      _addGet(
        index,
        file,
        row,
        _ids(row['selected_source_ids']),
        _indices(row['record_indices']),
        includeAmsi: true,
      );
    }
  }
}

void _addIqiyiChecks(_EvidenceIndex index, Map iqiyi) {
  final iqiyiSources = (iqiyi['iqiyi_legacy_rules'] as Map)['sources'] as List;
  final iqiyiIds = {
    for (final row in iqiyiSources.cast<Map>()) row['source_id'] as String,
  };
  for (final row in (iqiyi['iqiyi_observations'] as List).cast<Map>()) {
    final host = row['host'] as String;
    index.add(
      index.network,
      host,
      iqiyiIds,
      {},
      networkObservation(
        evidence: _iqiyi,
        method: row['method'] as String,
        path: row['path'] as String,
        row: row,
      ),
    );
  }
  for (final group in (iqiyi['other_candidates'] as List).cast<Map>()) {
    final ids = {
      for (final row in (group['selected_sources'] as List).cast<Map>())
        row['source_id'] as String,
    };
    for (final row
        in ((group['observations'] as List?) ?? const []).cast<Map>()) {
      final host = row['host'] as String;
      index.add(
        index.network,
        host,
        ids,
        {},
        networkObservation(
          evidence: _iqiyi,
          method: row['method'] as String,
          path: row['path'] as String,
          row: row,
        ),
      );
    }
  }
}

void _addTargetedChecks(_EvidenceIndex index, Map<String, Map> data) {
  for (final row in (data[_adult]!['results'] as List).cast<Map>()) {
    final ids = {
      for (final item in (row['sources'] as List).cast<Map>())
        item['id'] as String,
    };
    final common = {'observed_at': row['observed_at_utc']};
    final host = row['host'] as String;
    final adultClue = homepageDescriptionAdult(row['description_excerpt']);
    for (final method in ['HEAD', 'GET']) {
      index.add(
        index.network,
        host,
        ids,
        {},
        networkObservation(
          evidence: _adult,
          method: method,
          path: '/',
          row: {
            ...common,
            'status': row[method == 'HEAD' ? 'head_status' : 'get_status'],
            if (method == 'GET') 'sample_bytes': row['sample_bytes'],
            if (method == 'GET') 'sample_sha256': row['sample_sha256'],
            if (method == 'GET' && adultClue != null)
              'visible_text_clues': {
                'adult_explicit': [if (adultClue) true],
              },
            if (method == 'GET' && adultClue != null)
              'clue_basis': 'reviewed_homepage_description',
          },
        ),
      );
    }
  }
  final siteData = data[_otherSites]!;
  for (final row in (siteData['results'] as List).cast<Map>()) {
    final host = row['host'] as String;
    final sourceRows = ((siteData['sources'] as Map)[host] as List).cast<Map>();
    _addGet(
      index,
      _otherSites,
      row,
      {for (final source in sourceRows) source['source_id'] as String},
      {for (final source in sourceRows) source['record_index'] as int},
    );
  }
  for (final row in (data[_listRecheck]!['observations'] as List).cast<Map>()) {
    final links =
        (row['list_linkage'] as Map)['selected_catalog_sources'] as List;
    _addGet(
      index,
      _listRecheck,
      row,
      {for (final item in links.cast<Map>()) item['source_id'] as String},
      _indices((row['list_linkage'] as Map)['catalog_record_indices']),
    );
  }
}

/// Only the queried endpoint hostname is eligible: registry-domain and
/// example.com control queries do not establish the state of a subdomain.
List<Map<String, Object?>> currentDohObservations(Map registry, String host) =>
    [
      for (final observation
          in (registry['current_public_doh_observations'] as List).cast<Map>())
        if (observation['host'] == host)
          {
            'evidence': _registry,
            'observation_kind': 'current_public_doh_exact_endpoint_host',
            'queried_host': host,
            'observed_at': observation['observed_at'],
            'provider': observation['provider'],
            'query_type': observation['query_type'],
            'dns_rcode': observation['dns_rcode'],
            'dnssec_authenticated': observation['dnssec_authenticated'],
            'classification': observation['classification'],
            'response_sha256': observation['response_sha256'],
          },
    ];

void _addRegistryChecks(_EvidenceIndex index, Map registry) {
  for (final candidate in (registry['candidates'] as List).cast<Map>()) {
    final host = candidate['old_endpoint_host'] as String;
    final sources = (candidate['selected_sources'] as List).cast<Map>();
    final ids = {for (final source in sources) source['id'] as String};
    final indices = _indices(candidate['raw_record_indices']);
    for (final observation
        in (candidate['rdap_observations'] as List).cast<Map>()) {
      index.add(index.registry, host, ids, indices, {
        'evidence': _registry,
        'observation_kind': 'rdap_registered_domain',
        'registry_domain': candidate['registry_domain'],
        'observed_at': observation['observed_at'],
        'http_status': observation['http_status'],
        'classification': observation['classification'],
      });
    }
    for (final observation
        in (candidate['previous_public_doh_observations'] as List)
            .cast<Map>()) {
      index.add(index.registry, host, ids, indices, {
        'evidence': _registry,
        'observation_kind': 'previous_public_doh_exact_endpoint_host',
        'queried_host': host,
        'observed_at': observation['observed_at'],
        'provider': observation['provider'],
        'query_type': observation['query_type'],
        'dns_rcode': observation['dns_rcode'],
        'dnssec_authenticated': observation['dnssec_authenticated'],
        'classification': observation['classification'],
      });
    }
    for (final observation in currentDohObservations(registry, host)) {
      index.add(index.registry, host, ids, indices, observation);
    }
  }
}

List<Map<String, Object?>> _matching(
  Map<String, List<HostObservation>> evidence,
  BookSource source,
  Set<int> indices, {
  bool addPathRelation = false,
}) => [
  for (final item
      in evidence[source.endpoint.host] ?? const <HostObservation>[])
    if (item.matches(source, indices))
      {
        ...item.observation,
        if (addPathRelation)
          'path_relation': _pathScope(
            source.endpoint,
            item.observation['path'] as String,
          ),
      },
];

String networkCoverage(List<Map<String, Object?>> observations) {
  if (observations.isEmpty) return 'no_observation';
  final responses = observations.any(
    (observation) => observation['response_recorded'] == true,
  );
  final noResponse = observations.any(
    (observation) => observation['outcome'] == 'no_http_response_recorded',
  );
  if (responses && noResponse) return 'response_and_no_response_recorded';
  if (responses) return 'response_recorded';
  if (noResponse) return 'no_response_recorded';
  return 'status_and_failure_not_recorded';
}

bool? amsiDetectionRecorded(List<Map<String, Object?>> observations) {
  if (observations.any(
    (row) =>
        row['root_scan_classification'] == 'detected' ||
        row['inline_detection_recorded'] == true,
  )) {
    return true;
  }
  if (observations.any(
    (row) =>
        row['root_scan_classification'] == 'not_detected' ||
        row['inline_detection_recorded'] == false,
  )) {
    return false;
  }
  return null;
}

bool? _recordedTextClue(List<Map<String, Object?>> observations, String key) {
  final checks = observations.map((row) => row[key]).whereType<bool>().toList();
  return checks.isEmpty ? null : checks.any((value) => value);
}

bool? _categoryClue(
  List<Map<String, Object?>> observations, {
  required bool currentOnly,
}) {
  final counts = observations
      .where(
        (row) =>
            !currentOnly || row['matches_current_selected_raw_record'] == true,
      )
      .map((row) => row['explicit_unique_path_count'])
      .whereType<int>()
      .toList();
  return counts.isEmpty ? null : counts.any((count) => count > 0);
}
