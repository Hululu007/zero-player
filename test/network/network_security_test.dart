import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/header_policy.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/core/network/network_target_policy.dart';

void main() {
  test(
    'HTTPS resolver order stays inside one request and validates every answer',
    () async {
      const policy = NetworkTargetPolicy();
      final origin = Uri.https('books.example', '/search');
      final other = Uri.https('other.example', '/search');
      final v4 = InternetAddress('192.0.78.144');
      final v6 = InternetAddress('2606:4700:4700::1111');
      List<InternetAddress> candidates(Uri uri) =>
          policy.validatedCandidates(uri, [v6, v4]);

      final scoped = NetworkTargetPolicy.withSystemAddressOrder(
        origin,
        () async {
          await Future<void>.delayed(Duration.zero);
          expect(candidates(origin), [v6, v4]);
          expect(candidates(other), [v4, v6]);
          expect(candidates(origin.replace(port: 444)), [v4, v6]);
          expect(candidates(origin.replace(scheme: 'http')), [v4, v6]);
          expect(policy.validatedCandidates(origin, [v4, v6]), [v4, v6]);
          expect(
            policy.validatedCandidates(origin, [v6, v4, v6, v4, v6]),
            hasLength(4),
          );
          for (final private in [
            InternetAddress.loopbackIPv4,
            InternetAddress.loopbackIPv6,
          ]) {
            expect(
              () =>
                  policy.validatedCandidates(origin, [v6, v4, v6, v4, private]),
              throwsFormatException,
            );
          }
        },
      );
      expect(candidates(origin), [v4, v6]);
      await scoped;
      expect(candidates(origin), [v4, v6]);
    },
  );

  test(
    'only network media URLs without credentials or controls are accepted',
    () {
      for (final text in [
        'file:///etc/passwd',
        'javascript:alert(1)',
        'data:text/html,hello',
        'concat:https://example.com/a|file:///secret',
        'https://user:pass@example.com/',
        'https://example.com/%0d%0aHost:localhost',
        'https:///missing',
      ]) {
        expect(
          () => NetworkTargetPolicy.validateUri(Uri.parse(text)),
          throwsFormatException,
        );
      }
      NetworkTargetPolicy.validateUri(
        Uri.parse('https://example.com/video.m3u8'),
      );
    },
  );

  test('private address forms cannot evade the destination policy', () {
    for (final address in [
      '0.0.0.0',
      '127.0.0.1',
      '10.0.0.1',
      '172.16.0.1',
      '192.168.1.1',
      '192.0.0.170',
      '192.0.2.10',
      '169.254.169.254',
      '100.64.0.1',
      '224.0.0.1',
      '::1',
      'fc00::1',
      'fe80::1',
      '::ffff:127.0.0.1',
      '::ffff:192.168.1.1',
      '2002:7f00:1::',
    ]) {
      expect(
        NetworkTargetPolicy.isPrivate(InternetAddress(address)),
        isTrue,
        reason: address,
      );
    }
    expect(NetworkTargetPolicy.isPrivate(InternetAddress('8.8.8.8')), isFalse);
    expect(
      NetworkTargetPolicy.isPrivate(InternetAddress('192.0.78.144')),
      isFalse,
    );
    expect(
      NetworkTargetPolicy.isPrivate(InternetAddress('2606:4700:4700::1111')),
      isFalse,
    );
  });

  test(
    'legacy query encoding is scoped to one GET without redirects',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final queries = <String>[];
      server.listen((request) {
        queries.add(request.uri.query);
        request.response.close();
      });
      final production = MediaHttpClient();
      final fixture = MediaHttpClient(allowPrivateNetworks: true);
      addTearDown(() async {
        production.close();
        fixture.close();
        await server.close(force: true);
      });
      final address = Uri.parse(
        'http://127.0.0.1:${server.port}/search?keyword=%C8%FD',
      );
      final policy = HeaderPolicy({address: const {}});
      await expectLater(
        production.open(
          address,
          policy: policy,
          followRedirects: false,
          legacyQueryEncoding: true,
        ),
        throwsFormatException,
      );
      await expectLater(
        fixture.open(address, policy: policy, legacyQueryEncoding: true),
        throwsFormatException,
      );
      await expectLater(
        fixture.open(
          address.replace(query: 'keyword=%C8%FD%0A'),
          policy: policy,
          followRedirects: false,
          legacyQueryEncoding: true,
        ),
        throwsFormatException,
      );
      final response = await fixture.open(
        address,
        policy: policy,
        followRedirects: false,
        legacyQueryEncoding: true,
      );
      expect(response.response.statusCode, HttpStatus.ok);
      await response.body.drain<void>();
      expect(queries, ['keyword=%C8%FD']);
      await expectLater(
        fixture.open(address, policy: policy, followRedirects: false),
        throwsFormatException,
      );
    },
  );

  test(
    'production transport blocks loopback before a request reaches it',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var requests = 0;
      server.listen((request) {
        requests++;
        request.response.close();
      });
      final client = MediaHttpClient();
      addTearDown(() async {
        client.close();
        await server.close(force: true);
      });
      for (final host in ['127.0.0.1', 'localhost']) {
        await expectLater(
          client.open(
            Uri.parse('http://$host:${server.port}/'),
            policy: HeaderPolicy({}),
          ),
          throwsFormatException,
        );
      }
      expect(requests, 0);
    },
  );

  test('headers cannot override routing or inject additional requests', () {
    final uri = Uri.parse('https://media.test/');
    final policy = HeaderPolicy({
      uri: {
        'Host': '127.0.0.1',
        'Connection': 'upgrade',
        'Transfer-Encoding': 'chunked',
        'X-Evil': 'value\r\nInjected: yes',
        'Authorization': 'Bearer legitimate',
        'Referer': 'https://media.test/',
      },
    });
    expect(policy.forUri(uri), {
      'Authorization': 'Bearer legitimate',
      'Referer': 'https://media.test/',
    });
    expect(policy.forUri(Uri.parse('https://other.test/')), isEmpty);
  });
}
