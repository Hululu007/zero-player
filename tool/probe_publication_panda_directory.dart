import 'dart:convert';
import 'dart:io';

import 'package:html/parser.dart' as html;
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/document_encoding.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/features/publications/data/publication_http.dart';
import 'package:zero_player/features/publications/domain/publication.dart';

final _domain = RegExp(
  r'^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{1,62}$',
);
final _verification = RegExp(
  r'<title[^>]*>[^<]{0,100}(?:just a moment|网页验证|人机验证|安全验证)'
  r'|checking the security of your connection',
  caseSensitive: false,
);
final _search = RegExp(
  r'<(?:input|form)\b[^>]{0,512}(?:search|检索|搜索)',
  caseSensitive: false,
);
final _htmlPrefix = RegExp(
  r'<(?:!doctype\s+html|html\b|head\b|title\b)',
  caseSensitive: false,
);
final _bookPath = RegExp(
  r'/(?:books?[/_-]|(?:ebook|product)s?/|archives?/|volumes?/)',
  caseSensitive: false,
);
final _filePath = RegExp(r'\.(?:epub|mobi|azw3?|pdf)$', caseSensitive: false);

Future<void> main(List<String> args) async {
  if (args.length != 2) {
    stderr.writeln(
      'Usage: dart run tool/probe_publication_panda_directory.dart DIRECTORY.json OUTPUT.json',
    );
    exitCode = 64;
    return;
  }
  final groups =
      (jsonDecode(await File(args[0]).readAsString()) as Map)['groups'] as List;
  final targets = <Uri>{};
  for (final group in groups) {
    for (final entry in group['entries'] as List) {
      if (const {'auxiliary', 'native', 'invalid'}.contains(entry['status'])) {
        continue;
      }
      final uri = Uri.tryParse(entry['original'] as String);
      if (uri == null ||
          !const {'http', 'https'}.contains(uri.scheme) ||
          !_domain.hasMatch(uri.host) ||
          uri.userInfo.isNotEmpty ||
          uri.hasPort && uri.port != (uri.scheme == 'https' ? 443 : 80)) {
        continue;
      }
      final address = Uri(
        scheme: 'https',
        host: uri.host,
        path: uri.path.isEmpty ? '/' : uri.path,
        query: uri.hasQuery ? uri.query : null,
      );
      targets.add(address);
    }
  }

  final network = MediaHttpClient(timeout: const Duration(seconds: 7));
  final client = PublicationHttp(network, authorize: (_) {});
  final results = <String, Map<String, Object>>{};
  final pending = targets.iterator;
  Future<void> worker() async {
    while (pending.moveNext()) {
      final address = pending.current;
      results[address.toString()] = await _probe(client, address);
    }
  }

  try {
    await Future.wait(List.generate(12, (_) => worker()));
    await File(args[1]).writeAsString(jsonEncode(results));
    stdout.writeln('Checked ${results.length} HTTPS directory targets');
  } finally {
    network.close();
  }
  await stdout.flush();
  exit(0);
}

Future<Map<String, Object>> _probe(PublicationHttp http, Uri uri) async {
  try {
    return await withPublicationRequestDeadline(
      CancellationToken(),
      const Duration(seconds: 9),
      (token) async {
        final result = await http.open(
          uri,
          token,
          redirect: false,
          range: 'bytes=0-32767',
        );
        final response = result.response;
        final contentType = response.headers.value('content-type');
        final type = contentType?.split(';').first.trim().toLowerCase();
        var mime = type != null && type.contains('/') ? type : null;
        final location = response.headers.value('location');
        final redirect = location == null ? null : uri.resolve(location);
        var search = false;
        var verification =
            response.headers.value('cf-mitigated') == 'challenge';
        var signals = <String, Object>{};
        if (const {null, 'text/html', 'application/xhtml+xml'}.contains(mime) &&
            const {200, 206, 403}.contains(response.statusCode)) {
          final bytes = <int>[];
          await for (final part in result.body) {
            bytes.addAll(part.take(32768 - bytes.length));
            if (bytes.length >= 32768) break;
          }
          final fragment = _decodePrefix(bytes, contentType);
          if (mime != null || _htmlPrefix.hasMatch(fragment)) {
            mime = 'text/html';
            search = _search.hasMatch(fragment);
            verification = verification || _verification.hasMatch(fragment);
            signals = _catalogueSignals(fragment, uri);
          }
        } else {
          await discardPublicationResponse(result);
        }
        return {
          'status': response.statusCode,
          'mime': ?mime,
          if (redirect != null) 'redirectHost': redirect.host,
          if (redirect != null) 'redirectScheme': redirect.scheme,
          if (search) 'searchForm': true,
          if (verification) 'verification': true,
          ...signals,
        };
      },
    );
  } on PublicationFailure catch (error) {
    return {'failure': error.problem.name};
  } on Exception catch (error) {
    return {'failure': error.runtimeType.toString()};
  }
}

String _decodePrefix(List<int> bytes, String? contentType) {
  try {
    return decodeDocumentText(bytes, contentType: contentType);
  } on FormatException {
    return utf8.decode(bytes, allowMalformed: true);
  }
}

Map<String, Object> _catalogueSignals(String body, Uri address) {
  final document = html.parse(body);
  final title = publicationLabel(
    document.querySelector('title')?.text,
    max: 120,
  );
  final paths = <String>{};
  for (final link in document.querySelectorAll('a[href]')) {
    final raw = link.attributes['href']!;
    if (raw.length > 1024) continue;
    final target = Uri.tryParse(raw);
    if (target == null) continue;
    final resolved = address.resolveUri(target);
    if (resolved.scheme == 'https' &&
        resolved.origin == address.origin &&
        resolved.userInfo.isEmpty) {
      paths.add(resolved.path);
    }
  }
  final books = paths.where(_bookPath.hasMatch).length;
  final files = paths.where(_filePath.hasMatch).length;
  return {
    if (title.isNotEmpty) 'title': title,
    if (books > 0) 'cataloguePaths': books,
    if (files > 0) 'documentPaths': files,
  };
}
