part of 'test_audit_book_source_ledger.dart';

void checkReplayThreeRedirects(List<Map> rows) {
  final byId = {for (final row in rows) row['source_id']: row};
  const ids = {
    '8331f056d5f55d30f06d402a554628b75a8d0b3225b633a78e95b3187fd895ea': 6,
    '823e542023d25223e7e3726237ff427b0ae0e204977553859408d457a78c472a': 8,
    '28ca4bcd9d92f3557a0ac54bd4bcb2751f66fb7b15bacb53c5fadffff68d6be2': 8,
  };
  final associated = <String, List<Map>>{};
  for (final entry in ids.entries) {
    final row = byId[entry.key]!;
    final evidence = (row['specialized_reading_observations'] as List)
        .cast<Map>()
        .where((item) => item['evidence'] == nov16.threeRedirectEvidenceFile)
        .toList();
    final scopes = evidence
        .where(
          (item) =>
              item['observation_kind'] == 'bounded_redirect_recheck_scope',
        )
        .toList();
    final samples = evidence
        .where(
          (item) => item['observation_kind'] == 'bounded_redirect_recheck_get',
        )
        .toList();
    check(
      scopes.length == 1 &&
          samples.length == entry.value &&
          scopes.single['previous_head_user_agent'] == 'not_recorded' &&
          scopes.single['sampled_discovery_entry_count'] == 2 &&
          samples.every(
            (item) =>
                item['method'] == 'GET' &&
                item['matches_current_selected_raw_record'] == true &&
                item['matches_current_normalized_legado_rule'] == true &&
                item['full_readability_verified'] == null &&
                item['site_security_verified'] == null &&
                item['permanent_failure_verified'] == null,
          ),
      'three-source review must preserve exact identity and limited evidence',
    );
    associated[entry.key] = evidence;
  }
  final liquge = associated[ids.keys.first]!;
  final liqugeScope = liquge.singleWhere(
    (row) => row['observation_kind'] == 'bounded_redirect_recheck_scope',
  );
  final unknownStatus = liquge.singleWhere(
    (row) => row['round'] == 2 && row['target'] == 'root',
  );
  check(
    liqugeScope['search_mode'] == 'POST_not_sent' &&
        liqugeScope['original_search_post_submitted'] == false &&
        unknownStatus['http_status'] == null &&
        unknownStatus['body_read'] == null &&
        (unknownStatus['missing_fields'] as List).contains('http_status'),
    'unsubmitted POST and truncated root status must remain unknown',
  );
  final quge = associated[ids.keys.elementAt(1)]!;
  final qugeScope = quge.singleWhere(
    (row) => row['observation_kind'] == 'bounded_redirect_recheck_scope',
  );
  check(
    qugeScope['current_get_user_agent_profile'] == 'bundled_mobile' &&
        qugeScope['previous_head_status'] == 302 &&
        DateTime.parse(
          quge.firstWhere(
                (row) =>
                    row['observation_kind'] == 'bounded_redirect_recheck_get',
              )['observed_at_utc']
              as String,
        ).isAfter(
          DateTime.parse(qugeScope['previous_head_observed_at_utc'] as String),
        ) &&
        qugeScope['webview_rendered'] == false &&
        quge
            .where(
              (row) =>
                  row['observation_kind'] == 'bounded_redirect_recheck_get',
            )
            .every(
              (row) => row['http_status'] == 200 && row['body_read'] == false,
            ),
    'different GET user agent and unrendered WebView must be retained',
  );
  final yq = associated[ids.keys.elementAt(2)]!;
  final yqScope = yq.singleWhere(
    (row) => row['observation_kind'] == 'bounded_redirect_recheck_scope',
  );
  final unknownRedirect = yq.singleWhere(
    (row) => row['round'] == 1 && row['target'] == 'discovery_library',
  );
  check(
    yqScope['declared_discovery_entry_count'] == 47 &&
        yqScope['sampled_discovery_entry_count'] == 2 &&
        yqScope['declared_login_used'] == false &&
        unknownRedirect['http_status'] == 302 &&
        unknownRedirect['redirect_category'] == null &&
        unknownRedirect['observed_at_utc'] == null &&
        unknownRedirect['body_read'] == null,
    'untested discovery and incomplete redirect fields must stay unknown',
  );
}

