// Run with `dart tool/test_audit_book_source_ledger.dart`; no Flutter or network.
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/legado_source_fingerprint.dart';

import 'audit_book_source_ledger.dart' as ledger;
import 'book_source_ledger_recent_evidence.dart' as recent;
import 'book_source_ledger_nov16_evidence.dart' as nov16;
import 'book_source_ledger_com_rdap.dart' as com;

part 'book_source_ledger_replay_cases.dart';

void check(bool condition, String message) {
  if (!condition) throw StateError(message);
}

BookSource source(String endpoint) => BookSource.fromJson({
  'name': 'fixture',
  'kind': 'text',
  'format': 'html',
  'url': endpoint,
  'legado': {'search': '/search?q={{key}}', 'rules': <String, String>{}},
});

void checkCommunityRelations() {
  final current = source('https://www.example.com/');
  final collision = source('https://example.com/');
  check(collision.id == current.id, 'fixture needs the legacy ID collision');
  final observation = ledger.HostObservation(
    'www.example.com',
    {current.id},
    {17},
    {},
  );
  check(observation.matches(current, {17}), 'exact identity must match');
  check(
    !observation.matches(collision, {17}),
    'ID collision must not cross hosts',
  );
  final sameHostOtherId = BookSource.fromJson({
    ...current.toJson(),
    'sourceKey': 'fixture:other-id',
  });
  final idOnly = ledger.HostObservation(
    current.endpoint.host,
    {current.id},
    {},
    {},
  );
  check(
    sameHostOtherId.id != current.id && !idOnly.matches(sameHostOtherId, {}),
    'same host must not substitute for the selected source ID',
  );
  final indexOnly = ledger.HostObservation('www.example.com', {}, {17}, {});
  check(
    !indexOnly.matches(current, {18}),
    'unrelated record index must not match',
  );
  final evidence = {
    'comparison': {
      'categories': {
        'malware': {
          'selected_sources_by_relation': {
            'exact_endpoint': [
              {
                'source_id': current.id,
                'source_endpoint_host': current.endpoint.host,
                'selected_record_index': 17,
                'signals': [
                  {
                    'catalog_host': 'www.example.com',
                    'listed_domain': 'www.example.com',
                    'relation': 'exact',
                    'fields': ['selected_imported_host'],
                  },
                  {
                    'catalog_host': 'www.example.com',
                    'listed_domain': 'example.com',
                    'relation': 'listed_parent',
                    'fields': ['selected_imported_host'],
                  },
                  {
                    'catalog_host': 'static.example.com',
                    'listed_domain': 'example.com',
                    'relation': 'listed_parent',
                    'fields': ['ruleContent.content'],
                  },
                ],
              },
            ],
            'listed_parent_endpoint': <Object>[],
            'other_fields_only': <Object>[],
          },
        },
      },
    },
  };
  final clues = ledger.communityClues(evidence, current, 18);
  check(clues['exact_endpoint']!.length == 1, 'exact endpoint signal missing');
  check(
    clues['listed_parent_of_endpoint']!.length == 1,
    'parent domain signal missing',
  );
  check(
    clues['other_fields_only']!.length == 1,
    'separate rule-field signal missing',
  );
  check(
    clues.values
        .expand((items) => items)
        .every((row) => row['matches_current_selected_record'] == false),
    'older selected-record evidence must remain explicitly historical',
  );
  final historicalFlags = ledger.communityReviewFlags(clues);
  for (final relation in [
    'exact_endpoint',
    'listed_parent_of_endpoint',
    'other_fields_only',
  ]) {
    check(
      historicalFlags['community_${relation}_current_selected_raw'] == false,
      'stale record 17 must not become a current record 18 hit',
    );
    check(
      historicalFlags['community_${relation}_other_historical_raw'] == true,
      'stale record must remain visible as a historical clue',
    );
  }
  final currentFlags = ledger.communityReviewFlags(
    ledger.communityClues(evidence, current, 17),
  );
  check(
    currentFlags['community_exact_endpoint_current_selected_raw'] == true,
    'matching selected record should be associated',
  );
  check(
    currentFlags['community_exact_endpoint_other_historical_raw'] == false,
    'current record must not be labeled historical',
  );
  check(
    ledger
        .communityClues(evidence, collision, 17)
        .values
        .every((items) => items.isEmpty),
    'same ID on a different endpoint must not inherit list clues',
  );
}

