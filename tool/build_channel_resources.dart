// Offline only. The legacy inputs remain available to regression tests.
// Run with flutter test tool/build_channel_resources.dart [--dart-define=CHECK=true].
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/bundled_book_policy.dart';
import 'package:zero_player/features/live/data/live_playlist_parser.dart';
import 'package:zero_player/features/live/data/m3u_parser.dart';
import 'package:zero_player/features/live/data/playlist_channels.dart';
import 'package:zero_player/features/music/data/music_discovery_sources.dart';
import 'package:zero_player/features/music/data/music_repository.dart';
import 'package:zero_player/features/music/data/myfreemp3_client.dart';
import 'package:zero_player/features/music/data/public_music_sources.dart';
import 'package:zero_player/features/music/domain/music_track.dart';
import 'package:zero_player/features/publications/data/publication_sources.dart';
import 'package:zero_player/features/radio/data/radio_subscription_file.dart';
import 'package:zero_player/features/radio/domain/radio_subscription.dart';
import 'package:zero_player/features/sources/data/catalog_parser.dart';
import 'package:zero_player/features/sources/domain/source_identity.dart';
import 'package:zero_player/features/supervision/domain/adult_source_evidence.dart';
import 'package:zero_player/features/supervision/domain/content_classification.dart';

const root = 'resources/channels';
const books = 'assets/catalogs/books';
const pretty = JsonEncoder.withIndent('  ');
const check = bool.fromEnvironment('CHECK');
const stage = bool.fromEnvironment('STAGE_FULL');

dynamic read(String path) => jsonDecode(File(path).readAsStringSync());

void write(String path, List<int> bytes) {
  final file = File(path);
  if (check && !path.startsWith('build/')) {
    expect(
      sha256.convert(file.readAsBytesSync()),
      sha256.convert(bytes),
      reason: path,
    );
    return;
  }
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes);
}

void output(String path, Object data) =>
    write(path, utf8.encode('${pretty.convert(data)}\n'));
