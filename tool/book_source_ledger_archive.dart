part of 'audit_book_source_ledger.dart';

void _verifyArchiveAssociation(
  String file,
  Map evidence,
  String digest,
  Map<String, String> inputHashes,
) {
  if (file == structural4371EvidenceFile) {
    verifyStructural4371Input(evidence, inputHashes);
    return;
  }
  if (file == sanyouEvidenceFile) {
    verifySanyouInput(evidence, digest, inputHashes);
    return;
  }
  if (file == twoSelectedAmsiFile) {
    verifyTwoSelectedAmsiInput(evidence, inputHashes);
    return;
  }
  if (file == rdapOrgYqxzEvidenceFile) {
    verifyRdapOrgYqxzInput(evidence, digest, inputHashes);
    return;
  }
  if (file == fourRiskEvidenceFile) {
    verifyFourRiskRevisitInput(evidence, inputHashes);
    return;
  }
  if (file == eightSourceEvidenceFile) {
    verifyEightSourceInput(evidence, digest, inputHashes);
    return;
  }
  if (file == later943EvidenceFile || file == recoveredFourEvidenceFile) {
    verifyRecoveredFourInput(file, evidence, inputHashes);
    return;
  }
  if (file == jhsssdEvidenceFile) {
    verifyJhsssdInput(evidence, digest, inputHashes);
    return;
  }
  if (file == sfwx3984EvidenceFile || file == biquge7EvidenceFile) {
    verifyLaterChainInput(file, evidence, digest, inputHashes);
    return;
  }
  if (file == lengmenEvidenceFile) {
    verifyLengmenInput(evidence, digest, inputHashes);
    return;
  }
  if (file == rdapFiveEvidenceFile) {
    verifyRdapFiveInput(evidence, digest, inputHashes);
    return;
  }
  if (file == topLaterEvidenceFile) {
    verifyTopLaterInput(evidence, digest, inputHashes);
    return;
  }
  if (file == sfwxEvidenceFile) {
    verifySfwxInput(evidence, digest, inputHashes);
    return;
  }
  if (file == threeRedirectEvidenceFile) {
    final refs = evidence['input_references'] as Map;
    if (inputHashes['$_evidenceFolder/$file'] !=
            'fc6fbe7ac43b9d3468d7c633fe55738076afe894f10c6774b9451e540e1e5ac7' ||
        (refs['catalog_archive'] as Map)['sha256'] != digest ||
        (refs['catalog_manifest'] as Map)['sha256'] !=
            inputHashes['$_catalogFolder/manifest.json'] ||
        (refs['previous_head'] as Map)['path'] !=
            '$_evidenceFolder/$_laterHead' ||
        (refs['previous_head'] as Map)['sha256'] !=
            inputHashes['$_evidenceFolder/$_laterHead']) {
      throw const FormatException('three-source redirect evidence mismatch');
    }
    return;
  }
  if (file == _recoveredAmsi) {
    if (inputHashes['$_evidenceFolder/$file'] !=
            '050c6913ab5dacd607c68a369206e46ac30bdd226f6729ef6a5c1cb5c3bc6dcc' ||
        inputHashes['$_evidenceFolder/$_laterHead'] !=
            '3024ff03581b0de4b286601188974e05cd8f7cf602b8af49e234ce054d2a6ebd' ||
        evidence['archive_sha256'] != digest ||
        evidence['import_inventory_sha256'] !=
            inputHashes['$_evidenceFolder/$_importInventory']) {
      throw const FormatException('recovered AMSI input association mismatch');
    }
    return;
  }
  if (file == redirectedEvidenceFile) {
    if (inputHashes['$_evidenceFolder/$file'] !=
            'd62fb59112734963179ab0589cb96f36e42b2c70f51b8716db61948c60d12f8c' ||
        evidence['archive_sha256'] != digest) {
      throw const FormatException('redirected source evidence mismatch');
    }
    return;
  }
  if (file == myxzmEvidenceFile) {
    final refs = evidence['input_references'] as Map;
    if (inputHashes['$_evidenceFolder/$file'] !=
            'fec4ea54a602175b36ca557bb191b1343be4a8001416608f27c5344266b534c8' ||
        (refs['catalog_archive'] as Map)['sha256'] != digest ||
        (refs['catalog_manifest'] as Map)['sha256'] !=
            inputHashes['$_catalogFolder/manifest.json']) {
      throw const FormatException('sampled source evidence mismatch');
    }
    return;
  }
  if (file == mixedHomeEvidenceFile) {
    final refs = evidence['input_references'] as Map;
    if (inputHashes['$_evidenceFolder/$file'] !=
            '5417cd1014e434b99b846175387dd192c893bf408a06d8bb38a29abecc21e364' ||
        (refs['catalog_archive'] as Map)['sha256'] != digest ||
        (refs['catalog_manifest'] as Map)['sha256'] !=
            inputHashes['$_catalogFolder/manifest.json']) {
      throw const FormatException('mixed homepage evidence mismatch');
    }
    return;
  }
  if (file == novel242EvidenceFile) {
    final refs = evidence['input_references'] as Map;
    if (inputHashes['$_evidenceFolder/$file'] !=
            '1bcce500d6f785745930efb6ad67579c4cc1c511498e60f597fe194de483a385' ||
        (refs['catalog_archive'] as Map)['sha256'] != digest ||
        (refs['catalog_manifest'] as Map)['sha256'] !=
            inputHashes['$_catalogFolder/manifest.json']) {
      throw const FormatException('242 source evidence mismatch');
    }
    return;
  }
  if (file == topCcEvidenceFile) {
    if (inputHashes['$_evidenceFolder/$file'] !=
        'bff7d7109129d16471b9c9e6ade4e372703420d782bbb374665d353e48beb9cb') {
      throw const FormatException('top/cc evidence digest mismatch');
    }
  }
  if (file == _laterHead) {
    final references = evidence['input_sha256'] as Map;
    if (inputHashes['$_evidenceFolder/$file'] !=
            '3024ff03581b0de4b286601188974e05cd8f7cf602b8af49e234ce054d2a6ebd' ||
        evidence['archive_sha256'] != digest ||
        references.isEmpty ||
        references.entries.any(
          (entry) => inputHashes[entry.key] != entry.value,
        )) {
      throw const FormatException('later HEAD evidence association mismatch');
    }
    return;
  }
  if (file == _wooHome) {
    if (inputHashes['$_evidenceFolder/$file'] !=
            'd7d34bf212a2fce2b1e6c292e058f985af079a40b5a1266551e978f5f2a6da5a' ||
        evidence['catalog_archive_sha256'] != digest ||
        evidence['host'] != 'm.woo15.com') {
      throw const FormatException(
        'adult homepage evidence association mismatch',
      );
    }
    return;
  }
  if (file == comRdapEvidenceFile ||
      file == comRdapEighteenEvidenceFile ||
      file == rdapNineEvidenceFile ||
      file == topCcEvidenceFile) {
    final references = evidence['input_references'] as Map;
    if ((references['catalog_archive'] as Map)['sha256'] != digest) {
      throw const FormatException('.com RDAP archive association mismatch');
    }
    return;
  }
  if (file == _recentRedirect) {
    final sources = evidence['inputs'] as Map;
    if (sources.isEmpty ||
        sources.entries.any((entry) => inputHashes[entry.key] != entry.value)) {
      throw const FormatException(
        'redirect recheck input association mismatch',
      );
    }
    return;
  }
  if (file == _netRdap) {
    final sources = evidence['input_evidence_sha256'] as Map;
    if (sources.isEmpty ||
        sources.entries.any(
          (entry) =>
              inputHashes['$_evidenceFolder/${entry.key}'] != entry.value,
        )) {
      throw const FormatException('net RDAP input association mismatch');
    }
  }
  if (file == _reading560) {
    final inputs = evidence['inputs'] as Map;
    if (inputHashes[inputs['initial_pilot_evidence_path']] !=
        inputs['initial_pilot_evidence_sha256']) {
      throw const FormatException('560 search pilot association mismatch');
    }
  }
  if (file == _categoryReview) {
    final inputs = evidence['inputs'] as Map;
    if (inputHashes[inputs['first_host_audit_path']] !=
        inputs['first_host_audit_sha256']) {
      throw const FormatException(
        'adult category host audit association mismatch',
      );
    }
    _verifyHistoricalLedger(inputs);
  }
  if (file == _amsiClusters) {
    final scans = (evidence['source_scans'] as List).cast<Map>();
    if (scans.isEmpty ||
        scans.any(
          (row) =>
              row['archive_sha256'] != digest ||
              inputHashes['$_evidenceFolder/${row['file']}'] != row['sha256'],
        )) {
      throw const FormatException('AMSI cluster input association mismatch');
    }
    return;
  }
  if (file == _amsi4qo || file == _amsi4qoDecoded) {
    if (evidence['prior_result_file_sha256'] !=
        inputHashes['$_evidenceFolder/${_amsiFiles[1]}']) {
      throw const FormatException('4qo recheck input association mismatch');
    }
    return;
  }
  final associated = switch (file) {
    _iqiyi => (evidence['inputs'] as Map)['catalog_archive_sha256'],
    _listRecheck =>
      (evidence['list_evidence'] as Map)['catalog_archive_sha256'],
    _registry => (evidence['inputs'] as Map)['archive_sha256'],
    _blocklist => (evidence['catalog'] as Map)['archive_sha256'],
    _certpl => (evidence['catalog'] as Map)['archive_sha256'],
    _searchPilot => (evidence['inputs'] as Map)['catalog_archive_sha256'],
    _netRdap => evidence['catalog_archive_sha256'],
    _categoryReview ||
    _reading560 => (evidence['inputs'] as Map)['catalog_archive_sha256'],
    uaaEvidenceFile ||
    equivalentEvidenceFile => evidence['catalog_archive_sha256'],
    twoChainEvidenceFile =>
      (evidence['source_file_sha256_at_initial']
          as Map)['$_catalogFolder/catalog.json.bz2'],
    _ => evidence['archive_sha256'],
  };
  if (associated != digest) {
    throw FormatException('evidence archive mismatch: $file');
  }
}