void checkObservationSemantics() {
  final response = ledger.networkObservation(
    evidence: 'fixture.json',
    method: 'GET',
    path: '/',
    endpoint: Uri.parse('https://example.com'),
    row: {
      'status': 200,
      'classification': 'http_200',
      'title': 'DO NOT COPY TITLE',
      'body': 'DO NOT COPY BODY',
      'sample': {
        'adult_signals': <String>[],
        'betting_signals': ['signal'],
      },
      'visible_text_clues': {
        'photography_or_sexy': [
          {'word': 'DO NOT COPY WORD', 'excerpt': 'DO NOT COPY EXCERPT'},
        ],
      },
    },
  );
  check(
    response['path_relation'] == 'endpoint_path',
    'empty endpoint path represents the root',
  );
  check(
    response['failure_category'] == null,
    'HTTP classification is not a failure',
  );
  check(
    response['adult_text_clue_recorded'] == false,
    'explicit empty clue list must be retained',
  );
  check(
    response['gambling_text_clue_recorded'] == true,
    'recorded text clue missing',
  );
  check(
    response['photography_or_sexy_text_clue_recorded'] == true,
    'recorded photography clue missing',
  );
  check(
    !jsonEncode(response).contains('DO NOT COPY'),
    'page title or body leaked',
  );
  final timeout = ledger.networkObservation(
    evidence: 'fixture.json',
    method: 'HEAD',
    path: '/',
    row: {'error': 'TimeoutError: timed out'},
  );
  final unknown = ledger.networkObservation(
    evidence: 'fixture.json',
    method: 'GET',
    path: '/',
    row: {},
  );
  check(
    timeout['outcome'] == 'no_http_response_recorded',
    'timeout is no response',
  );
  check(
    unknown['outcome'] == 'status_and_failure_not_recorded',
    'unrecorded is unknown',
  );
  check(
    unknown['adult_text_clue_recorded'] == null,
    'no sample cannot mean no adult text',
  );
  check(
    unknown['photography_or_sexy_text_clue_recorded'] == null,
    'no sample cannot mean no photography clue',
  );
  check(
    ledger.networkCoverage([]) == 'no_observation',
    'empty observation set',
  );
  check(
    ledger.networkCoverage([unknown]) == 'status_and_failure_not_recorded',
    'unknown coverage',
  );
  check(
    ledger.networkCoverage([timeout]) == 'no_response_recorded',
    'no-response coverage',
  );
  check(
    ledger.networkCoverage([response, timeout]) ==
        'response_and_no_response_recorded',
    'responses and no-responses must both remain visible',
  );
}

void checkScanAndDescriptionStates() {
  check(
    ledger.amsiDetectionRecorded([]) == null,
    'no AMSI scan must stay unknown',
  );
  check(
    ledger.amsiDetectionRecorded([
          {
            'root_scan_classification': 'not_scanned_or_unknown',
            'inline_detection_recorded': null,
          },
        ]) ==
        null,
    'an unscanned sample is not a negative',
  );
  check(
    ledger.amsiDetectionRecorded([
          {
            'root_scan_classification': 'not_detected',
            'inline_detection_recorded': null,
          },
        ]) ==
        false,
    'bounded non-detection should be recorded',
  );
  check(
    ledger.amsiDetectionRecorded([
          {
            'root_scan_classification': 'not_detected',
            'inline_detection_recorded': true,
          },
        ]) ==
        true,
    'inline detection must not be lost',
  );
  check(
    ledger.homepageDescriptionAdult(null) == null,
    'missing description must stay unknown',
  );
  check(
    ledger.homepageDescriptionAdult('一般小说书站') == false,
    'unmarked description clue',
  );
  check(
    ledger.homepageDescriptionAdult('免费的在线成人黄色小说站') == true,
    'reviewed adult description clue',
  );
}

