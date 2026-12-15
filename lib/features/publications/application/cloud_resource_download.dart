import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../core/network/cancellation_token.dart';
import '../../../core/network/media_http_client.dart';
import '../../../core/platform/publish_file.dart';
import '../../../core/platform/video_files.dart';
import '../data/baidu_account_download.dart';
import '../data/cloud_range_checkpoint.dart';
import '../data/cloud_resource_ranges.dart';
import '../data/cloud_shared_file.dart';
import '../data/publication_http.dart';
import '../data/publication_ranges.dart';
import '../data/publication_share.dart';
import '../data/publication_share_provider.dart';
import '../data/publication_space.dart';
import '../data/publication_website_markup.dart';
import '../data/publication_website_target.dart';
import '../data/quark_public_share.dart';
import '../domain/publication.dart';

typedef CloudBatchProgress = ({
  int index,
  int count,
  String name,
  int received,
  int total,
});

typedef CloudBatchResult = ({
  String destination,
  List<CloudShareItem> saved,
  List<String> savedPaths,
  Object? failure,
});

typedef CloudAccountSave = ({
  CloudShareItem item,
  String path,
  String destination,
});

final class CloudResourceDownload {
  CloudResourceDownload(
    this.shares,
    this.authorize, {
    this.checkDownload,
    this.authorizeCheckpoint,
    this.rangeConcurrency,
    this.authorizeCheckpointAddress,
    Future<Directory> Function()? checkpointDirectory,
  }) : _checkpointDirectory = checkpointDirectory ?? getTemporaryDirectory;

  final PublicationShareResolver shares;
  final int Function()? rangeConcurrency;
  final void Function(String) authorize;
  final Future<void> Function()? checkDownload;
  final void Function(String)? authorizeCheckpoint;
  final void Function(Uri)? authorizeCheckpointAddress;
  final Future<Directory> Function() _checkpointDirectory;
  CancellationToken? _current;
  static const _reserve = 16 << 20;
  static const _spaceCheckInterval = 4 << 20;

  void cancel() => _current?.cancel();

  Future<CloudAccountSave?> saveBaiduAccountFile(
    String path,
    String accessToken,
    void Function(CloudBatchProgress) onProgress,
  ) {
    final baidu = BaiduAccountDownload(shares.http);
    return _saveAccountFile(
      BaiduAccountDownload.origin,
      path,
      onProgress,
      (token) => baidu.find(path, accessToken, token),
      (file, token) => baidu.resolve(file, path, accessToken, token),
    );
  }

  Future<CloudAccountSave?> saveQuarkAccountFile(
    String path,
    QuarkAccountSession account,
    void Function(CloudBatchProgress) onProgress,
  ) {
    final quark = QuarkPublicShare(shares.http);
    return _saveAccountFile(
      QuarkPublicShare.accountOrigin,
      path,
      onProgress,
      (token) => quark.findAccountFile(path, account, token),
      (file, token) => quark.resolveAccountFile(file, account, token),
    );
  }

  Future<CloudAccountSave?> _saveAccountFile(
    Uri origin,
    String path,
    void Function(CloudBatchProgress) onProgress,
    Future<CloudSharedFile> Function(CancellationToken) find,
    Future<PublicationDownload> Function(CloudSharedFile, CancellationToken)
    resolve,
  ) => _run((token) async {
    authorize('$origin $path');
    await checkDownload?.call();
    token.check();
    final file = await find(token);
    token.check();
    authorize('$origin $path ${file.name}');
    final destination = await VideoFiles.chooseDirectory();
    token.check();
    if (destination == null) return null;
    final item = CloudShareItem(file, const []);
    final saved = await _saveFile(
      origin,
      item,
      destination,
      token,
      (received, total) => onProgress((
        index: 0,
        count: 1,
        name: file.name,
        received: received,
        total: total,
      )),
      () => resolve(file, token),
      accountPath: path,
    );
    return (item: item, path: saved, destination: destination);
  });

  Future<List<CloudSharedFile>> inspect(Uri link, String? code) async =>
      (await inspectTree(link, code)).files.map((item) => item.file).toList();

