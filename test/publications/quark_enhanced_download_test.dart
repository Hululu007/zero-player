import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/publications/application/cloud_resource_download.dart';
import 'package:zero_player/features/publications/application/publication_module.dart';
import 'package:zero_player/features/publications/data/publication_http.dart';
import 'package:zero_player/features/publications/data/publication_share.dart';
import 'package:zero_player/features/publications/domain/publication.dart';

import '../../test_support/publication_catalogue_fixture.dart';

const _api = 'drive-pc.quark.cn';
const _cdn = 'dl-guest-fixture.drive.quark.cn';
const _chunk = 4 << 20;
const _total = 9 << 20;
const _etag = '"fixture-version"';
const _sample = (name: 'sample.bin', id: '0:file', bytes: _total);

void main() {
  test(
    'disabling cloud cancels loopback transfers and preserves eligible ranges',
    _checkModuleSuspension,
  );
  test(
    'Quark retry restores a verified prefix with a fresh signed link',
    _checkResume,
  );
  test('Quark refreshes a 403 link and retries an interrupted range', () async {
    final fixture = _QuarkFixture(_Behavior.retry);
    await _withDownload(fixture, (save, directory) async {
      final path = (await save())!;
      expect(await sha256.bind(File(path).openRead()).first, fixture.digest);
      expect(fixture.issued, 2);
      expect(
        fixture.ranges,
        containsAll([
          'bytes=0-0',
          'bytes=0-${_chunk - 1}',
          'bytes=$_chunk-${2 * _chunk - 1}',
          'bytes=${_chunk + 32768}-${2 * _chunk - 1}',
          'bytes=${2 * _chunk}-${_total - 1}',
        ]),
      );
      expect(
        fixture.ranges.where((range) => range == 'bytes=0-0'),
        hasLength(2),
      );
      expect(fixture.agents, hasLength(1));
      expect(fixture.agents.single, contains('QuarkPC/6.9.7.761'));
    });
  });

  test('Quark uses a full response when the server ignores Range', () async {
    final fixture = _QuarkFixture(_Behavior.whole);
    await _withDownload(fixture, (save, directory) async {
      final path = (await save())!;
      expect(await sha256.bind(File(path).openRead()).first, fixture.digest);
      expect(fixture.ranges, ['bytes=0-0']);
      expect(fixture.issued, 1);
    });
  });

  for (final (behavior, problem) in [
    (_Behavior.changed, PublicationProblem.invalid),
    (_Behavior.partial200, PublicationProblem.invalid),
    (_Behavior.probeLength, PublicationProblem.invalid),
    (_Behavior.login, PublicationProblem.login),
  ]) {
    test(
      'Quark rejects ${behavior.name} and cleans its temporary file',
      () async {
        final fixture = _QuarkFixture(behavior);
        await _withDownload(fixture, (save, directory) async {
          await expectLater(
            save(),
            throwsA(
              isA<PublicationFailure>().having(
                (failure) => failure.problem,
                'problem',
                problem,
              ),
            ),
          );
          expect(await directory.list().toList(), isEmpty);
          expect(fixture.issued, 1);
          if (behavior == _Behavior.probeLength) {
            expect(fixture.ranges, ['bytes=0-0']);
          }
        });
      },
    );
  }
}