void checkSelectedVersionComparison() {
  final old = source('https://www.example.com/');
  final withAdultEvidence = BookSource.fromJson({
    ...old.toJson(),
    'adultEvidence': true,
  });
  final otherRules = BookSource.fromJson({
    ...old.toJson(),
    'legado': {...old.legado!.toJson(), 'search': '/changed?q={{key}}'},
  });
  check(
    ledger.selectedVersionMatches(old, withAdultEvidence),
    'adult evidence union is allowed',
  );
  check(
    !ledger.selectedVersionMatches(withAdultEvidence, old),
    'adult evidence cannot be lost',
  );
  check(otherRules.id == old.id, 'changed rule fixture must have the same ID');
  check(
    !ledger.selectedVersionMatches(old, otherRules),
    'same-ID wrong rule version must be rejected',
  );
}

void checkExactCurrentDoh() {
  final registry = {
    'current_public_doh_observations': [
      {'host': 'example.com', 'classification': 'control'},
      {'host': 'taotaoshu8.com', 'classification': 'parent'},
      {'host': 'm.taotaoshu8.com', 'classification': 'sibling'},
      {'host': 'www.taotaoshu8.com', 'classification': 'exact'},
    ],
  };
  final exact = ledger.currentDohObservations(registry, 'www.taotaoshu8.com');
  check(exact.length == 1, 'only the exact queried host can be linked');
  check(
    exact.single['classification'] == 'exact',
    'wrong current DNS observation',
  );
  check(
    exact.single['queried_host'] == 'www.taotaoshu8.com',
    'wrong queried host',
  );
  check(
    ledger.currentDohObservations(registry, 'absent.invalid').isEmpty,
    'missing host must stay unknown',
  );
}

void checkInputFingerprints() {
  final lf = utf8.encode('packages:\n  fixture: value\n');
  final crlf = utf8.encode('packages:\r\n  fixture: value\r\n');
  final changed = utf8.encode('packages:\r\n  fixture: changed\r\n');
  check(
    ledger.inputFingerprint('pubspec.lock', lf) ==
        ledger.inputFingerprint('pubspec.lock', crlf),
    'lockfile fingerprint must be independent of CRLF checkout',
  );
  check(
    ledger.inputFingerprint('pubspec.lock', lf) !=
        ledger.inputFingerprint('pubspec.lock', changed),
    'lockfile content changes must remain detectable',
  );
  check(
    ledger.inputFingerprint('evidence.json', lf) !=
        ledger.inputFingerprint('evidence.json', crlf),
    'evidence must retain its original byte-level fingerprint',
  );
  check(
    ledger.inputFingerprint('evidence.json', crlf) ==
        sha256.convert(crlf).toString(),
    'ordinary evidence digest must use the original bytes',
  );
}

recent.RecentLedgerEvidence loadRecentEvidence() {
  final data = <String, Map>{};
  for (final name in [
    'legado-rdap-net-sample-20261115.json',
    'legado-amsi-redirect-recheck-20261115.json',
    'legado-adult-category-recheck-20261115.json',
    'legado-560xs-recheck-20261115.json',
  ]) {
    data[name] =
        jsonDecode(File('docs/implementation/$name').readAsStringSync()) as Map;
  }
  return recent.readRecentEvidence(data, ledger.networkObservation);
}

