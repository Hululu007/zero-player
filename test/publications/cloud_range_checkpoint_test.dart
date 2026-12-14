import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/publications/data/cloud_range_checkpoint.dart';
import 'package:zero_player/features/publications/data/publication_ranges.dart';

import '../../test_support/verified_temp_directory.dart';

void main() {
  test(
    'a range checkpoint retains bounded hashes and verifies payload on restore',
    () async {
      final temp = await VerifiedTempDirectory.create('cloud-range-');
      addTearDown(temp.delete);
      final cache = await Directory(
        p.join(temp.directory.path, 'cache'),
      ).create();
      final payload = List.generate(36, (index) => index);
      final partial = await File(
        p.join(temp.directory.path, 'partial'),
      ).writeAsBytes(payload);
      final restored = File(p.join(temp.directory.path, 'restored'));
      CloudRangeCheckpoint checkpointOf(
        String etag, {
        String scope = 'source and private path',
      }) => CloudRangeCheckpoint(
        cache,
        scope,
        etag: etag,
        total: payload.length,
        chunkBytes: 8,
      );

      Future<int> restore(CloudRangeCheckpoint source) async {
        final output = await restored.open(mode: FileMode.write);
        try {
          return await source.restore(
            PublicationRangeWriter(output),
            CancellationToken(),
          );
        } finally {
          await output.close();
        }
      }

      final checkpoint = checkpointOf('"private-tag-content"');
      await checkpoint.retain(partial, 16, () {});
      final dataFile = (await cache.list().toList()).whereType<File>().single;
      final stored = await dataFile.readAsBytes();
      final header = utf8.decode(stored.sublist(0, stored.indexOf(10)));
      expect(header, isNot(contains('private')));
      expect(jsonDecode(header), {
        'identity': matches(r'^[a-f0-9]{64}$'),
        'bytes': 16,
        'digest': matches(r'^[a-f0-9]{64}$'),
      });
      expect(await restore(checkpointOf('"different-tag"')), 0);
      expect(
        await restore(
          checkpointOf('"private-tag-content"', scope: 'different scope'),
        ),
        0,
      );
      expect(await restore(checkpointOf('"private-tag-content"')), 16);
      expect(await restored.readAsBytes(), payload.take(16));

      stored[stored.length - 1] ^= 1;
      await dataFile.writeAsBytes(stored);
      expect(await restore(checkpoint), 0);
      expect(await restored.length(), 0);
    },
  );
}