  Future<CloudShareListing> inspectTree(Uri link, String? code) =>
      _run((token) async {
        authorize(link.toString());
        final listing = await shares.inspectTree(link, code, token);
        token.check();
        final files = listing.files.where((item) {
          try {
            for (final folder in item.folders) {
              authorize(folder);
            }
            authorize(item.file.name);
            return true;
          } on PublicationFailure {
            return false;
          }
        }).toList();
        return (files: files, truncated: listing.truncated);
      });

  Future<String?> save(
    Uri link,
    String? code,
    CloudSharedFile file,
    void Function(int saved, int total) onProgress, {
    String? baiduAccessToken,
  }) => _run((token) async {
    authorize('$link ${file.name}');
    await checkDownload?.call();
    token.check();
    final destination = await VideoFiles.chooseDirectory();
    token.check();
    if (destination == null) return null;
    final item = CloudShareItem(file, const []);
    return _saveFile(
      link,
      item,
      destination,
      token,
      onProgress,
      () => shares.resolveResource(
        link,
        file,
        code,
        token,
        baiduAccessToken: baiduAccessToken,
      ),
      resumeScope: _resumeScope(link, code, baiduAccessToken, item),
    );
  });

  Future<CloudBatchResult?> saveBatch(
    Uri link,
    String? code,
    List<CloudShareItem> items,
    void Function(CloudBatchProgress) onProgress, {
    String? baiduAccessToken,
    Future<bool> Function(PublicationProblem)? login,
  }) => _run((token) async {
    if (items.isEmpty) return null;
    authorize(link.toString());
    await checkDownload?.call();
    token.check();
    final destination = await VideoFiles.chooseDirectory();
    token.check();
    if (destination == null) return null;
    final saved = <CloudShareItem>[];
    final savedPaths = <String>[];
    Object? failure;
    var prompted = false;
    try {
      for (final (index, item) in items.indexed) {
        token.check();
        onProgress((
          index: index,
          count: items.length,
          name: item.file.name,
          received: 0,
          total: -1,
        ));
        final savedPath = await _saveFile(
          link,
          item,
          destination,
          token,
          (received, total) => onProgress((
            index: index,
            count: items.length,
            name: item.file.name,
            received: received,
            total: total,
          )),
          () async {
            Future<PublicationDownload> resolve() => shares.resolveResource(
              link,
              item.file,
              code,
              token,
              baiduAccessToken: baiduAccessToken,
              allowQuarkAccount: login != null,
            );
            try {
              return await resolve();
            } on PublicationFailure catch (error) {
              token.check();
              if (prompted ||
                  login == null ||
                  (error.problem != PublicationProblem.login &&
                      error.problem != PublicationProblem.guestLimit)) {
                rethrow;
              }
              prompted = true;
              if (!await login(error.problem)) rethrow;
              token.check();
              authorize(link.toString());
              return resolve();
            }
          },
          resumeScope: _resumeScope(link, code, baiduAccessToken, item),
        );
        saved.add(item);
        savedPaths.add(savedPath);
      }
    } on Exception catch (error) {
      failure = error;
    }
    return (
      destination: destination,
      saved: saved,
      savedPaths: savedPaths,
      failure: failure,
    );
  });