void checkRecentRegistry(recent.RecentLedgerEvidence evidence) {
  const id = 'ca828313e6ceaa40c92460bc887e80428500586838f387e9dee325a104768804';
  final records = recent.selectRecentEvidence(
    evidence.registry,
    id,
    'www.feiyuefw.net',
    466,
  );
  final rdap = records
      .where((item) => item['observation_kind'] == 'rdap_registered_domain')
      .toList();
  check(
    rdap.where((item) => item['http_status'] == 404).length == 2,
    'both registry 404 observations must remain visible',
  );
  check(
    rdap
            .where(
              (item) =>
                  item['http_status'] == null &&
                  item['error_type'] == 'URLError',
            )
            .length ==
        2,
    'registry request errors must remain unknown',
  );
  check(
    records.every(
      (item) => item['matches_current_selected_raw_record'] == true,
    ),
    'expected current source index association',
  );
  check(
    recent
        .selectRecentEvidence(evidence.registry, id, 'feiyuefw.net', 466)
        .isEmpty,
    'registry evidence cannot cross exact endpoint hosts',
  );
  final stale = recent.selectRecentEvidence(
    evidence.registry,
    id,
    'www.feiyuefw.net',
    467,
  );
  check(
    stale.every((item) => item['matches_current_selected_raw_record'] == false),
    'historical source-version mismatch must remain explicit',
  );
  const counterexample =
      '955dc0ed76b43c148ce8afdfdb54faf7f6ee4a8ac3d51081184b43c2697e935e';
  final registered = recent.selectRecentEvidence(
    evidence.registry,
    counterexample,
    'afdian.net',
    3252,
  );
  check(
    registered
            .where((item) => item['classification'] == 'matching_domain_object')
            .length ==
        2,
    'registered-domain counterexample missing',
  );
}

void checkRecentRedirects(recent.RecentLedgerEvidence evidence) {
  const id = '99dec828e154116574529a7c8013e0e1d08c12ccb01ffa57a1da3ee7aebb8654';
  final events = recent
      .selectRecentEvidence(evidence.network, id, 'bbs.fanfanu.com', 168)
      .where(
        (item) =>
            item['evidence'] == 'legado-amsi-redirect-recheck-20261115.json',
      )
      .toList();
  check(
    events.length == 1 && events.single['http_status'] == 302,
    'later redirect observation missing',
  );
  check(
    events.single['additional_amsi_scan_performed'] == false,
    'redirect must not be represented as a new AMSI scan',
  );
  check(
    recent
        .selectRecentEvidence(evidence.network, id, 'www.fanfanu.com', 168)
        .isEmpty,
    'redirect evidence cannot cross sibling hosts',
  );
}

void checkRecentAdultCategories(recent.RecentLedgerEvidence evidence) {
  const adultId =
      '1f9aaa829a5d0312520cbcce9a4b9b84c7c12cd1d9f0adc6faecb042a9b15c17';
  const mixedId =
      '68051e1286ea64cd9e4dd6d05fd5f3ed286ade6837c4fff648aeb9b016e735cd';
  final adult = recent
      .selectRecentEvidence(evidence.network, adultId, 'zhanvxs.net', 4653)
      .single;
  final mixed = recent
      .selectRecentEvidence(evidence.network, mixedId, '123xiaoqiang.me', 4464)
      .single;
  check(
    adult['adult_text_clue_recorded'] == true &&
        mixed['adult_text_clue_recorded'] == false,
    'two reviewed homepage descriptions must remain distinct',
  );
  final mixedCategories = recent
      .selectRecentEvidence(
        evidence.categories,
        mixedId,
        '123xiaoqiang.me',
        4464,
      )
      .single;
  check(
    mixedCategories['explicit_unique_path_count'] == 4 &&
        mixedCategories['current_normalized_categories_may_differ'] == true,
    'mixed historical category evidence missing',
  );
  check(
    !jsonEncode(adult).contains('description_excerpt'),
    'homepage description must not be copied',
  );
  check(
    recent
        .selectRecentEvidence(
          evidence.categories,
          adultId,
          'www.zhanvxs.net',
          4653,
        )
        .isEmpty,
    'adult evidence cannot cross hosts even if an ID collides',
  );
}

