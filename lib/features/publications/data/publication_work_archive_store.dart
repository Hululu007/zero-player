import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/network/cancellation_token.dart';
import '../domain/publication.dart';
import 'publication_space.dart';
import 'publication_transfer.dart';
import 'publication_work_archive.dart';

/// Keeps portable ZIP originals in the same quota as downloaded ZIP files.
final class PublicationWorkArchiveStore {
  PublicationWorkArchiveStore(this.space);

  final PublicationSpace space;
  final _inUse = <String>{};
  static const _table = 'publication_work_archives';

  String owner(String holding) => publicationId('work-archive:$holding');

  File _file(String holding) =>
      File(p.join(space.taskDirectory(owner(holding)).path, 'download.part'));

  File stage(String workspace) =>
      File(p.join(space.taskDirectory(workspace).path, 'work-archive.zip'));

  Future<PublicationWorkAttachment?> _read(String holding) async {
    await space.store.initialize();
    final raw =
        (await space.store.db.rows(
              'SELECT record FROM $_table WHERE holding=?',
              [holding],
            )).firstOrNull?['record']
            as String?;
    if (raw == null) return null;
    return (
      file: _file(holding),
      reference: PublicationWorkArchive.fromJson(jsonDecode(raw)),
    );
  }

  Future<T> use<T>(
    String holding,
    Future<T> Function(PublicationWorkAttachment?) operation,
  ) async {
    if (!_inUse.add(holding)) {
      throw const PublicationFailure(PublicationProblem.inUse);
    }
    try {
      return await operation(await _read(holding));
    } finally {
      _inUse.remove(holding);
    }
  }

  Future<bool> conflicts(
    String holding,
    PublicationWorkArchive? incoming,
  ) async {
    if (incoming == null) return false;
    final existing = await _read(holding);
    return existing != null && !_matches(existing.reference, incoming);
  }

  Future<T> install<T>(
    String holding,
    String workspace,
    PublicationWorkArchive incoming,
    CancellationToken token,
    void Function() check,
    Future<T> Function(Future<void> Function()) publish, {
    File? stagedArchive,
  }) => use(holding, (existing) async {
    if (existing != null && !_matches(existing.reference, incoming)) {
      throw const FormatException('该书目已关联另一份 ZIP 原包');
    }
    final source = stagedArchive ?? stage(workspace);
    final target = _file(holding);
    final size = incoming.original.bytes;
    var moved = false;
    try {
      return await publish(() async {
        check();
        if (await target.exists()) {
          if (existing == null) {
            throw const PublicationFailure(PublicationProblem.storage);
          }
          await verifyPublicationArchive(target, incoming.evidence, token);
          return;
        }
        final reservation =
            (await space.store.db.rows(
                  'SELECT used FROM publication_space WHERE owner=?',
                  [workspace],
                )).firstOrNull?['used']
                as int? ??
            0;
        if (reservation < size) {
          throw const PublicationFailure(PublicationProblem.storage);
        }
        await verifyPublicationArchive(source, incoming.evidence, token);
        check();
        await target.parent.create(recursive: true);
        await source.rename(target.path);
        moved = true;
        await space.release(workspace, used: reservation - size);
        await space.release(owner(holding), used: size);
        await space.store.db.write(
          'INSERT OR IGNORE INTO $_table(holding,owner,record) VALUES(?,?,?)',
          [holding, owner(holding), jsonEncode(incoming.toJson())],
        );
        space.store.db.changed(tables: {_table, 'publication_space'});
        check();
      });
    } catch (_) {
      if (moved && await target.exists() && !await source.exists()) {
        await target.rename(source.path);
      }
      rethrow;
    }
  });

  Future<void> remove(String holding, void Function() check) => use(holding, (
    existing,
  ) async {
    if (existing == null) return;
    final target = existing.file;
    final removing = File('${target.path}.removing');
    var moved = false;
    try {
      await space.store.db.atomic(() async {
        check();
        if (await target.exists()) {
          if (await removing.exists()) {
            throw const PublicationFailure(PublicationProblem.storage);
          }
          await target.rename(removing.path);
          moved = true;
        }
        await space.store.db.write('DELETE FROM $_table WHERE holding=?', [
          holding,
        ]);
        space.store.db.beforeCommit(check);
      }, tables: {_table});
    } catch (_) {
      if (moved && await removing.exists()) await removing.rename(target.path);
      rethrow;
    }
    await space.removeTemporaries(owner(holding));
  });

  bool _matches(
    PublicationWorkArchive current,
    PublicationWorkArchive incoming,
  ) =>
      current.original.digest == incoming.original.digest &&
      current.original.bytes == incoming.original.bytes &&
      current.memberPath == incoming.memberPath &&
      current.encrypted == incoming.encrypted;
}
