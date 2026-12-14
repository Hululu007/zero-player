import 'dart:convert';

import '../../../core/network/cancellation_token.dart';
import '../domain/publication.dart';
import 'cloud_shared_file.dart';
import 'publication_http.dart';
import 'publication_share_provider.dart';

final class BaiduAccountDownload {
  BaiduAccountDownload(this.http);

  final PublicationHttp http;
  static final origin = Uri.https('pan.baidu.com', '/');
  static const _pageSize = 100;
  static final _id = RegExp(r'^[1-9][0-9]{0,19}$');

  Future<CloudSharedFile> find(
    String path,
    String accessToken,
    CancellationToken token,
  ) async {
    final parts = path.split('/');
    if (!path.startsWith('/') ||
        path.length > 1024 ||
        parts
            .skip(1)
            .any((part) => part.isEmpty || part == '.' || part == '..') ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(path)) {
      throw const FormatException('请输入百度网盘中的完整文件路径，如 /资料/文件.zip');
    }
    final directory = path.substring(0, path.lastIndexOf('/'));
    for (var page = 0; page < 50; page++) {
      final rows = await _request(
        'file',
        {
          'method': 'list',
          'dir': directory.isEmpty ? '/' : directory,
          'start': '${page * _pageSize}',
          'limit': '$_pageSize',
        },
        accessToken,
        token,
      );
      if (rows.length > _pageSize) {
        throw const PublicationFailure(PublicationProblem.invalid);
      }
      for (final row in rows) {
        if (row['path'] != path || row['isdir'] != 0) continue;
        final file = _file(row, path);
        if (file != null) return file;
        throw const PublicationFailure(PublicationProblem.invalid);
      }
      if (rows.length < _pageSize) {
        throw const PublicationFailure(PublicationProblem.missing);
      }
    }
    throw const FormatException('该网盘目录文件较多，请将目标文件移到较小的目录后重试');
  }

  Future<PublicationDownload> resolve(
    CloudSharedFile file,
    String path,
    String accessToken,
    CancellationToken token,
  ) async {
    final id = file.id;
    if (id == null || !_id.hasMatch(id)) {
      throw const PublicationFailure(PublicationProblem.invalid);
    }
    final rows = await _request(
      'multimedia',
      {'method': 'filemetas', 'fsids': '[$id]', 'dlink': '1'},
      accessToken,
      token,
    );
    if (rows.isEmpty) {
      throw const PublicationFailure(PublicationProblem.missing);
    }
    final row = rows.singleOrNull;
    final raw = row?['dlink'];
    final link = raw is String ? Uri.tryParse(raw) : null;
    if (row == null ||
        row['path'] != path ||
        row['isdir'] != 0 ||
        _file(row, path) != file ||
        link == null) {
      throw const PublicationFailure(PublicationProblem.invalid);
    }
    _downloadScope(link);
    if (link.host != 'd.pcs.baidu.com') {
      throw const PublicationFailure(PublicationProblem.unsupported);
    }
    final query = Uri(queryParameters: {'access_token': accessToken}).query;
    final authorized = link.replace(
      query: link.hasQuery ? '${link.query}&$query' : query,
    );
    return PublicationDownload(
      authorized,
      scope: (target) {
        // Only the initial download endpoint may carry the account token.
        _downloadScope(target, allowToken: target == authorized);
      },
    );
  }

  Future<List<Map>> _request(
    String api,
    Map<String, String> query,
    String accessToken,
    CancellationToken token,
  ) async {
    if (!validBaiduPublicationToken(accessToken)) {
      throw const PublicationFailure(PublicationProblem.login);
    }
    final uri = origin.replace(
      path: '/rest/2.0/xpan/$api',
      queryParameters: {...query, 'access_token': accessToken},
    );
    void scope(Uri target) {
      if (target != uri) {
        throw const PublicationFailure(PublicationProblem.unsupported);
      }
    }

    final response = await http.open(uri, token, scope: scope, redirect: false);
    final body = await http.readText(
      response,
      token,
      maxBytes: 512 << 10,
      scope: scope,
    );
    final Object? data;
    try {
      data = jsonDecode(body);
    } on FormatException {
      throw const PublicationFailure(PublicationProblem.invalid);
    }
    final problem = switch (data is Map ? data['errno'] : null) {
      0 => null,
      -6 || 111 => PublicationProblem.login,
      -9 => PublicationProblem.missing,
      _ => PublicationProblem.invalid,
    };
    if (problem != null) throw PublicationFailure(problem);
    final rows = (data as Map)['list'];
    if (rows is! List || rows.any((row) => row is! Map)) {
      throw const PublicationFailure(PublicationProblem.invalid);
    }
    return rows.cast<Map>();
  }

  static CloudSharedFile? _file(Map row, String path) {
    final id = '${row['fs_id']}';
    final name = publicationLabel(path.split('/').last);
    final bytes = row['size'];
    return _id.hasMatch(id) && name.isNotEmpty && bytes is int && bytes >= 0
        ? (name: name, id: id, bytes: bytes)
        : null;
  }

  static void _downloadScope(Uri uri, {bool allowToken = false}) {
    if (uri.scheme != 'https' ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        (!allowToken && uri.queryParameters.containsKey('access_token')) ||
        !const [
          'pcs.baidu.com',
          'baidupcs.com',
        ].any((host) => hostIn(uri, host))) {
      throw const PublicationFailure(PublicationProblem.unsupported);
    }
  }
}