  Future<String> _saveFile(
    Uri link,
    CloudShareItem item,
    String destination,
    CancellationToken token,
    void Function(int, int) onProgress,
    Future<PublicationDownload> Function() resolve, {
    String? accountPath,
    String? resumeScope,
  }) async {
    final file = item.file;
    void authorizeFile(void Function(String) checkText) {
      checkText('$link ${file.name}');
      if (accountPath != null) checkText('$link $accountPath');
      for (final folder in item.folders) {
        checkText(folder);
      }
    }

    void check() {
      token.check();
      authorizeFile(authorize);
    }

    await checkDownload?.call();
    check();
    final name = _filename(file.name);
    final folders = item.folders.map(_filename).toList(growable: false);
    if (folders.length > 20) throw const FormatException('文件夹层级超出限制');
    final android = Platform.isAndroid;
    final parent = android
        ? await getTemporaryDirectory()
        : await _desktopFolder(destination, folders, check);
    check();
    final staging = await parent.createTemp('.zero-cloud-');
    try {
      final target = File(p.join(parent.path, name));
      Future<void> checkDestination(int bytes, {bool copying = false}) =>
          _checkDestination(target, destination, folders, bytes, copying);

      await checkDestination(file.bytes ?? 0);
      if (file.bytes case final int bytes) {
        _requireSpace(bytes, await publicationDiskFree(staging));
      }
      check();
      final temporary = File(p.join(staging.path, 'download.part'));
      final total = await _retryRejectedLink(temporary, check, () async {
        return _download(
          await resolve(),
          file,
          staging,
          temporary,
          token,
          check,
          (bytes, {required streaming}) =>
              checkDestination(bytes, copying: streaming),
          (received, total) {
            check();
            onProgress(received, total);
          },
          checkpointAccess: resumeScope == null
              ? null
              : (
                  scope: resumeScope,
                  authorize: () =>
                      authorizeFile(authorizeCheckpoint ?? authorize),
                ),
        );
      });
      check();
      if (android) {
        await checkDestination(total, copying: true);
        check();
        try {
          return await VideoFiles.saveCloudResource(
            temporary,
            destination,
            name,
            token,
            folders: folders,
          );
        } on PlatformException {
          token.check();
          rethrow;
        }
      }
      await publishFile(temporary, target);
      return target.path;
    } finally {
      // A cleanup failure after publishing must not make a successful file retry.
      try {
        await staging.delete(recursive: true);
      } on FileSystemException {
        // The platform may already have evicted this cache directory.
      }
    }
  }