void checkRecent560Review(recent.RecentLedgerEvidence evidence) {
  const id = 'bca6e55770d00d422fc5ca90194c062433fd5955601b573c28cc5533a22f4bf4';
  final review = recent
      .selectRecentEvidence(evidence.reading, id, 'www.560xs.com', 282)
      .single;
  check(
    review['experimental_post_books'] == 1 &&
        review['post_result_detail_fetched'] == false,
    'POST result must remain separate from other book samples',
  );
  check(
    review['toc_http_status'] == 200 &&
        review['toc_body_state'] == 'timeout_unknown' &&
        review['toc_chapters_verified'] == null &&
        review['complete_reading_chain_verified'] == null,
    'response headers cannot imply a verified table of contents or reading chain',
  );
  check(
    review['old_parsed_content_characters'] == 0 &&
        review['page_scripts_executed'] == false &&
        review['content_safety_verified'] == null,
    'content sample must not imply reading or safety',
  );
  final events = recent.selectRecentEvidence(
    evidence.network,
    id,
    'www.560xs.com',
    282,
  );
  check(
    events.any(
      (item) =>
          item['path'] == '/xs/isookbj/mulu_1.html' &&
          item['http_status'] == 200 &&
          item['failure_category'] == 'timeout',
    ),
    'body timeout following HTTP headers must be retained',
  );
  check(
    recent
        .selectRecentEvidence(evidence.reading, '0' * 64, 'www.560xs.com', 282)
        .isEmpty,
    'same host with different ID cannot inherit the specialized review',
  );
}

void checkComRdapEvidence() {
  final evidence =
      jsonDecode(
            File(
              'docs/implementation/${com.comRdapEvidenceFile}',
            ).readAsStringSync(),
          )
          as Map;
  final prior =
      jsonDecode(
            File(
              'docs/implementation/legado-doh-reviewed-20261115.json',
            ).readAsStringSync(),
          )
          as Map;
  final references = evidence['input_references'] as Map;
  final hashes = <String, String>{};
  for (final key in [
    'catalog_archive',
    'catalog_manifest',
    'host_recheck',
    'doh_reviewed',
    'previous_rdap',
  ]) {
    final reference = references[key] as Map;
    final path = reference['path'] as String;
    hashes[path] = sha256.convert(File(path).readAsBytesSync()).toString();
  }
  final rows =
      (jsonDecode(
                utf8.decode(
                  BZip2Decoder().decodeBytes(
                    File(
                      'assets/catalogs/books/legado/catalog.json.bz2',
                    ).readAsBytesSync(),
                  ),
                ),
              )
              as Map)['records']
          as List;
  final linked = com.readComRdapEvidence(evidence, hashes, prior, rows);
  checkComRdapAssociation(linked, rows);
  checkComRdapTampering(evidence, hashes, prior, rows);
}

