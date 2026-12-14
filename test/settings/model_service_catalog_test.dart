import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/request_trace.dart';
import 'package:zero_player/features/settings/application/model_service_catalog.dart';
import 'package:zero_player/features/settings/data/model_service_store.dart';

import '../../test_support/model_tls_fixture.dart';

void main() {
  final base = Uri.https('models.example', '/gateway/v1');
  final endpoint = Uri.https('models.example', '/gateway/v1/models');
  final key = Uint8List.fromList(ascii.encode('catalog-synthetic-key'));

  test('the catalog uses the exact HTTPS service base', () {
    for (final address in [
      base,
      base.resolve('/gateway/v1/'),
      base.resolve('/gateway/v1/chat/completions'),
      base.resolve('/gateway/v1/audio/speech'),
    ]) {
      expect(ModelServiceCatalog.endpointFor(address), endpoint);
    }
    expect(
      () => ModelServiceCatalog.endpointFor(base.replace(query: 'key=query')),
      throwsFormatException,
    );
  });

  test(
    'the catalog returns selectable model IDs through loopback TLS',
    () async {
      var calls = 0;
      final tls = await ModelTlsFixture.bind(endpoint, (request) async {
        calls++;
        expect(request.method, 'GET');
        expect(request.requestedUri, endpoint);
        expect(
          request.headers.value(HttpHeaders.authorizationHeader),
          'Bearer catalog-synthetic-key',
        );
        expect(await utf8.decoder.bind(request).join(), isEmpty);
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'data': [
              {'id': 'zeta'},
              {'id': 'alpha'},
              {'id': 'zeta'},
              {'id': 'ambiguous model'},
              {'id': 53},
            ],
          }),
        );
        await request.response.close();
      });
      addTearDown(tls.close);
      final catalog = ModelServiceCatalog(client: tls.client);
      final trace = <Map<String, Object?>>[];
      var checks = 0;
      final models = await traceRequests(
        trace,
        () => catalog.load(
          base,
          key,
          CancellationToken(),
          require: () => checks++,
        ),
      );
      expect(models, ['alpha', 'zeta']);
      expect(tls.attempts, [endpoint]);
      expect(calls, 1);
      expect(checks, greaterThanOrEqualTo(3));
      expect(trace, isEmpty);
    },
  );

  test('the model catalog never follows a credential redirect', () async {
    final tls = await ModelTlsFixture.bind(endpoint, (request) async {
      request.response.statusCode = HttpStatus.temporaryRedirect;
      request.response.headers.set(
        HttpHeaders.locationHeader,
        'https://different.example/v1/models',
      );
      await request.response.close();
    });
    addTearDown(tls.close);
    final catalog = ModelServiceCatalog(client: tls.client);
    await expectLater(
      catalog.load(base, key, CancellationToken(), require: () {}),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('重定向'),
        ),
      ),
    );
    expect(tls.attempts, [endpoint]);
  });
  _paginationTests(key);
}

void _paginationTests(Uint8List key) {
  test('Messages reads both pages using its cursor and API version', () async {
    await _pagedCatalog(
      protocol: ModelServiceProtocol.messages,
      address: '/gateway/v1/messages',
      path: '/gateway/v1/models',
      cursorName: 'after_id',
      cursor: 'model-z',
      header: 'x-api-key',
      version: '2023-06-01',
      first: {
        'data': [
          {'id': 'model-z'},
        ],
        'has_more': true,
        'last_id': 'model-z',
      },
      last: {
        'data': [
          {'id': 'model-a'},
          {'id': 'model-z'},
        ],
        'has_more': false,
        'last_id': 'ignored-cursor',
      },
      key: key,
    );
  });

  test('Gemini keeps only generation models across its pages', () async {
    await _pagedCatalog(
      protocol: ModelServiceProtocol.gemini,
      address: '/gateway/v1beta/models/old-model:generateContent',
      path: '/gateway/v1beta/models',
      cursorName: 'pageToken',
      cursor: 'fixture+/=',
      header: 'x-goog-api-key',
      first: {
        'models': [
          {
            'name': 'models/model-z',
            'supportedGenerationMethods': ['generateContent'],
          },
          {
            'name': 'models/embedding',
            'supportedGenerationMethods': ['embedContent'],
          },
          {'name': 'tunedModels/not-a-base-model'},
        ],
        'nextPageToken': 'fixture+/=',
      },
      last: {
        'models': [
          {
            'name': 'models/model-a',
            'supportedGenerationMethods': ['generateContent'],
          },
          {
            'name': 'models/rejected',
            'supportedGenerationMethods': 'generateContent',
          },
        ],
      },
      key: key,
    );
  });
}

Future<void> _pagedCatalog({
  required ModelServiceProtocol protocol,
  required String address,
  required String path,
  required String cursorName,
  required String cursor,
  required String header,
  String? version,
  required Map<String, Object> first,
  required Map<String, Object> last,
  required Uint8List key,
}) async {
  final base = Uri.https('models.example', address);
  final page = Uri.https('models.example', path);
  final next = page.replace(queryParameters: {cursorName: cursor});
  final requests = <Uri>[];
  var credentialChecks = 0;
  final tls = await ModelTlsFixture.bind(page, (request) async {
    requests.add(request.requestedUri);
    expect(request.method, 'GET');
    expect(request.headers.value(header), ascii.decode(key));
    expect(request.headers.value('anthropic-version'), version);
    expect(request.headers.value(HttpHeaders.authorizationHeader), isNull);
    expect(await utf8.decoder.bind(request).join(), isEmpty);
    request.response.headers.contentType = ContentType.json;
    request.response.write(
      jsonEncode(request.requestedUri == page ? first : last),
    );
    await request.response.close();
  }, pageEndpoints: [next]);
  addTearDown(tls.close);
  final ids = await ModelServiceCatalog(client: tls.client).load(
    base,
    key,
    CancellationToken(),
    require: () {},
    protocol: protocol,
    verifyCredential: () async => credentialChecks++,
  );
  expect(requests, [page, next]);
  expect(credentialChecks, 2);
  expect(ids, ['model-a', 'model-z']);
  expect(tls.listenerErrors, isEmpty);
}