void checkReplayTargetedAndRecovered(List<Map> rows) {
  final byId = {for (final row in rows) row['source_id']: row};
  const redirected = {
    '579f77abbbbe0d480ebcf75b9aca291c573954fac9496263f2747ac0dd2e0156': 6,
    'd4b04ca5fb5f99ec4197fa67c2555cbac933b04534fd16f41eefec29c21d3d29': 10,
  };
  for (final entry in redirected.entries) {
    final source = byId[entry.key]!;
    final samples = (source['specialized_reading_observations'] as List)
        .cast<Map>()
        .where((row) => row['evidence'] == nov16.redirectedEvidenceFile)
        .toList();
    check(
      samples.length == entry.value &&
          samples.every(
            (row) =>
                row['http_status'] == 302 &&
                row['redirect_category'] == 'other_host' &&
                row['redirect_followed'] == false &&
                row['same_third_party_for_both_sources'] == true &&
                row['maliciousness_verified'] == null &&
                row['matches_current_normalized_legado_rule'] == true,
          ),
      'targeted redirects must stay exact-rule historical observations',
    );
  }
  final myx =
      byId['483d7c92f8871bb1e84d45883d9a6ea0705afe1265615146ece1b2c9fbef90ad']!;
  final review = (myx['specialized_reading_observations'] as List)
      .cast<Map>()
      .singleWhere((row) => row['evidence'] == nov16.myxzmEvidenceFile);
  check(
    review['historical_selected_record_index'] == 751 &&
        (review['search'] as Map)['novel_search_endpoint_verified'] == false &&
        (review['sample_a'] as Map)['candidate_nodes'] == 1 &&
        (review['sample_b'] as Map)['candidate_nodes'] == 0 &&
        review['single_class_candidate_tested_on_both_samples'] == false &&
        (review['single_class_candidate_refetches'] as List).length == 2 &&
        (review['single_class_candidate_refetches'] as List).every(
          (row) =>
              row['failure'] == 'overall_timeout' && row['http_status'] == null,
        ) &&
        review['candidate_retained_synthetic_advertisement'] == true &&
        review['readability_verified'] == null,
    'two-sample counterexample must remain unresolved',
  );
  final recovered =
      jsonDecode(
            File(
              'docs/implementation/legado-recovered-amsi-20261116.json',
            ).readAsStringSync(),
          )
          as Map;
  var linked = 0;
  for (final sample in (recovered['results'] as List).cast<Map>()) {
    for (final id in (sample['selected_source_ids'] as List).cast<String>()) {
      final source = byId[id];
      if (source == null || source['endpoint_host'] != sample['host']) continue;
      final scans = (source['amsi_observations'] as List)
          .cast<Map>()
          .where(
            (row) => row['evidence'] == 'legado-recovered-amsi-20261116.json',
          )
          .toList();
      check(
        scans.length == 1,
        'recovered AMSI sample must be additive and exact-host',
      );
      final scan = sample['amsi'] as Map?;
      check(
        scans.single['root_scan_classification'] ==
            (scan?['classification'] ?? 'not_scanned_or_unknown'),
        'unscanned and not-detected outcomes must stay distinct',
      );
      linked++;
    }
  }
  check(
    linked == 39,
    'all 39 matching IDs retain the recovered AMSI observation',
  );
  const mixedIds = [
    '04bcb61b79595729a59083d8137d536c9aea56a8b5023a601cbccb9c8e7bd204',
    '25209b2554ef51f2360edd02c813a63fd799ad8d9674b091fb68bd4c8c66509f',
    '63ae1d87e428bc772aed26b531b073f05ec2b07ae32ca1b89e1a466bbad66fc1',
    'df954ffc66302d0b7d931af18f0c850a51b72baa03054f3ad59196e2c60f1a5f',
    'e9a26ffe1152c5087487e223a1b328969f5ad54778240052f34daca3b2664804',
  ];
  for (final id in mixedIds) {
    final source = byId[id]!;
    final item = (source['historical_adult_source_review_observations'] as List)
        .cast<Map>()
        .singleWhere((row) => row['evidence'] == nov16.mixedHomeEvidenceFile);
    check(
      item['site_adult_status_from_sample'] == 'undetermined' &&
          item['new_source_classification'] == 'not_supported' &&
          item['source_risk_cleared'] == false &&
          item['site_security_verified'] == null,
      'mixed homepage evidence must not become a safety or clearing verdict',
    );
    if (id ==
        'df954ffc66302d0b7d931af18f0c850a51b72baa03054f3ad59196e2c60f1a5f') {
      check(
        item['historical_adult_policy_snapshot'] == true &&
            (source['static_policy'] as Map)['adult_source_classified'] == true,
        'same-host historical adult source classification must survive',
      );
    }
  }
  final novel242 =
      byId['67a2a1f1f3cb1fe0abba50885d93798631ac0776df9eaba887ebb6f5c0f55870']!;
  final oldRuleSamples = (novel242['specialized_reading_observations'] as List)
      .cast<Map>()
      .where((row) => row['evidence'] == nov16.novel242EvidenceFile)
      .toList();
  check(
    oldRuleSamples.length == 6 &&
        oldRuleSamples.where((row) => row['http_status'] == 404).length == 4 &&
        oldRuleSamples.where((row) => row['http_status'] == 200).length == 2 &&
        oldRuleSamples.every(
          (row) =>
              row['historical_selected_record_index'] == 2940 &&
              row['matches_current_normalized_legado_rule'] == true &&
              row['maliciousness_verified'] == null &&
              row['permanent_failure_verified'] == null,
        ) &&
        (novel242['static_policy'] as Map)['fixed_unavailable_rule'] == true,
    '242 old-rule evidence must stay exact and time limited',
  );
}