void checkComRdapAssociation(com.ComRdapLedgerEvidence evidence, List rows) {
  final old = parseBookSourceRecord(rows[123]);
  final values = com.selectComRdapEvidence(evidence, old, 123);
  final rdap = values
      .where(
        (item) =>
            item['observation_kind'] ==
            'official_rdap_registered_domain_context',
      )
      .toList();
  final exact = values
      .where(
        (item) => item['observation_kind'] == 'public_doh_exact_endpoint_host',
      )
      .toList();
  final parent = values
      .where(
        (item) =>
            item['observation_kind'] == 'public_doh_registered_domain_context',
      )
      .toList();
  final previous = values
      .where(
        (item) =>
            item['observation_kind'] ==
            'previous_public_doh_exact_endpoint_host',
      )
      .toList();
  check(
    rdap.length == 2 &&
        rdap.every(
          (item) =>
              item['http_status'] == 404 &&
              item['classification'] == 'http_404_empty_body' &&
              item['error_code'] == null,
        ),
    'both empty-body 404 responses must remain distinct from registered objects',
  );
  check(
    exact.length == 8 &&
        exact.every(
          (item) =>
              item['queried_host'] == 'www.aslwx.com' &&
              item['classification'] == 'nxdomain' &&
              item['dns_rcode'] == 3,
        ),
    'old endpoint observations must only describe the exact host',
  );
  check(
    parent.length == 8 &&
        parent.every(
          (item) =>
              item['queried_host'] == 'aslwx.com' &&
              item['host_relation'] == 'registered_domain_context',
        ),
    'registered-domain DoH observations must remain separate from endpoint-host DNS',
  );
  check(
    previous.length == 4 &&
        values.every(
          (item) =>
              item['matches_current_selected_raw_record'] == true &&
              item['matches_current_full_endpoint'] == true &&
              item['matches_current_normalized_legado_rule'] == true &&
              item['site_security_verified'] == null,
        ),
    'historical identity, rule and unknown safety state must remain explicit',
  );
  final alternateHost = BookSource.fromJson({
    ...old.toJson(),
    'url': 'https://aslwx.com/',
  });
  check(
    alternateHost.id == old.id &&
        com.selectComRdapEvidence(evidence, alternateHost, 123).isEmpty,
    'same legacy ID cannot transfer evidence to a sibling host',
  );
  final otherId = BookSource.fromJson({
    ...old.toJson(),
    'sourceKey': 'another-source',
  });
  check(
    otherId.id != old.id &&
        com.selectComRdapEvidence(evidence, otherId, 123).isEmpty,
    'same host cannot transfer evidence to another ID',
  );
  final changed = BookSource.fromJson({
    ...old.toJson(),
    'legado': {...old.legado!.toJson(), 'search': '/new?q={{key}}'},
  });
  final changedRows = com.selectComRdapEvidence(evidence, changed, 123);
  check(
    changed.id == old.id &&
        changedRows.isNotEmpty &&
        changedRows.every(
          (item) => item['matches_current_normalized_legado_rule'] == false,
        ),
    'same-ID rule revision must keep the observation historical',
  );
  final differentPath = BookSource.fromJson({
    ...old.toJson(),
    'url': 'https://www.aslwx.com/other',
  });
  final differentPathRows = com.selectComRdapEvidence(
    evidence,
    differentPath,
    123,
  );
  check(
    differentPath.id == old.id &&
        differentPathRows.isNotEmpty &&
        differentPathRows.every(
          (item) => item['matches_current_full_endpoint'] == false,
        ),
    'same-host changed endpoint must not match the historical endpoint',
  );
  check(
    com
        .selectComRdapEvidence(evidence, old, 124)
        .every((item) => item['matches_current_selected_raw_record'] == false),
    'different selected index must remain explicitly historical',
  );
  final registered = parseBookSourceRecord(rows[326]);
  final registeredRows = com.selectComRdapEvidence(evidence, registered, 326);
  check(
    registeredRows
                .where(
                  (item) => item['classification'] == 'matching_domain_object',
                )
                .length ==
            2 &&
        registeredRows.any(
          (item) =>
              item['classification'] == 'provider_timeout' &&
              item['http_status'] == null &&
              item['dns_rcode'] == null &&
              item['host_relation'] == 'registered_domain_context',
        ),
    'registered-domain responses and DoH timeouts must remain distinct',
  );
}