void _verifyHistoricalLedger(Map inputs) {
  final commit = inputs['source_ledger_git_commit'];
  final path = inputs['source_ledger_path'];
  final digest = inputs['source_ledger_sha256'];
  if (commit is! String ||
      !RegExp(r'^[0-9a-f]{40}$').hasMatch(commit) ||
      path != 'docs/implementation/legado-source-ledger-20261115.json' ||
      digest is! String ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(digest)) {
    throw const FormatException('invalid historical ledger reference');
  }
  final result = Process.runSync(
    'git',
    ['show', '$commit:$path'],
    stdoutEncoding: null,
    stderrEncoding: null,
  );
  if (result.exitCode != 0 || _sha(result.stdout as List<int>) != digest) {
    throw const FormatException(
      'historical ledger Git object SHA-256 mismatch',
    );
  }
}

Map<String, int> _summary(List<Map<String, Object?>> sources) {
  int count(bool Function(Map<String, Object?>) predicate) =>
      sources.where(predicate).length;
  bool policy(Map<String, Object?> row, String key) =>
      (row['static_policy'] as Map)[key] == true;
  bool clue(Map<String, Object?> row, String key) =>
      (row['review_clues'] as Map)[key] == true;
  return {
    'selected_sources': sources.length,
    'adult_source_classified': count(
      (row) => policy(row, 'adult_source_classified'),
    ),
    'fixed_untrusted_rule': count((row) => policy(row, 'fixed_untrusted_rule')),
    'fixed_unavailable_rule': count(
      (row) => policy(row, 'fixed_unavailable_rule'),
    ),
    'fixed_endpoint_host_quarantine': count(
      (row) => policy(row, 'fixed_endpoint_host_quarantine'),
    ),
    'fixed_other_exact_source_quarantine': count(
      (row) => policy(row, 'fixed_other_exact_source_quarantine'),
    ),
    'amsi_detection_recorded': count(
      (row) => clue(row, 'amsi_detection_recorded'),
    ),
    'amsi_completed_without_detection_in_sample': count(
      (row) => (row['review_clues'] as Map)['amsi_detection_recorded'] == false,
    ),
    'amsi_unknown_or_unscanned': count(
      (row) => (row['review_clues'] as Map)['amsi_detection_recorded'] == null,
    ),
    for (final relation in [
      'exact_endpoint',
      'listed_parent_of_endpoint',
      'other_fields_only',
    ])
      for (final provenance in ['current_selected_raw', 'other_historical_raw'])
        'community_${relation}_$provenance': count(
          (row) => clue(row, 'community_${relation}_$provenance'),
        ),
    'photography_or_sexy_text_clue_recorded': count(
      (row) => clue(row, 'photography_or_sexy_text_clue_recorded'),
    ),
    'historical_selected_raw_network_eval_evidence': count(
      (row) => clue(row, 'historical_selected_raw_network_eval_evidence'),
    ),
    'sources_with_search_or_discovery_observation': count(
      (row) => (row['search_and_discovery_observations'] as List).isNotEmpty,
    ),
    'sources_with_net_rdap_observations': count(
      (row) => (row['registry_and_doh_observations'] as List)
          .whereType<Map>()
          .any((observation) => observation['evidence'] == _netRdap),
    ),
    'sources_with_com_rdap_observations': count(
      (row) => (row['registry_and_doh_observations'] as List)
          .whereType<Map>()
          .any((observation) => observation['evidence'] == comRdapEvidenceFile),
    ),
    'sources_with_com_rdap_eighteen_observations': count(
      (row) =>
          (row['registry_and_doh_observations'] as List).whereType<Map>().any(
            (observation) =>
                observation['evidence'] == comRdapEighteenEvidenceFile,
          ),
    ),
    'sources_with_rdap_nine_observations': count(
      (row) =>
          (row['registry_and_doh_observations'] as List).whereType<Map>().any(
            (observation) => observation['evidence'] == rdapNineEvidenceFile,
          ),
    ),
    'sources_with_recent_redirect_observations': count(
      (row) => (row['network_observations'] as List).whereType<Map>().any(
        (observation) => observation['evidence'] == _recentRedirect,
      ),
    ),
    'sources_with_historical_category_observations': count(
      (row) => (row['historical_category_observations'] as List).isNotEmpty,
    ),
    'sources_with_historical_adult_source_review_observations': count(
      (row) => (row['historical_adult_source_review_observations'] as List)
          .isNotEmpty,
    ),
    'sources_with_specialized_reading_observations': count(
      (row) => (row['specialized_reading_observations'] as List).isNotEmpty,
    ),
    'sources_with_historical_static_risk_revisit_observations': count(
      (row) => (row['historical_static_risk_revisit_observations'] as List)
          .isNotEmpty,
    ),
    for (final state in [
      'no_observation',
      'no_response_recorded',
      'status_and_failure_not_recorded',
      'response_recorded',
      'response_and_no_response_recorded',
    ])
      'network_$state': count((row) => row['network_coverage'] == state),
  };
}