void checkReplaySelection(List<Map> rows) {
  check(rows.length == 2139, 'current importer should select 2139 sources');
  check(
    rows.map((row) => row['source_id']).toSet().length == rows.length,
    'source IDs must be unique',
  );
  for (final row in rows) {
    check(
      (row['normalized_source_canonical_sha256'] as String).length == 64,
      'missing normalized source digest',
    );
    check(
      (row['related_same_id_and_endpoint_host_record_indices'] as List)
          .contains(row['selected_record_index']),
      'selected raw index missing',
    );
    checkNoPageContent(row);
  }
  final tao = rows.singleWhere(
    (row) =>
        row['source_id'] ==
        '827f2fea6fcae97d0fde45d48abffc4ffd50afd13f6bc8b6b721041ddeb95dc4',
  );
  check(tao['selected_record_index'] == 1014, 'unexpected 桃桃 selected record');
  check(
    (tao['static_policy'] as Map)['fixed_unavailable_rule'] == true,
    'exact unavailable rule not reflected',
  );
  check(
    (tao['static_policy'] as Map)['fixed_orphan_history_id'] == false,
    'availability must not imply an orphan blacklist',
  );
  check(
    tao['network_coverage'] == 'no_response_recorded',
    'previous no-responses must not become safe or available',
  );
  check(
    (tao['registry_and_doh_observations'] as List).isNotEmpty,
    'registry/DNS observations missing',
  );
  final currentDoh = (tao['registry_and_doh_observations'] as List)
      .cast<Map>()
      .where(
        (row) =>
            row['observation_kind'] == 'current_public_doh_exact_endpoint_host',
      )
      .toList();
  check(
    currentDoh.length == 4,
    'expected four current exact-host DNS observations',
  );
  check(
    currentDoh.every((row) => row['queried_host'] == 'www.taotaoshu8.com'),
    'parent-domain and control DNS observations must not be attached',
  );
}