void checkComRdapTampering(
  Map original,
  Map<String, String> hashes,
  Map prior,
  List rows,
) {
  Map copy() => jsonDecode(jsonEncode(original)) as Map;
  void rejects(void Function(Map) modify, String reason) {
    final changed = copy();
    modify(changed);
    var rejected = false;
    try {
      com.readComRdapEvidence(changed, hashes, prior, rows);
    } on FormatException {
      rejected = true;
    }
    check(rejected, reason);
  }

  rejects(
    (value) => (value['input_references']['catalog_archive'] as Map)['sha256'] =
        '0' * 64,
    'different archive digest must be rejected',
  );
  rejects(
    (value) =>
        (value['input_references']['source_ledger_historical_git']
                as Map)['sha256'] =
            '0' * 64,
    'different historical Git object digest must be rejected',
  );
  rejects(
    (value) =>
        (value['candidates'][0]['selected_sources'][0] as Map)['source_id'] =
            '0' * 64,
    'altered selected source ID must be rejected',
  );
  rejects(
    (value) =>
        (value['candidates'][0]['selected_sources'][0]
                as Map)['normalized_legado_sha256'] =
            '0' * 64,
    'altered historical normalized rule must be rejected',
  );
  rejects(
    (value) => (value['candidates'][0] as Map)['old_source_host'] =
        'wrong.biqugedd.com',
    'altered old host must be rejected',
  );
  rejects(
    (value) =>
        (value['candidates'][0]['previous_public_doh'][0] as Map)['dns_rcode'] =
            0,
    'altered previous DoH observation must be rejected',
  );
  rejects((value) {
    final samples = (value['rounds'][0]['observations'] as List).cast<Map>();
    samples.firstWhere((item) => item['host'] == 'm.biqugedd.com')['host'] =
        'biqugedd.com';
  }, 'a host observation cannot be transferred to its parent');
  rejects(
    (value) {
      final samples = (value['rounds'][0]['observations'] as List).cast<Map>();
      final sample = samples.firstWhere(
        (item) => item['host'] == 'm.biqugedd.com',
      );
      sample['classification'] = 'noerror_no_address';
      sample['dns_rcode'] = 0;
    },
    'a coherent but altered DoH classification must disagree with the recorded summary',
  );
  rejects((value) {
    final samples = (value['rounds'][0]['observations'] as List).cast<Map>();
    final sample = samples.firstWhere((item) => item['domain'] == 'aslwx.com');
    sample['classification'] = 'matching_domain_object';
    sample['http_status'] = 200;
    sample['rdap_object_matches'] = true;
  }, 'a 404 cannot be silently replaced by a registered-domain observation');
}

void checkNov16ExactAssociation() {
  final current = source('https://www.example.com/');
  final sibling = source('https://example.com/');
  check(current.id == sibling.id, 'fixture must exercise legacy ID collision');
  final evidence = nov16.Nov16LedgerEvidence();
  evidence.add(evidence.adultReview, current.id, current.endpoint.host, 17, {
    'historical_normalized_legado_sha256': legadoSourceFingerprint(
      current.legado!,
    ),
  });
  final matching = nov16.selectNov16Evidence(evidence.adultReview, current, 17);
  check(
    matching.length == 1 &&
        matching.single['matches_current_normalized_legado_rule'] == true,
    'exact ID, host, index and normalized rule must match',
  );
  check(
    nov16.selectNov16Evidence(evidence.adultReview, sibling, 17).isEmpty,
    'same ID must not transfer evidence to another endpoint host',
  );
  check(
    nov16.selectNov16Evidence(evidence.adultReview, current, 18).isEmpty,
    'evidence must not transfer to another selected raw record',
  );
  final sameHostOtherId = BookSource.fromJson({
    ...current.toJson(),
    'sourceKey': 'independent-source',
  });
  check(
    sameHostOtherId.id != current.id &&
        nov16
            .selectNov16Evidence(evidence.adultReview, sameHostOtherId, 17)
            .isEmpty,
    'same host and index must not transfer evidence to another ID',
  );
  final revised = BookSource.fromJson({
    ...current.toJson(),
    'legado': {...current.legado!.toJson(), 'search': '/new?q={{key}}'},
  });
  check(revised.id == current.id, 'fixture must keep source identity');
  check(
    nov16
            .selectNov16Evidence(evidence.adultReview, revised, 17)
            .single['matches_current_normalized_legado_rule'] ==
        false,
    'same-ID changed rule must remain explicitly historical',
  );
  evidence.add(evidence.reading, current.id, current.endpoint.host, 17, {
    'historical_search_rule_sha256': sha256
        .convert(utf8.encode(current.legado!.search))
        .toString(),
    'historical_rule_sha256': <String, String>{},
  });
  check(
    nov16
                .selectNov16Evidence(evidence.reading, current, 17)
                .single['matches_current_normalized_pilot_rules'] ==
            true &&
        nov16
                .selectNov16Evidence(evidence.reading, revised, 17)
                .single['matches_current_normalized_pilot_rules'] ==
            false,
    'pilot observations must report later source-rule changes',
  );
  var rejected = false;
  try {
    nov16.verifiedHistoricalGitObject({
      'git_commit': '6c18b625ee81176c130aef6c33bd6dd3ee5159f1',
      'path': 'docs/implementation/legado-source-ledger-20261115.json',
      'sha256': '0' * 64,
    }, 'docs/implementation/legado-source-ledger-20261115.json');
  } on FormatException {
    rejected = true;
  }
  check(rejected, 'historical Git digest mismatch must be rejected');
  final data = <String, Map>{};
  for (final file in [
    nov16.uaaEvidenceFile,
    nov16.equivalentEvidenceFile,
    nov16.twoChainEvidenceFile,
  ]) {
    data[file] =
        jsonDecode(File('docs/implementation/$file').readAsStringSync()) as Map;
  }
  rejected = false;
  try {
    nov16.readNov16Evidence(
      data,
      [],
      '0' * 64,
      '0' * 64,
      ledger.networkObservation,
    );
  } on FormatException {
    rejected = true;
  }
  check(rejected, 'historical evidence must reject a different source archive');
}

