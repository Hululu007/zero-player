import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import '../../../core/channel_profile.dart';
import 'book_import.dart';

const _assetPath = '$channelAsset.runtime.json';

typedef AoaoStarBookPack = ({String id, String name, int count});

final class AoaoStarBookCatalog {
  const AoaoStarBookCatalog(
    this.packs,
    this.revision,
    this.upstreamDigest,
    this.count,
    this._bundle,
  );

  final List<AoaoStarBookPack> packs;
  final String revision, upstreamDigest;
  final int count;
  final AssetBundle _bundle;

  static Future<AoaoStarBookCatalog> load({AssetBundle? bundle}) async {
    bundle ??= rootBundle;
    final manifest = jsonDecode(await bundle.loadString(_assetPath)) as Map;
    return AoaoStarBookCatalog(
      [
        for (final pack in (manifest['packs'] as List).cast<Map>())
          (
            id: pack['id'] as String,
            name: pack['name'] as String,
            count: pack['count'] as int,
          ),
      ],
      manifest['archiveSha256'] as String,
      manifest['upstreamSha256'] as String,
      manifest['records'] as int,
      bundle,
    );
  }

  Future<BookSourceImport> read({String? packId}) async {
    final expected = packId == null
        ? count
        : packs.where((pack) => pack.id == packId).firstOrNull?.count;
    if (expected == null) throw const FormatException('找不到该书源包');
    final data = await _bundle.load('$_assetPath.gz');
    final archive = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    final digest = revision;
    return Isolate.run(() => _decodeCatalog(archive, digest, packId, expected));
  }
}

BookSourceImport _decodeCatalog(
  Uint8List archive,
  String digest,
  String? packId,
  int expected,
) {
  if (sha256.convert(archive).toString() != digest) {
    throw const FormatException('内置书源包校验失败');
  }
  final data = jsonDecode(utf8.decode(gzip.decode(archive))) as Map;
  final records = data['records'] as List;
  final refs = (packId == null ? data['all'] : data['packs'][packId]) as List;
  if (refs.length != expected) throw const FormatException('内置书源包条目数不一致');
  final parsed = parseBookSourceRecords(
    refs.cast<int>().map((i) => records[i]),
  );
  if (parsed.sources.length != expected) {
    throw const FormatException('内置书源包解析失败');
  }
  return parsed;
}