void checkReplayClues(List<Map> rows) {
  final tao = rows.singleWhere(
    (row) =>
        row['source_id'] ==
        '827f2fea6fcae97d0fde45d48abffc4ffd50afd13f6bc8b6b721041ddeb95dc4',
  );
  final photography = rows.singleWhere(
    (row) => row['endpoint_host'] == 'www.635k.com',
  );
  check(
    (photography['review_clues']
            as Map)['photography_or_sexy_text_clue_recorded'] ==
        true,
    'photography clue must be retained without its source excerpt',
  );
  check(
    (tao['review_clues'] as Map)['photography_or_sexy_text_clue_recorded'] ==
        null,
    'unsampled category must remain unknown',
  );
  check(
    (tao['review_clues'] as Map)['adult_text_clue_recorded'] == null,
    'unassessed adult text must remain unknown',
  );
  check(
    (tao['review_clues'] as Map)['amsi_detection_recorded'] == null,
    'unscanned AMSI must remain unknown',
  );
  final sesebooks = rows.firstWhere(
    (row) => row['endpoint_host'] == 'sesebooks.com',
  );
  check(
    (sesebooks['review_clues'] as Map)['adult_text_clue_recorded'] == true,
    'reviewed adult homepage description must be recorded',
  );
  check(
    (sesebooks['network_observations'] as List).cast<Map>().any(
      (row) =>
          row['adult_text_clue_basis'] == 'reviewed_homepage_description' &&
          row['adult_text_clue_recorded'] == true,
    ),
    'adult homepage description provenance is required',
  );
  final bbs = rows.singleWhere(
    (row) => row['endpoint_host'] == 'bbs.fanfanu.com',
  );
  check(
    (bbs['review_clues'] as Map)['amsi_detection_recorded'] == true,
    'initial and follow-up detection must remain a review clue',
  );
  check(
    (bbs['amsi_observations'] as List).cast<Map>().any(
      (row) =>
          row['evidence'] == 'legado-amsi-template-clusters-20261115.json' &&
          row['root_scan_classification'] == 'detected' &&
          row['root_sample_sha256'] != null,
    ),
    'formal cluster recheck not associated',
  );
}

void checkReplayPilot(List<Map> rows) {
  final ant = rows.singleWhere(
    (row) =>
        row['source_id'] ==
        '483d7c92f8871bb1e84d45883d9a6ea0705afe1265615146ece1b2c9fbef90ad',
  );
  final pilot = (ant['search_and_discovery_observations'] as List).cast<Map>();
  final initialSearch = pilot.singleWhere(
    (row) => row['observation_kind'] == 'initial_synthetic_search',
  );
  final novelRanking = pilot.singleWhere(
    (row) => row['observation_kind'] == 'discovery_novel_ranking',
  );
  final comic = pilot.singleWhere(
    (row) =>
        row['observation_kind'] ==
        'experimental_comic_selector_not_novel_search',
  );
  check(
    initialSearch['row_count'] == 29 && initialSearch['books'] == 0,
    'novel source original search did not produce books',
  );
  check(
    novelRanking['old_rule_discovery_books'] == 20,
    'novel discovery observation missing',
  );
  check(
    comic['comic_books'] == 6,
    'comic selector experiment must remain separate from novel search',
  );
  check(
    rows
            .where(
              (row) => (row['search_and_discovery_observations'] as List)
                  .cast<Map>()
                  .any(
                    (event) =>
                        event['evidence'] ==
                        'legado-static-search-pilot-20261115.json',
                  ),
            )
            .length ==
        5,
    'search pilot must link exactly five IDs',
  );
}