  Future<void> _checkDestination(
    File target,
    String destination,
    List<String> folders,
    int bytes,
    bool copying,
  ) async {
    if (Platform.isAndroid) {
      final limit = await VideoFiles.channel
          .invokeMethod<int>('cloudResourceCapacity', {
            'directory': destination,
            'name': p.basename(target.path),
            'copying': copying,
            'folders': folders,
          });
      if (limit == null) {
        throw const FormatException('无法确认此目录的可用空间，请选择设备本地目录');
      }
      _requireSpace(bytes, limit);
    } else if (await FileSystemEntity.type(target.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw const PublicationFailure(PublicationProblem.destinationConflict);
    }
  }

  Future<int> _retryRejectedLink(
    File temporary,
    void Function() check,
    Future<int> Function() receive,
  ) async {
    try {
      return await receive();
    } on PublicationFailure catch (error) {
      if (error.problem != PublicationProblem.downloadLinkRejected) rethrow;
      check();
      if (await temporary.exists()) await temporary.delete();
      await checkDownload?.call();
      check();
      return receive();
    }
  }

  Future<int> _download(
    PublicationDownload source,
    CloudSharedFile file,
    Directory staging,
    File temporary,
    CancellationToken token,
    void Function() check,
    Future<void> Function(int bytes, {required bool streaming})
    checkDestination,
    void Function(int, int) onProgress, {
    ({String scope, void Function() authorize})? checkpointAccess,
  }) async {
    check();
    final chunkBytes = source.allowRanges ? source.rangeChunkBytes : null;
    final expected = file.bytes;
    final probe =
        chunkBytes != null && expected != null && expected > chunkBytes;
    var response = await shares.http.openDownload(
      source,
      token,
      range: probe ? 'bytes=0-0' : null,
    );
    if (probe && response.response.statusCode == HttpStatus.partialContent) {
      final etag = publicationStrongEtag(response);
      final valid =
          (response.response.contentLength == -1 ||
              response.response.contentLength == 1) &&
          publicationResponseRange(response) == (0, 0, expected) &&
          identityPublicationEncoding(response) &&
          !publicationWebsiteHtml(
            response.response.headers.contentType?.mimeType,
          );
      await discardPublicationResponse(response);
      if (!valid) throw const PublicationFailure(PublicationProblem.invalid);
      if (etag != null) {
        final available = await publicationDiskFree(staging);
        _requireSpace(expected, available);
        await checkDestination(expected, streaming: false);
        final checkpoint = await _rangeCheckpoint(
          checkpointAccess,
          response.uri,
          etag,
          expected,
          chunkBytes,
        );
        check();
        await CloudResourceRanges(
          shares.http,
          source,
          response.uri,
          total: expected,
          etag: etag,
          chunkBytes: chunkBytes,
          concurrency: rangeConcurrency?.call() ?? 3,
        ).save(
          temporary,
          token,
          beforeWrite: _writeBudget(staging, available, check),
          onProgress: onProgress,
          checkpoint: checkpoint,
        );
        return expected;
      }
      response = await shares.http.openDownload(source, token);
    }
    return _downloadWhole(
      response,
      source,
      file,
      staging,
      temporary,
      token,
      check,
      checkDestination,
      onProgress,
    );
  }

  String? _resumeScope(
    Uri link,
    String? code,
    String? accessToken,
    CloudShareItem item,
  ) {
    if (code != null ||
        accessToken != null ||
        link.hasQuery ||
        link.hasFragment ||
        link.userInfo.isNotEmpty ||
        item.file.id == null ||
        PublicationShareProvider.of(link) != PublicationShareProvider.quark) {
      return null;
    }
    return jsonEncode([
      link.origin,
      link.path,
      item.file.id,
      item.file.name,
      item.folders,
    ]);
  }

  Future<({CloudRangeCheckpoint storage, void Function() authorize})?>
  _rangeCheckpoint(
    ({String scope, void Function() authorize})? access,
    Uri responseUri,
    String etag,
    int total,
    int chunkBytes,
  ) async {
    if (access == null) return null;
    final Directory directory;
    try {
      directory = await _checkpointDirectory();
    } catch (_) {
      // The platform cache is optional, even when its binding is unavailable.
      return null;
    }
    return (
      storage: CloudRangeCheckpoint(
        directory,
        jsonEncode([access.scope, responseUri.origin]),
        etag: etag,
        total: total,
        chunkBytes: chunkBytes,
      ),
      authorize: () {
        access.authorize();
        (authorizeCheckpointAddress ?? shares.http.authorize)(responseUri);
      },
    );
  }

  Future<int> _downloadWhole(
    HttpPayload response,
    PublicationDownload source,
    CloudSharedFile file,
    Directory staging,
    File temporary,
    CancellationToken token,
    void Function() check,
    Future<void> Function(int bytes, {required bool streaming})
    checkDestination,
    void Function(int, int) onProgress,
  ) async {
    var reading = false;
    var total = 0;
    try {
      final headers = response.response.headers;
      final status = response.response.statusCode;
      final html = publicationWebsiteHtml(headers.contentType?.mimeType);
      if (html &&
          source.detectGuestQuota &&
          const {200, 401, 403, 429}.contains(status) &&
          publicationSameWebsite(source.uri, response.uri) &&
          headers.value('cf-mitigated') != 'challenge') {
        reading = true;
        throw await _guestRefusal(response, source, token);
      }
      if (response.response.statusCode != HttpStatus.ok) {
        throw publicationHttpFailure(response);
      }
      if (html) {
        throw const PublicationFailure(PublicationProblem.challenge);
      }
      if (headers.value(HttpHeaders.contentRangeHeader) != null ||
          !identityPublicationEncoding(response)) {
        throw const PublicationFailure(PublicationProblem.invalid);
      }
      final size = response.response.contentLength;
      if ((size == 0 && file.bytes == null) ||
          (size >= 0 && file.bytes != null && size != file.bytes)) {
        throw const PublicationFailure(PublicationProblem.invalid);
      }
      total = size >= 0 ? size : file.bytes ?? -1;
      final unknown = total < 0;
      final available = await publicationDiskFree(staging);
      _requireSpace(unknown ? 0 : total, available);
      await checkDestination(unknown ? 0 : total, streaming: false);
      check();
      final output = await temporary.open(mode: FileMode.write);
      try {
        var received = 0;
        final reserveChunk = _writeBudget(
          staging,
          available,
          check,
          checkDestination: unknown && Platform.isAndroid
              ? (bytes) => checkDestination(bytes, streaming: true)
              : null,
        );
        onProgress(0, total);
        reading = true;
        await for (final chunk in response.body) {
          check();
          final next = received + chunk.length;
          if (!unknown && next > total) {
            throw const PublicationFailure(PublicationProblem.invalid);
          }
          await reserveChunk(chunk.length);
          await output.writeFrom(chunk);
          received = next;
          onProgress(received, total);
        }
        if (unknown ? received == 0 : received != total) {
          throw const PublicationFailure(PublicationProblem.invalid);
        }
        await output.flush();
        if (unknown) {
          total = received;
          onProgress(received, received);
        }
      } finally {
        await output.close();
      }
    } finally {
      if (!reading) await discardPublicationResponse(response);
    }

    return total;
  }

  Future<void> Function(int) _writeBudget(
    Directory staging,
    int available,
    void Function() check, {
    Future<void> Function(int bytes)? checkDestination,
  }) {
    var remaining = available;
    var written = 0;
    var checkedThrough = 0;
    return (bytes) async {
      check();
      final next = written + bytes;
      if (remaining < bytes + _reserve ||
          next - checkedThrough >= _spaceCheckInterval) {
        remaining = await publicationDiskFree(staging);
        // Staging already occupies part of the available space.
        await checkDestination?.call(next);
        checkedThrough = written;
      }
      _requireSpace(bytes, remaining);
      remaining -= bytes;
      written = next;
      check();
    };
  }

  Future<PublicationFailure> _guestRefusal(
    HttpPayload response,
    PublicationDownload source,
    CancellationToken token,
  ) async {
    final status = response.response.statusCode;
    final fallback = status == HttpStatus.ok
        ? const PublicationFailure(PublicationProblem.challenge)
        : publicationHttpFailure(response);
    try {
      final markup = await shares.http.readText(
        response,
        token,
        maxBytes: 384 << 10,
        scope: source.scope,
        acceptedStatuses: {status},
        allowGzip: true,
      );
      final page = parsePublicationWebsitePage(
        markup,
        response.uri,
        (uri) => publicationSameWebsite(source.uri, uri),
      );
      if (page.guestLimited) {
        return PublicationFailure(
          PublicationProblem.guestLimit,
          retryAt: fallback.retryAt,
        );
      }
    } on FormatException {
      return fallback;
    } on PublicationFailure catch (error) {
      if (error.problem != PublicationProblem.invalid) rethrow;
    }
    return fallback;
  }

  Future<Directory> _desktopFolder(
    String destination,
    List<String> folders,
    void Function() check,
  ) async {
    var directory = Directory(destination);
    for (final folder in folders) {
      check();
      final child = Directory(p.join(directory.path, folder));
      final kind = await FileSystemEntity.type(child.path, followLinks: false);
      if (kind == FileSystemEntityType.notFound) {
        await child.create();
      } else if (kind != FileSystemEntityType.directory) {
        throw const PublicationFailure(PublicationProblem.destinationConflict);
      }
      directory = child;
    }
    return directory;
  }

  Future<T> _run<T>(Future<T> Function(CancellationToken) action) async {
    if (_current != null) {
      throw const PublicationFailure(PublicationProblem.cloudOperationBusy);
    }
    final token = _current = CancellationToken();
    try {
      return await action(token);
    } finally {
      _current = null;
    }
  }

  String _filename(String name) {
    final safe = name
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_')
        .replaceFirst(RegExp(r'[. ]+$'), '');
    if (safe.isEmpty ||
        safe.length > 240 ||
        RegExp(
          r'^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³]) *(\.|$)',
          caseSensitive: false,
        ).hasMatch(safe)) {
      throw const FormatException('分享文件名无法安全保存');
    }
    return safe;
  }

  void _requireSpace(int bytes, int available) {
    if (available < _reserve || bytes > available - _reserve) {
      throw PublicationFailure(
        PublicationProblem.diskFull,
        spaceShortfall: (
          availableBytes: available,
          requiredBytes: bytes + _reserve,
          protectedBytes: 0,
        ),
      );
    }
  }
}