String prefix(bool full) =>
    full ? 'build/channel-profiles/full' : 'assets/channels/green';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'export channel files and verify both profiles',
    () {
      video();
      reading();
      if (!stage) {
        broadcasts();
        nativeAdapters();
      }
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

void video() {
  const selected = {
    'https://kanju3.com/': '看剧AI',
    'https://wu5mv.com/': '555电影',
    'https://360zy.com/api.php/provide/vod/': '360资源站',
    'https://tv.lxyy.club/': '洛雪TV',
    'https://api.guangsuapi.com/api.php/provide/vod/at/xml': '光速资源',
    'http://zuidazy.me/api.php/provide/vod/': '最大资源采集网',
  };
  final adultHosts =
      (read('tool/excluded_video_hosts.json')['hostSha256'] as List)
          .cast<String>()
          .toSet();
  bool excludedHost(String host) {
    final labels = host
        .toLowerCase()
        .replaceFirst(RegExp(r'\.$'), '')
        .split('.');
    for (var i = 0; i < labels.length - 1; i++) {
      final key = sha256
          .convert(utf8.encode(labels.skip(i).join('.')))
          .toString();
      if (adultHosts.contains(key)) return true;
    }
    return false;
  }

  final audit = {
    for (final r in read('assets/source_audit.json')['results']) r['url']: r,
  };
  final rows = [
    {'name': '看剧AI', 'kind': 'kanju', 'url': 'https://kanju3.com/'},
    {'name': '555电影', 'kind': 'macCmsHtml', 'url': 'https://wu5mv.com/'},
    ...read('assets/awesome_zhuiju_verified.json')['sources'] as List,
    ...read('assets/catalogs/maccms/Site.json') as List,
    for (final url in read('assets/source_candidates.json')['urls'])
      {'name': audit[url]?['name'] ?? Uri.parse(url).host, 'url': url},
  ];
  final origin = Uri.https('local-import.invalid');
  final parsed = const JsonSourceCatalogParser().parse(
    jsonEncode(rows),
    origin,
  );
  final safe = <String, Map>{};
  for (final s in parsed.sources) {
    final host = s.endpoint.host;
    if (s.classification == 'adult' ||
        knownAdultHost(host) ||
        excludedHost(host) ||
        adultContent(s.name) ||
        adultContent(audit['${s.endpoint}']?['siteTitle']?.toString() ?? '')) {
      continue;
    }
    final url = '${s.endpoint}';
    safe[url] = {
      'name': selected[url] ?? s.name,
      'kind': s.kind.name,
      'url': url,
      'classification': s.classification,
      'enabled': selected.containsKey(url),
    };
  }
  final green = [for (final url in selected.keys) safe[url]!];
  final full = [
    ...green,
    for (final entry in safe.entries)
      if (!selected.containsKey(entry.key)) entry.value,
  ];
  for (final expanded in [false, true]) {
    final sources = expanded ? full : green;
    final data = {
      'schema': 'zero-player/video-sources',
      'version': 1,
      'sources': sources,
    };
    final validated = const JsonSourceCatalogParser().parse(
      jsonEncode(data),
      origin,
    );
    expect(validated.sources.length, sources.length);
    expect(validated.diagnostics, isEmpty);
    expect(
      validated.sources
          .map((s) => sourceIdentity(s.kind.name, s.endpoint))
          .toSet()
          .length,
      sources.length,
    );
    output('${prefix(expanded)}.video.json', data);
    if (expanded && !stage) output('$root/video/sources.json', data);
  }
  if (!stage) {
    output('$root/video/tvbox.json', read('assets/tvbox_candidates.json'));
  }
}

void reading() {
  final fixed = [
    ...read('$books/verified.json') as List,
    ...read('$books/website-sources.json') as List,
  ].cast<Map>();
  final reviewed = [
    for (final row in read('$books/reviewed-domain-updates.json')['updates'])
      BookSource.fromJson(row['source'], builtin: true),
  ];
  expect(reviewed.every(distributableBookSource), isTrue);
  final manifest = read('$books/legado/runtime.json') as Map;
  final input = File('$books/legado/runtime.json.gz').readAsBytesSync();
  expect(sha256.convert(input).toString(), manifest['archiveSha256']);
  final archive = jsonDecode(utf8.decode(gzip.decode(input))) as Map;
  final rows = (archive['records'] as List)
      .cast<Map>()
      .map((r) => BookSource.fromJson(r))
      .toList();
  // Discovery needs category labels and listing paths, not the optional reader.
  final qidian = rows.singleWhere(
    (s) => s.name == '起点中文' && s.endpoint.host == 'www.qidian.com',
  );
  output('$books/qidian-sections.json', [
    for (final item in qidian.legado!.categories)
      if (item.address.startsWith('/all?') ||
          item.address.startsWith('/mm/all?'))
        item.toJson(),
  ]);
  final all = (archive['all'] as List).cast<int>();
  final restricted = {
    for (final s in rows)
      if (!distributableBookSource(s)) s.id,
  };
  final restrictedHosts = {
    for (final s in rows)
      if (restricted.contains(s.id)) s.endpoint.host,
  };
  final allowed = all
      .where(
        (index) =>
            !restricted.contains(rows[index].id) &&
            !restrictedHosts.contains(rows[index].endpoint.host),
      )
      .toSet();
  final builtins = fixed
      .map((r) => BookSource.fromJson(r, builtin: true))
      .where(distributableBookSource)
      .toList();
  const names = {
    '新人漫画': '新人漫画',
    'UU看书': 'UU看书',
    '速读谷': '速读谷',
    '影书小说': '影书网',
    '笔趣阁（biquge.xin）': '笔趣阁',
    '古龙全集': '古龙全集',
  };
  for (final expanded in [false, true]) {
    final base = prefix(expanded);
    final profiles = [
      for (final s in builtins)
        if (expanded || names.containsKey(s.name) || s.kind == BookKind.audio)
          {
            ...s.toJson(),
            if (names.containsKey(s.name)) ...{
              'name': names[s.name],
              'defaultEnabled': true,
            } else if (s.kind != BookKind.audio)
              'defaultEnabled': false,
          },
    ];
    expect(
      profiles.where((r) => r['kind'] == 'text' && r['defaultEnabled'] == true),
      hasLength(5),
    );
    output('$base.books.json', profiles);
    _writeRuntime(base, archive, manifest, [
      for (final i in allowed)
        if (expanded || rows[i].kind == BookKind.audio) rows[i],
    ], rows);
  }
  if (stage) return;
  final exported = {
    for (final i in allowed) rows[i].id: rows[i],
    for (final s in [...builtins, ...reviewed]) s.id: s,
  };
  for (final kind in BookKind.values) {
    final sources = exported.values.where((s) => s.kind == kind).toList();
    final zip = Archive()
      ..addFile(
        ArchiveFile.string('book_sources.json', encodeBookSourceRules(sources)),
      );
    final bytes = ZipEncoder().encodeBytes(
      zip,
      modified: DateTime.utc(2000),
      level: 9,
    );
    final parsed = parseBookSourceBytes(bytes);
    expect(parsed.issues, isEmpty);
    expect(parsed.sources.map((s) => s.id), sources.map((s) => s.id));
    final module = switch (kind) {
      BookKind.text => 'novels',
      BookKind.comic => 'comics',
      BookKind.audio => 'audiobooks',
    };
    write('$root/$module/sources.zip', bytes);
  }
}

void _writeRuntime(
  String base,
  Map archive,
  Map manifest,
  List<BookSource> selected,
  List<BookSource> rows,
) {
  final indices = {for (final (i, s) in selected.indexed) s.id: i};
  final packs = <String, List<int>>{};
  for (final pack in manifest['packs']) {
    final members = <int>{
      for (final index in archive['packs'][pack['id']])
        ?indices[rows[index].id],
    };
    if (members.isNotEmpty) packs[pack['id']] = members.toList();
  }
  final bytes = gzip.encode(
    utf8.encode(
      jsonEncode({
        'records': selected.map((s) => s.toJson()).toList(),
        'all': indices.values.toList(),
        'packs': packs,
      }),
    ),
  );
  write('$base.runtime.json.gz', bytes);
  output('$base.runtime.json', {
    ...manifest,
    'archiveSha256': sha256.convert(bytes).toString(),
    'records': selected.length,
    'packs': [
      for (final p in manifest['packs'])
        if (packs.containsKey(p['id']))
          {...p as Map, 'count': packs[p['id']]!.length},
    ],
  });
}

void broadcasts() {
  final entries = read('assets/live_candidates.json')['lists'] as List;
  final snapshots = read('assets/catalogs/live/builtin.snapshots.json');
  final headers = {
    for (final r in entries)
      r['url']: Map<String, String>.from(r['headers'] as Map? ?? {}),
  };
  output('$root/live/subscriptions.json', {'lives': entries});
  output('$root/live/snapshots.json', snapshots);
  final channels = [
    for (final list in snapshots['lists'])
      ...preparePlaylistChannels(
        parseLivePlaylist(list['text'], Uri.parse(list['base']), list['url']),
        const [],
        headers[list['url']]!,
      ),
  ];
  write('$root/live/channels.m3u', utf8.encode(exportM3u(channels)));
  final radio = read('assets/catalogs/radio/cn.snapshot.json');
  write('$root/radio/channels.m3u', utf8.encode(radio['text']));
  final subscriptions = encodeRadioSubscriptions([
    RadioSubscription(name: radio['name'], url: Uri.parse(radio['url'])),
  ]);
  write('$root/radio/subscriptions.json', utf8.encode('$subscriptions\n'));
}

void nativeAdapters() {
  final http = MediaHttpClient();
  try {
    final music = MusicRepository(MyFreeMp3Client(DocumentClient(http)));
    output('$root/music/providers.json', {
      'version': 1,
      'search': [
        for (final entry in musicSources.entries)
          {
            'id': entry.key,
            'name': entry.value,
            'endpoint': music.sourceFor(entry.key).endpoint.toString(),
          },
      ],
      'playlists': musicPlaylistProviders,
      'discovery': musicHomepages,
      'lx': read('assets/catalogs/music/lx-native-catalog.json'),
    });
  } finally {
    http.close();
  }
  output('$root/publications/providers.json', {
    'version': 1,
    'providers': [
      for (final s in builtinPublicationSources)
        {
          'id': s.id,
          'name': s.name,
          'kind': s.kind.name,
          'endpoint': s.endpoint.toString(),
          'enabled': s.enabledByDefault,
          if (s.website != null) 'website': s.website.toString(),
          if (s.license.isNotEmpty) 'license': s.license,
        },
    ],
  });
}