void checkReplayNetwork(List<Map> rows, Map document) {
  final observations = rows
      .expand((row) => (row['network_observations'] as List).cast<Map>())
      .toList();
  check(
    observations.any(
      (event) =>
          event['method'] == 'GET' && event['adult_text_clue_recorded'] == true,
    ),
    'expected prior GET text clue',
  );
  check(
    observations.every(
      (event) =>
          event['method'] != 'HEAD' ||
          event['adult_text_clue_recorded'] == null,
    ),
    'GET sample must not be attributed to HEAD',
  );
  check(
    (document['community_inputs']
            as Map)['cert_polska_matching_host_indicator_pairs'] ==
        0,
    'CERT Polska zero-match input changed',
  );
  check(
    (document['formal_amsi_rechecks_without_selected_source_match'] as List)
            .length ==
        2,
    'both formal 4qo rechecks should remain explicitly unmatched',
  );
  check(
    (document['input_sha256'] as Map).containsKey('pubspec.lock'),
    'lockfile digest missing',
  );
  check(
    (document['input_sha256'] as Map)['pubspec.lock'] ==
        ledger.inputFingerprint(
          'pubspec.lock',
          File('pubspec.lock').readAsBytesSync(),
        ),
    'ledger lockfile digest must use the normalized convention',
  );
  for (final path in [
    'lib/features/books/data/legado/legado_discovery.dart',
    'lib/features/books/data/legado/legado_request.dart',
    'lib/features/books/data/legado/legado_rule_tokens.dart',
    'lib/features/books/domain/fanfanu_legacy_source_fix.dart',
    'lib/features/books/domain/net_rdap_legacy_quarantine.dart',
    'lib/features/books/domain/com_rdap_legacy_quarantine.dart',
    'tool/book_source_ledger_recent_evidence.dart',
    'tool/book_source_ledger_nov16_evidence.dart',
    'tool/book_source_ledger_com_rdap.dart',
  ]) {
    check(
      (document['normalized_source_code_sha256'] as Map).containsKey(path),
      'missing transitive source digest',
    );
  }
  for (final path in [
    'lib/features/books/application/book_category_policy.dart',
    'lib/features/books/application/book_site_checks.dart',
    'lib/features/books/data/book_discovery_paging.dart',
    'lib/features/books/data/book_repository_discovery.dart',
    'lib/features/books/data/book_repository_site_checks.dart',
    'lib/features/books/data/books_repository.dart',
    'lib/features/supervision/application/content_policy.dart',
  ]) {
    check(
      (document['runtime_policy_reference_only_normalized_sha256'] as Map)
          .containsKey(path),
      'missing runtime-only policy reference',
    );
  }
  check(
    (document['limitations'] as List).any(
      (item) => (item as String).contains(
        'Runtime discovery-category filtering is not simulated',
      ),
    ),
    'runtime-only category policy must not be represented as simulated',
  );
  check(
    (document['limitations'] as List).any(
      (item) => (item as String).contains(
        'historical working-tree book_source_risk.dart digest',
      ),
    ),
    'unretained historical .net policy snapshot must be disclosed',
  );
}

void checkReplayComRdap(List<Map> rows, Map document) {
  final associated = rows
      .where(
        (row) => (row['registry_and_doh_observations'] as List).cast<Map>().any(
          (item) => item['evidence'] == com.comRdapEvidenceFile,
        ),
      )
      .toList();
  check(
    associated.length == 8 &&
        (document['overlapping_summary']
                as Map)['sources_with_com_rdap_observations'] ==
            8,
    'six-domain observations must attach to exactly eight selected source IDs',
  );
  final aslwx = associated.singleWhere(
    (row) => row['selected_record_index'] == 123,
  );
  final events = (aslwx['registry_and_doh_observations'] as List)
      .cast<Map>()
      .where((item) => item['evidence'] == com.comRdapEvidenceFile)
      .toList();
  check(
    events.length == 22 &&
        events.every((item) => item['site_security_verified'] == null),
    'all historical sample observations must remain distinct and not prove safety',
  );
  check(
    (aslwx['static_policy'] as Map)['fixed_unavailable_rule'] == true &&
        events
                .where(
                  (item) => item['classification'] == 'http_404_empty_body',
                )
                .length ==
            2,
    'exact source quarantine and observed 404s must both remain visible',
  );
  final reference = document['com_rdap_historical_ledger_reference'] as Map;
  check(
    reference['commit'] == '9e875ff22e4dcef7727538765d4007892ca33c89' &&
        reference['verified_from_git_object'] == true,
    'six-domain evidence must retain its verified historical Git reference',
  );
}