Future<void> _checkModuleSuspension() async {
  final root = await Directory.systemTemp.createTemp('quark-module-');
  final cache = Directory('${root.path}/cache');
  final selected = Directory('${root.path}/selected');
  await cache.create();
  await selected.create();
  final previous = FileSelectorPlatform.instance;
  FileSelectorPlatform.instance = _Picker(selected.path);
  final fixture = _QuarkFixture(_Behavior.suspend);
  try {
    await withPublicationCatalogue(
      (loopback) async {
        final services = AppServices.scoped(root, AppDatabase.memory());
        final enabled = ValueNotifier(true);
        await services.settings.load();
        await services.supervision.load();
        final module = PublicationModule(
          services.db,
          root,
          services.contentPolicy,
          services.books.store,
          services.books.documents,
          services.books.localBookPolicyAllowed,
          services.http,
          cloudEnabled: () => enabled.value,
          cloudSettings: enabled,
          cloudCheckpointDirectory: () async => cache,
        );
        try {
          final share = Uri.https('pan.quark.cn', '/s/fixture');
          var callbacks = 0;
          Future<String?> save() => module.cloudResources.save(
            share,
            null,
            _sample,
            (received, total) {
              callbacks++;
              if (received == _chunk && !fixture.firstChunkRead.isCompleted) {
                fixture.firstChunkRead.complete();
              }
            },
          );
          final access = module.cloudAccess.value;
          final first = expectLater(save(), throwsA(isA<RequestCancelled>()));
          await fixture.firstChunkRead.future.timeout(
            const Duration(seconds: 10),
          );
          await Future<void>.delayed(const Duration(milliseconds: 35));
          final requestCount = loopback.requests.length;
          final callbackCount = callbacks;
          enabled.value = false;
          await first.timeout(const Duration(seconds: 10));
          expect(access.isCancelled, isTrue);
          expect(await selected.list().toList(), isEmpty);
          expect(await cache.list().toList(), hasLength(1));
          await expectLater(
            save(),
            throwsA(
              isA<PublicationFailure>().having(
                (failure) => failure.problem,
                'problem',
                PublicationProblem.cloudModuleDisabled,
              ),
            ),
          );
          expect(loopback.requests, hasLength(requestCount));
          expect(callbacks, callbackCount);

          enabled.value = true;
          fixture.releaseHeld();
          fixture.ranges.clear();
          final path = (await save())!;
          expect(
            await sha256.bind(File(path).openRead()).first,
            fixture.digest,
          );
          expect(fixture.ranges, contains('bytes=0-0'));
          expect(fixture.ranges, isNot(contains('bytes=0-${_chunk - 1}')));
          expect(fixture.ranges, contains('bytes=$_chunk-${2 * _chunk - 1}'));
        } finally {
          fixture.releaseHeld();
          await module.close();
          enabled.dispose();
          await services.close();
        }
      },
      host: _api,
      extraHosts: const {_cdn},
      respond: fixture.respond,
    );
  } finally {
    FileSelectorPlatform.instance = previous;
    await root.delete(recursive: true);
  }
}

Future<void> _checkResume() async {
  final fixture = _QuarkFixture(_Behavior.resume);
  final cache = await Directory.systemTemp.createTemp('quark-range-cache-');
  addTearDown(() => cache.delete(recursive: true));
  await _withDownload(fixture, (save, destination) async {
    await expectLater(save(), throwsA(isA<PublicationFailure>()));
    expect(await destination.list().toList(), isEmpty);
    expect(await cache.list().toList(), hasLength(1));
    fixture.ranges.clear();
    final path = (await save())!;
    expect(await sha256.bind(File(path).openRead()).first, fixture.digest);
    expect(fixture.issued, 2);
    expect(fixture.ranges, contains('bytes=0-0'));
    expect(fixture.ranges, isNot(contains('bytes=0-${_chunk - 1}')));
    expect(fixture.ranges, contains('bytes=$_chunk-${2 * _chunk - 1}'));
    expect(await cache.list().toList(), isEmpty);
  }, checkpointDirectory: () async => cache);
}

Future<void> _withDownload(
  _QuarkFixture fixture,
  Future<void> Function(Future<String?> Function(), Directory) run, {
  Future<Directory> Function()? checkpointDirectory,
}) async {
  final destination = await Directory.systemTemp.createTemp('quark-enhanced-');
  final previous = FileSelectorPlatform.instance;
  FileSelectorPlatform.instance = _Picker(destination.path);
  try {
    await withPublicationCatalogue(
      (_) async {
        final network = MediaHttpClient();
        try {
          final http = PublicationHttp(network, authorize: (_) {});
          final download = CloudResourceDownload(
            PublicationShareResolver(http),
            (_) {},
            checkpointDirectory:
                checkpointDirectory ??
                () async {
                  throw const FileSystemException('Fixture cache unavailable');
                },
          );
          await run(() {
            var last = 0;
            return download.save(
              Uri.https('pan.quark.cn', '/s/fixture'),
              null,
              _sample,
              (received, total) {
                expect(received, greaterThanOrEqualTo(last));
                expect(received, lessThanOrEqualTo(total));
                last = received;
                if (fixture.behavior == _Behavior.resume &&
                    received == _chunk &&
                    !fixture.firstChunkRead.isCompleted) {
                  fixture.firstChunkRead.complete();
                }
              },
            );
          }, destination);
        } finally {
          network.close();
        }
      },
      host: _api,
      extraHosts: const {_cdn},
      respond: fixture.respond,
    );
  } finally {
    FileSelectorPlatform.instance = previous;
    await destination.delete(recursive: true);
  }
}

enum _Behavior {
  retry,
  whole,
  partial200,
  probeLength,
  changed,
  login,
  resume,
  suspend,
}

