import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:zero_player/core/network/request_scheduler.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/header_policy.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/features/live/data/live_playlist_parser.dart';
import 'package:zero_player/media/network/media_probe.dart';

/// Explicit network check. Never edits snapshots or touches user data.
Future<void> main(List<String> args) async {
  final sample = args.contains('--sample');
  Map read(String name) =>
      jsonDecode(File('assets/$name.json').readAsStringSync()) as Map;
  final headers = {
    for (final list in read('live_candidates')['lists'])
      list['url']: Map<String, String>.from(list['headers'] as Map? ?? {}),
  };
  final jobs = <({Map row, HeaderPolicy policy, Uri uri})>[];
  for (final list in [
    ...read('catalogs/live/builtin.snapshots')['lists'] as List,
    read('catalogs/radio/cn.snapshot'),
  ]) {
    final base = Uri.parse(list['base']);
    for (final channel in parseLivePlaylist(list['text'], base, list['url'])) {
      for (final uri in channel.urls) {
        final values = {...?headers[list['url']], ...channel.headers};
        jobs.add((
          row: {
            'module': list['radio'] == true ? 'radio' : 'live',
            'list': list['url'],
            'name': channel.name,
            'url': '$uri',
          },
          policy: HeaderPolicy({
            uri: HeaderPolicy.playlistHeaders(base, uri, values),
          }),
          uri: uri,
        ));
      }
    }
  }
  jobs.shuffle(Random(14));
  if (sample && jobs.length > 24) jobs.removeRange(24, jobs.length);
  Directory('build').createSync(recursive: true);
  final scheduler = RequestScheduler(globalLimit: 20, originLimit: 6);
  final http = MediaHttpClient(scheduler: scheduler, maxConnectionsPerHost: 6);
  final report = File(
    sample ? 'build/snapshot-sample.json' : 'build/snapshot-check.json',
  );
  try {
    for (final round in ['first', if (!sample) 'retry']) {
      if (round == 'retry') {
        jobs.sort(
          (a, b) =>
              (a.row['first'] as String).compareTo(b.row['first'] as String),
        );
      }
      var index = 0;
      Future<void> worker() async {
        while (index < jobs.length) {
          final job = jobs[index++];
          if (index % 200 == 0) stdout.writeln('$round $index/${jobs.length}');
          if (job.row['first'] == 'media') continue;
          try {
            await probeMedia(
              http,
              job.uri,
              job.policy,
              CancellationToken(),
              availabilityOnly: true,
              maxBytes: 128 * 1024,
              networkTimeout: Duration(seconds: round == 'first' ? 4 : 6),
            );
            job.row[round] = 'media';
          } on FormatException catch (e) {
            job.row[round] = 'invalid: ${e.message}';
          } on Object catch (e) {
            job.row[round] = 'uncertain: ${e.runtimeType}';
          }
        }
      }

      await Future.wait(List.generate(20, (_) => worker()));
      await report.writeAsString(
        jsonEncode({
          'checkedAt': DateTime.now().toUtc().toIso8601String(),
          'results': [for (final job in jobs) job.row],
        }),
      );
    }
  } finally {
    http.close();
    scheduler.close();
  }
  // Outstanding OS name lookups may outlive cancelled requests.
  await stdout.flush();
  exit(0);
}