void checkReplayNov16(List<Map> rows, Map document) {
  Map find(String id) => rows.singleWhere((row) => row['source_id'] == id);
  const uaa =
      'f55889c694e46c91b0cb834eb5a36c861eb49963e8f86c042f164732dbdb6f06';
  const unresolved =
      'f44c7e7d83ca20312dd48786f9bb53448cbbf8bfd737f5bff7108798d7c97ddd';
  const firstEquivalent =
      '5c917c26905991075f4d33ffdc650a6f525e5e80f10837da497af751686cab1a';
  const secondEquivalent =
      'f13fda5de688afbafbe3ac0e5f3d0b6cbeb858fc022c42b44f25a734e0e51374';
  const sameHostDifferentRule =
      'b62b1166d3a5c9736ff5c4ca16427a9485f9de33dc401bfed8d144595b00fc9f';
  for (final id in [uaa, firstEquivalent, secondEquivalent]) {
    final row = find(id);
    final review = (row['historical_adult_source_review_observations'] as List)
        .cast<Map>()
        .single;
    check(
      (row['static_policy'] as Map)['adult_source_classified'] == true &&
          review['historical_source_adult_business_evidence'] == true &&
          review['matches_current_selected_raw_record'] == true &&
          review['matches_current_normalized_legado_rule'] == true &&
          review['current_webpage_verified'] == null,
      'new precise adult source evidence must remain linked and time scoped',
    );
  }
  for (final id in [unresolved, sameHostDifferentRule]) {
    final row = find(id);
    final review = (row['historical_adult_source_review_observations'] as List)
        .cast<Map>()
        .single;
    check(
      (row['static_policy'] as Map)['adult_source_classified'] == false &&
          review['historical_source_adult_business_evidence'] == null,
      'same-host and dynamic-category candidates must stay unresolved',
    );
  }
  final references = document['adult_source_historical_references'] as Map;
  check(
    (references['ledger'] as Map)['verified_from_git_object'] == true &&
        (references['label_evidence'] as Map)['verified_from_git_object'] ==
            true,
    'historical ledger and labels must be verified Git objects',
  );
  check(
    (document['overlapping_summary']
            as Map)['sources_with_historical_adult_source_review_observations'] ==
        18,
    'adult review must include precise and unresolved mixed-host observations',
  );
  checkReplayTwoChain(rows);
}