void checkNoPageContent(Object? value) {
  const forbidden = {
    'body',
    'html',
    'title',
    'description',
    'cookie',
    'headers',
  };
  if (value is Map) {
    for (final entry in value.entries) {
      check(
        !forbidden.contains(entry.key),
        'unexpected raw page field ${entry.key}',
      );
      checkNoPageContent(entry.value);
    }
  } else if (value is List) {
    for (final item in value) {
      checkNoPageContent(item);
    }
  }
}

void checkActualReplay() {
  final root = Directory.systemTemp.createTempSync('zero-player-ledger-test-');
  final outputs = [
    File('${root.path}/first.json'),
    File('${root.path}/second.json'),
  ];
  try {
    for (final output in outputs) {
      final process = Process.runSync(Platform.resolvedExecutable, [
        'tool/audit_book_source_ledger.dart',
        output.path,
      ], workingDirectory: Directory.current.path);
      check(process.exitCode == 0, 'offline ledger failed: ${process.stderr}');
    }
    final first = outputs.first.readAsBytesSync();
    final second = outputs.last.readAsBytesSync();
    check(
      sha256.convert(first) == sha256.convert(second),
      'same inputs must yield identical output bytes',
    );
    final document = jsonDecode(utf8.decode(first)) as Map;
    final rows = (document['sources'] as List).cast<Map>();
    checkReplaySelection(rows);
    checkReplayClues(rows);
    checkReplayPilot(rows);
    checkReplayNetwork(rows, document);
    checkReplayRecent(rows, document);
    checkReplayNov16(rows, document);
    checkReplayComRdap(rows, document);
    checkReplayLaterHeadAndTopCc(rows, document);
    checkReplayTargetedAndRecovered(rows);
    checkReplayThreeRedirects(rows);
  } finally {
    for (final output in outputs) {
      if (output.existsSync()) output.deleteSync();
    }
    root.deleteSync();
  }
}

void main() {
  checkCommunityRelations();
  checkObservationSemantics();
  checkScanAndDescriptionStates();
  checkExactCurrentDoh();
  checkInputFingerprints();
  checkSelectedVersionComparison();
  final recentEvidence = loadRecentEvidence();
  checkRecentRegistry(recentEvidence);
  checkRecentRedirects(recentEvidence);
  checkRecentAdultCategories(recentEvidence);
  checkRecent560Review(recentEvidence);
  checkNov16ExactAssociation();
  checkComRdapEvidence();
  checkActualReplay();
  stdout.writeln('book source ledger offline checks passed');
}
