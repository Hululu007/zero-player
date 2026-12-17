import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/core/network/header_policy.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/core/network/request_trace.dart';
import 'package:zero_player/core/network/source_certificate.dart';
import 'package:zero_player/features/books/data/legado/legado_cookies.dart';

import '../../test_support/publication_catalogue_fixture.dart';

void main() {
  final origin = Uri.parse('https://books.example/');
  test(
    'redirects, other sources and diagnostic traces do not share received cookies',
    () async {
      final sent = <String>[];
      final traces = <Map<String, Object?>>[];
      await withPublicationCatalogue(
        (_) async {
          final http = MediaHttpClient();
          try {
            final base = DocumentClient(http);
            final first = LegadoCookieJar(origin).request(() => true);
            final other = LegadoCookieJar(origin).request(() => true);
            final client = DocumentClient.withSiteCookies(base, first);
            await traceRequests(traces, () async {
              await client.get(origin.resolve('/begin'));
              await client.get(origin.resolve('/read'));
              await DocumentClient.withSiteCookies(
                base,
                other,
              ).get(origin.resolve('/read'));
              await base.get(origin.resolve('/read'));
            });
            expect(sent, [
              '/begin -',
              '/foreign -',
              '/read layout=paper',
              '/read -',
              '/read -',
            ]);
            expect(first.header(origin), 'layout=paper');
            expect(other.header(origin), isEmpty);
            expect(traces, hasLength(5));
            expect(jsonEncode(traces), isNot(contains('layout=')));
          } finally {
            http.close();
          }
        },
        host: origin.host,
        extraHosts: {'images.example'},
        respond: (req) async {
          final path = req.uri.path;
          sent.add('$path ${req.headers.value('cookie') ?? '-'}');
          if (path == '/begin') {
            req.response.headers.add(
              'set-cookie',
              'layout=paper; Path=/; Secure',
            );
            req.response.headers.set(
              'location',
              'https://images.example/foreign',
            );
            req.response.statusCode = 302;
          } else if (path == '/foreign') {
            req.response.headers.add(
              'set-cookie',
              'layout=other; Path=/; Secure',
            );
          }
          req.response.write('ok');
          await req.response.close();
        },
      );
    },
  );
  test('certificate exceptions cannot send or set temporary cookies', () async {
    final sent = <String?>[];
    await withPublicationCatalogue(
      (_) async {
        final http = MediaHttpClient();
        final active = LegadoCookieJar(origin).request(() => true);
        active.receive(origin, ['layout=paper; Path=/']);
        final client = DocumentClient.withSiteCookies(
          DocumentClient(http, sourceCertificates: true),
          active,
        );
        try {
          final certificate = SourceCertificate(
            HeaderPolicy.origin(origin),
            'untrusted',
            () => true,
          );
          await certificate.run(() => client.get(origin));
          expect(sent, [null]);
          expect(active.header(origin), 'layout=paper');
        } finally {
          http.close();
        }
      },
      host: origin.host,
      respond: (req) async {
        sent.add(req.headers.value('cookie'));
        req.response.headers.add('set-cookie', 'layout=other; Path=/');
        req.response.write('ok');
        await req.response.close();
      },
    );
  });
}