void checkReplayLaterHeadAndTopCc(List<Map> rows, Map document) {
  final byId = {for (final row in rows) row['source_id']: row};
  final evidence =
      jsonDecode(
            File(
              'docs/implementation/legado-unresolved-head-later-20261116.json',
            ).readAsStringSync(),
          )
          as Map;
  var linked = 0;
  for (final host in (evidence['results'] as List).cast<Map>()) {
    for (final identity in (host['selected_sources'] as List).cast<Map>()) {
      final source = byId[identity['source_id']];
      if (source == null || source['endpoint_host'] != host['host']) continue;
      final hits = (source['network_observations'] as List)
          .cast<Map>()
          .where(
            (item) =>
                item['evidence'] ==
                'legado-unresolved-head-later-20261116.json',
          )
          .toList();
      check(hits.length == 1, 'later HEAD must match one exact ID and host');
      final latest = host['latest_head'] as Map;
      check(
        hits.single['http_status'] == latest['http_status'] &&
            hits.single['recorded_classification'] ==
                latest['classification'] &&
            hits.single['historical_selected_record_index'] ==
                identity['record_index'] &&
            hits.single['site_security_verified'] == null,
        'later HEAD observation changed or implied safety',
      );
      final dns = (source['registry_and_doh_observations'] as List)
          .cast<Map>()
          .where(
            (item) =>
                item['evidence'] ==
                'legado-unresolved-head-later-20261116.json',
          )
          .toList();
      check(
        dns.length == 1 &&
            dns.single['verdict'] == (host['dns'] as Map)['verdict'],
        'DNS observation missing or assigned to another host',
      );
      linked++;
    }
  }
  check(linked == 990, 'all 990 matching selected source IDs must be linked');
  const wooIds = [
    '1b9fbc433c81ac824c2a20ece0332a66c79c7abe8a4da1b28b74f0a26e220763',
    'cab07dec6b3f4ab2ece1b1a261aad7e155b9de9bcc4f517f70cd5490011ba393',
    '38ff9c4ee9a4b64192f10046721e2c6a2c50c2ec80d3d3b5eccd3ae7e40b6022',
  ];
  for (final id in wooIds) {
    final source = byId[id]!;
    final samples = (source['network_observations'] as List).cast<Map>().where(
      (row) => row['evidence'] == 'legado-woo15-home-review-20261116.json',
    );
    check(
      source['endpoint_host'] == 'm.woo15.com' &&
          samples.length == 2 &&
          (source['static_policy'] as Map)['adult_source_classified'] == true,
      'exact adult homepage evidence was not retained',
    );
  }
  final top = rows
      .expand(
        (row) => (row['registry_and_doh_observations'] as List).cast<Map>(),
      )
      .where((item) => item['evidence'] == com.topCcEvidenceFile)
      .toList();
  check(
    top.where((item) => item['classification'] == 'not_queried').length == 28,
    'all skipped top/cc queries must stay unknown',
  );
  check(
    top
            .where(
              (item) =>
                  item['classification'] == 'provider_timeout' &&
                  item['round'] != null,
            )
            .length ==
        2,
    'candidate DNS timeouts must not become negative answers',
  );
  final topRef =
      (document['input_sha256']
          as Map)['docs/implementation/legado-rdap-top-cc-20261116.json'];
  check(
    topRef ==
        'bff7d7109129d16471b9c9e6ade4e372703420d782bbb374665d353e48beb9cb',
    'top/cc evidence digest missing',
  );
}

void checkReplayTwoChain(List<Map> rows) {
  Map find(String id) => rows.singleWhere((row) => row['source_id'] == id);
  final zhulang = find(
    'b1fe65efa82c23d08fddb9948d5ec920801618ad35e2a722cc798d6f7508d376',
  );
  final zhuishu = find(
    '59d5b907db94c9109b3b45f2fb1033e562e4c196b1c1a1d7f1f00d6bc4ba8aeb',
  );
  Map reading(Map row) => (row['specialized_reading_observations'] as List)
      .cast<Map>()
      .singleWhere((item) => item['evidence'] == nov16.twoChainEvidenceFile);
  final first = reading(zhulang);
  final second = reading(zhuishu);
  check(
    first['content_sample_parsed'] == true &&
        first['prior_one_sample_reading_chain_reported'] == true &&
        first['toc_chapters_observed'] == 50 &&
        first['toc_pagination_fetched'] == false &&
        first['full_book_reading_verified'] == null,
    'one chapter must not imply full-book or pagination verification',
  );
  check(
    second['content_sample_parsed'] == false &&
        second['prior_one_sample_reading_chain_reported'] == null &&
        second['full_book_reading_verified'] == null &&
        jsonEncode(second['content_limit_rechecks_bytes']) ==
            '[524288,2097152]',
    'oversized 追书神器 content must not become a successful reading chain',
  );
  final events = (zhuishu['network_observations'] as List)
      .cast<Map>()
      .where((item) => item['evidence'] == nov16.twoChainEvidenceFile)
      .toList();
  final truncated = events
      .where((item) => item['sample_truncated'] == true)
      .toList();
  check(
    events.length == 4 &&
        truncated.length == 2 &&
        truncated.every(
          (item) =>
              item['truncated_sample_parsed'] == false &&
              item['sample_sha256'] == null &&
              item['observed_at'] != null &&
              item['historical_response_body_retained'] == false &&
              item['historical_intermediate_snapshots_version_controlled'] ==
                  false,
        ),
    'sample caps, timestamps and unretained bodies must remain visible',
  );
  check(
    first['historical_page_parsing_independently_recomputed'] == false &&
        first['historical_workspace_policy_snapshots_retained'] == null &&
        first['historical_workspace_policy_sha256_initial'] !=
            first['historical_workspace_policy_sha256_followup'],
    'unavailable intermediate snapshots must not be represented as replayed',
  );
  check(
    first['matches_current_normalized_pilot_rules'] == true &&
        second['matches_current_normalized_pilot_rules'] == true,
    'pilot rule fingerprints must be compared to the current source',
  );
}