final class _QuarkFixture {
  _QuarkFixture(this.behavior) {
    for (var i = 0; i < data.length; i++) {
      data[i] = (i + i ~/ 251) & 255;
    }
  }
  final _Behavior behavior;
  final data = Uint8List(_total);
  final ranges = <String?>[];
  final agents = <String>{};
  final firstChunkRead = Completer<void>();
  final _held = Completer<void>();
  var issued = 0;
  Digest get digest => sha256.convert(data);

  void releaseHeld() {
    if (!_held.isCompleted) _held.complete();
  }

  Future<void> respond(HttpRequest request) async {
    final response = request.response;
    switch (request.uri.pathSegments.last) {
      case 'token':
        _json(response, {'stoken': 'share-ticket'});
      case 'detail':
        _json(response, {
          'list': [
            {
              'fid': 'file',
              'dir': false,
              'file_name': _sample.name,
              'size': _total,
              'share_fid_token': 'file-ticket',
            },
          ],
        });
      case 'download':
        expect(request.uri.queryParameters['ve'], '6.9.7.761');
        agents.add(request.headers.value(HttpHeaders.userAgentHeader)!);
        final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
        expect(body['fids'], ['file']);
        response.cookies.add(
          Cookie('__pugs', 'guest')
            ..domain = '.quark.cn'
            ..path = '/'
            ..secure = true,
        );
        _json(response, [
          {'fid': 'file', 'download_url': 'https://$_cdn/${++issued}/item'},
        ]);
      case 'item':
        await _transfer(request);
        return;
      default:
        response.statusCode = HttpStatus.notFound;
    }
    await response.close();
  }

  Future<void> _transfer(HttpRequest request) async {
    final response = request.response;
    final range = request.headers.value(HttpHeaders.rangeHeader);
    ranges.add(range);
    agents.add(request.headers.value(HttpHeaders.userAgentHeader)!);
    expect(request.cookies.single.value, 'guest');
    expect(
      request.headers.value(HttpHeaders.refererHeader),
      'https://pan.quark.cn/',
    );
    if (behavior == _Behavior.retry && request.uri.pathSegments.first == '1') {
      response.statusCode = HttpStatus.forbidden;
    } else if (behavior == _Behavior.login) {
      response.statusCode = HttpStatus.preconditionFailed;
    } else if (behavior == _Behavior.probeLength) {
      response.statusCode = HttpStatus.partialContent;
      response.headers.set(HttpHeaders.contentRangeHeader, 'bytes 0-0/$_total');
      response.contentLength = 2;
      response.add([0, 1]);
    } else if (behavior == _Behavior.partial200) {
      response.headers.set(HttpHeaders.contentRangeHeader, 'bytes 0-1/$_total');
      // The declared length alone would pass the whole-file check.
      response.contentLength = _total;
      response.add(data);
    } else if (behavior == _Behavior.whole) {
      response.contentLength = _total;
      response.add(data);
    } else {
      final match = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range!)!;
      final start = int.parse(match[1]!);
      final end = int.parse(match[2]!);
      final probe = range == 'bytes=0-0';
      if (!probe) expect(request.headers.value('if-range'), _etag);
      if (behavior == _Behavior.suspend && issued == 1 && start > 0) {
        await _held.future;
        try {
          await response.close();
        } on SocketException {
          // The client cancels the stream before the held response is released.
        }
        return;
      }
      if (behavior == _Behavior.resume && issued == 1 && start > 0) {
        await firstChunkRead.future.timeout(const Duration(seconds: 10));
        response.statusCode = HttpStatus.serviceUnavailable;
        await response.close();
        return;
      }
      response.statusCode = HttpStatus.partialContent;
      response.headers
        ..set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/$_total')
        ..set(
          HttpHeaders.etagHeader,
          !probe && behavior == _Behavior.changed ? '"other-version"' : _etag,
        );
      response.contentLength = end - start + 1;
      if (behavior == _Behavior.retry && start == _chunk) {
        final socket = await response.detachSocket();
        socket.add(Uint8List.sublistView(data, start, start + 32768));
        await socket.flush();
        socket.destroy();
        return;
      }
      response.add(Uint8List.sublistView(data, start, end + 1));
    }
    await response.close();
  }
}

void _json(HttpResponse response, Object data) {
  response.headers.contentType = ContentType.json;
  response.write(jsonEncode({'status': 200, 'code': 0, 'data': data}));
}

final class _Picker extends FileSelectorPlatform {
  _Picker(this.path);
  final String path;

  @override
  Future<String?> getDirectoryPath({
    String? initialDirectory,
    String? confirmButtonText,
  }) async => path;
}