void checkReplayRecent(List<Map> rows, Map document) {
  Map find(String id) => rows.singleWhere((row) => row['source_id'] == id);
  final dushu = find(
    'b269ecd1a1c9ce6693119d5e20fc3ae82998662478c507ba7b4a1604be981ff8',
  );
  check(
    (dushu['static_policy'] as Map)['fixed_unavailable_rule'] == true,
    'the selected .net old rule must reflect current fixed policy',
  );
  check(
    (dushu['registry_and_doh_observations'] as List).cast<Map>().any(
      (item) =>
          item['evidence'] == 'legado-rdap-net-sample-20261115.json' &&
          item['http_status'] == 404,
    ),
    '.net RDAP evidence missing',
  );
  final bbs = find(
    '99dec828e154116574529a7c8013e0e1d08c12ccb01ffa57a1da3ee7aebb8654',
  );
  check(
    (bbs['network_observations'] as List).cast<Map>().any(
      (item) =>
          item['evidence'] == 'legado-amsi-redirect-recheck-20261115.json' &&
          item['http_status'] == 302 &&
          item['additional_amsi_scan_performed'] == false,
    ),
    'redirect recheck must not be represented as a new AMSI scan',
  );
  final adult = find(
    '1f9aaa829a5d0312520cbcce9a4b9b84c7c12cd1d9f0adc6faecb042a9b15c17',
  );
  final mixed = find(
    '68051e1286ea64cd9e4dd6d05fd5f3ed286ade6837c4fff648aeb9b016e735cd',
  );
  check(
    (adult['static_policy'] as Map)['adult_source_classified'] == true &&
        (mixed['static_policy'] as Map)['adult_source_classified'] == false,
    'mixed categories alone must not label the entire source adult',
  );
  check(
    (mixed['historical_category_observations'] as List)
            .cast<Map>()
            .single['explicit_unique_path_count'] ==
        4,
    'mixed historical category metadata missing',
  );
  final source560 = find(
    'bca6e55770d00d422fc5ca90194c062433fd5955601b573c28cc5533a22f4bf4',
  );
  final review = (source560['specialized_reading_observations'] as List)
      .cast<Map>()
      .single;
  check(
    review['toc_body_state'] == 'timeout_unknown' &&
        review['complete_reading_chain_verified'] == null,
    '560 full reading must remain unverified',
  );
  final history = document['adult_category_historical_ledger_reference'] as Map;
  check(
    history['git_commit'] == '6c18b625ee81176c130aef6c33bd6dd3ee5159f1' &&
        history['verified_from_git_object'] == true,
    'adult category evidence must use the historical Git snapshot',
  );
}
