import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import '../../../core/network/cancellation_token.dart';
import '../domain/publication.dart';
import 'cloud_shared_file.dart';
import 'cloud_web_session.dart';
import 'publication_http.dart';

typedef _QuarkPage = ({List<Map> rows, bool more});

typedef QuarkAccountSession = CloudWebSession;

final class QuarkPublicShare {
  QuarkPublicShare(this.http, {this.session});
  final QuarkAccountSession? Function()? session;

  // Each attempt starts with a fresh share ticket. Never mix visitor and
  // account credentials, or request a transfer into the user's drive.
  Future<T> _guestFirst<T>(
    CancellationToken token,
    Future<T> Function(QuarkAccountSession?) attempt, {
    bool allowAccount = true,
  }) async {
    final account = allowAccount ? session?.call() : null;
    try {
      return await attempt(null);
    } on PublicationFailure catch (failure) {
      token.check();
      if (account == null ||
          (failure.problem != PublicationProblem.login &&
              failure.problem != PublicationProblem.guestLimit)) {
        rethrow;
      }
      account.checkActive();
      return attempt(account);
    }
  }

  final PublicationHttp http;
  static final _origin = Uri.https('pan.quark.cn', '/');
  static final _api = Uri.https('drive-pc.quark.cn', '/1/clouddrive/');
  // Keep the file negotiation and CDN requests on the same client profile.
  static const _downloadVersion = '6.9.7.761';
  static const _downloadAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36 '
      'QuarkPC/$_downloadVersion QuarkCloudDrivePC/$_downloadVersion '
      'quark-cloud-drive/2.5.40';
  static const _downloadChunkBytes = 4 << 20;
  static final _fid = RegExp(r'^[A-Za-z0-9_-]{1,80}$');
  static final _cdn = RegExp(r'^dl-guest-[a-z0-9-]+\.drive\.quark\.cn$');
  static final _accountCdn = RegExp(
    r'^dl-[a-z0-9-]+\.(?:pds|drive)\.quark\.cn$',
  );
  static const _pageSize = 100;
  static const _maxPagesPerFolder = 8;
  static const _directoryBudget = 20;
  static Uri get accountOrigin => _origin;

  Future<CloudSharedFile> findAccountFile(
    String path,
    QuarkAccountSession account,
    CancellationToken token,
  ) async {
    final parts = path.split('/');
    if (!path.startsWith('/') ||
        path.length > 1024 ||
        parts.length > 21 ||
        parts
            .skip(1)
            .any((part) => part.isEmpty || part == '.' || part == '..') ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(path)) {
      throw const FormatException('请输入夸克网盘中的完整文件路径，如 /资料/文件.zip');
    }
    var parent = '0';
    for (var index = 1; index < parts.length; index++) {
      final directory = index < parts.length - 1;
      final row = await _findAccountEntry(
        parent,
        parts[index],
        directory,
        account,
        token,
      );
      final id = row['fid'];
      if (id is! String || !_fid.hasMatch(id)) {
        throw const PublicationFailure(PublicationProblem.invalid);
      }
      if (directory) {
        parent = id;
      } else if (_file(row, parent, id) case final file?) {
        return file;
      } else {
        throw const PublicationFailure(PublicationProblem.invalid);
      }
    }
    throw const PublicationFailure(PublicationProblem.missing);
  }

  Future<Map> _findAccountEntry(
    String parent,
    String name,
    bool directory,
    QuarkAccountSession account,
    CancellationToken token,
  ) async {
    for (var page = 1; page <= _maxPagesPerFolder; page++) {
      final (result, _) = await _request(
        'file/sort',
        token,
        account: account,
        query: {
          'pdir_fid': parent,
          '_page': '$page',
          '_size': '$_pageSize',
          '_fetch_total': '1',
          '_sort': 'file_name:asc',
        },
      );
      final data = result['data'];
      final rows = data is Map ? data['list'] : null;
      if (rows is! List || rows.length > _pageSize) {
        throw const PublicationFailure(PublicationProblem.invalid);
      }
      for (final row in rows.whereType<Map>()) {
        if (row['file_name'] == name && row['dir'] == directory) return row;
      }
      final metadata = result['metadata'];
      final total = metadata is Map ? metadata['_total'] : null;
      if (total is int ? page * _pageSize >= total : rows.length < _pageSize) {
        throw const PublicationFailure(PublicationProblem.missing);
      }
    }
    throw const FormatException('该网盘目录文件较多，请将目标文件移到较小的目录后重试');
  }

  Future<PublicationDownload> resolveAccountFile(
    CloudSharedFile file,
    QuarkAccountSession account,
    CancellationToken token,
  ) async {
    final fid = file.id?.split(':').last;
    if (fid == null || !_fid.hasMatch(fid)) {
      throw const PublicationFailure(PublicationProblem.invalid);
    }
    final (result, _) = await _request(
      'file/download',
      token,
      account: account,
      query: {'sys': 'win32', 've': _downloadVersion},
      body: {
        'fids': [fid],
      },
    );
    final rows = result['data'];
    final row = rows is List ? rows.singleOrNull : null;
    if (row is! Map ||
        row['fid'] != fid ||
        row['size'] != file.bytes ||
        publicationLabel(row['file_name']) != file.name) {
      throw const PublicationFailure(PublicationProblem.invalid);
    }
    return _accountDownload(row['download_url'], account);
  }

  PublicationDownload _accountDownload(
    Object? raw,
    QuarkAccountSession account,
  ) {
    final url = raw is String && raw.length <= 8192 ? Uri.tryParse(raw) : null;
    if (url == null ||
        url.scheme != 'https' ||
        url.port != 443 ||
        url.hasFragment ||
        url.userInfo.isNotEmpty ||
        !_accountCdn.hasMatch(url.host)) {
      throw const PublicationFailure(PublicationProblem.unsupported);
    }
    return PublicationDownload(
      url,
      referer: _origin,
      guest: account.forOrigin(url),
      userAgent: _downloadAgent,
      rangeChunkBytes: _downloadChunkBytes,
      responseProblem: _downloadProblem,
      scope: (target) {
        account.checkActive();
        if (target.origin != url.origin || target.userInfo.isNotEmpty) {
          throw const PublicationFailure(PublicationProblem.unsupported);
        }
      },
    );
  }

  Future<List<PublicationSharedFile>> inspect(
    Uri link,
    String? code,
    CancellationToken token,
  ) => _inspect(link, code, token, (file, _) => sharedPublication(file));

  Future<List<CloudSharedFile>> inspectResources(
    Uri link,
    String? code,
    CancellationToken token,
  ) => _inspect(link, code, token, (file, _) => file);

  Future<CloudShareListing> inspectTree(
    Uri link,
    String? code,
    CancellationToken token, {
    bool preview = false,
  }) async {
    var truncated = false;
    final files = await _inspect(
      link,
      code,
      token,
      CloudShareItem.new,
      preview: preview,
      onLimit: () => truncated = true,
    );
    return (files: files, truncated: truncated);
  }

  Future<List<T>> _inspect<T>(
    Uri link,
    String? code,
    CancellationToken token,
    T? Function(CloudSharedFile, List<String>) select, {
    void Function()? onLimit,
    bool preview = false,
  }) async {
    return _guestFirst(token, (account) async {
      final id = _shareId(link);
      final guest = account == null
          ? GuestShareSession((uri) => uri.origin == _api.origin)
          : null;
      final ticket = await _ticket(
        id,
        code,
        token,
        guest: guest,
        account: account,
      );
      final folders = Queue.of([('0', 1, const <String>[])]);
      final seen = {'0'};
      final files = <T>[];
      final seenFiles = <String>{};
      for (
        var requests = 0;
        requests < (preview ? 8 : _directoryBudget) && folders.isNotEmpty;
        requests++
      ) {
        final (parent, index, path) = folders.removeFirst();
        final page = await _page(
          id,
          ticket,
          parent,
          index,
          token,
          guest: guest,
          account: account,
        );
        for (final row in page.rows) {
          final fid = row['fid'];
          if (fid is! String || !_fid.hasMatch(fid)) continue;
          if (row['dir'] == true) {
            if (seen.contains(fid)) continue;
            final folder = publicationLabel(row['file_name']);
            if (seen.length >= _directoryBudget) {
              onLimit?.call();
              continue;
            }
            seen.add(fid);
            folders.add((fid, 1, [...path, folder.isEmpty ? fid : folder]));
          } else if (_file(row, parent, fid) case final info?) {
            if (!seenFiles.add(info.id!)) continue;
            final file = select(info, path);
            if (file == null) continue;
            files.add(file);
            if (files.length >= (preview ? 6 : 600)) {
              onLimit?.call();
              return files;
            }
          }
        }
        if (page.more) {
          if (index < _maxPagesPerFolder) {
            folders.add((parent, index + 1, path));
          } else {
            onLimit?.call();
          }
        }
      }
      if (folders.isNotEmpty) onLimit?.call();
      return files;
    }, allowAccount: !preview);
  }

  Future<PublicationDownload> resolve(
    AcquisitionCandidate candidate,
    String? code,
    CancellationToken token, {
    bool retryWithAccount = false,
  }) {
    Future<PublicationDownload> attempt(QuarkAccountSession? account) =>
        _resolve(candidate.link, candidate.fileId, code, token, (file) {
          final book = sharedPublication(file);
          return book != null && candidate.matchesSharedFile(book);
        }, account);
    if (session?.call() case final account? when retryWithAccount) {
      return attempt(account);
    }
    return _guestFirst(token, attempt);
  }

  Future<PublicationDownload> resolveResource(
    Uri link,
    CloudSharedFile file,
    String? code,
    CancellationToken token, {
    bool allowAccount = false,
  }) => _guestFirst(
    token,
    (account) => _resolve(
      link,
      file.id,
      code,
      token,
      (current) => current == file,
      account,
    ),
    allowAccount: allowAccount,
  );

  Future<PublicationDownload> _resolve(
    Uri link,
    String? fileId,
    String? code,
    CancellationToken token,
    bool Function(CloudSharedFile) matches,
    QuarkAccountSession? account,
  ) async {
    final parts = fileId?.split(':');
    if (parts == null ||
        parts.length != 2 ||
        parts.any((part) => !_fid.hasMatch(part))) {
      throw const PublicationFailure(PublicationProblem.unsupported);
    }
    final id = _shareId(link);
    final guest = account == null
        ? GuestShareSession((uri) => uri.origin == _api.origin)
        : null;
    final ticket = await _ticket(
      id,
      code,
      token,
      guest: guest,
      account: account,
    );
    final parent = parts[0];
    final fid = parts[1];
    for (var index = 1; index <= _maxPagesPerFolder; index++) {
      final page = await _page(
        id,
        ticket,
        parent,
        index,
        token,
        guest: guest,
        account: account,
      );
      final row = page.rows.where((row) => row['fid'] == fid).firstOrNull;
      if (row != null) {
        final file = _file(row, parent, fid);
        final fileTicket = row['share_fid_token'];
        if (row['dir'] == true ||
            file == null ||
            !matches(file) ||
            !_isTicket(fileTicket)) {
          throw const PublicationFailure(PublicationProblem.invalid);
        }
        return _download(
          id,
          ticket,
          fid,
          fileTicket as String,
          token,
          guest,
          account,
        );
      }
      if (!page.more) break;
    }
    throw const PublicationFailure(PublicationProblem.missing);
  }

  CloudSharedFile? _file(Map row, String parent, String fid) {
    final name = publicationLabel(row['file_name']);
    final bytes = row['size'];
    if (row['dir'] == true || name.isEmpty || bytes is! int || bytes < 1) {
      return null;
    }
    return (name: name, id: '$parent:$fid', bytes: bytes);
  }

  String _shareId(Uri link) {
    final path = link.pathSegments;
    if (link.origin != _origin.origin ||
        path.length != 2 ||
        path.first != 's' ||
        !_fid.hasMatch(path.last)) {
      throw const PublicationFailure(PublicationProblem.unsupported);
    }
    return path.last;
  }

  bool _isTicket(Object? value) =>
      value is String && value.isNotEmpty && value.length <= 2048;

  Future<String> _ticket(
    String id,
    String? code,
    CancellationToken token, {
    GuestShareSession? guest,
    QuarkAccountSession? account,
  }) async {
    final (result, _) = await _request(
      'share/sharepage/token',
      token,
      guest: guest,
      account: account,
      body: {
        'pwd_id': id,
        'passcode': code ?? '',
        'support_visit_limit_private_share': true,
      },
    );
    final data = result['data'];
    final ticket = data is Map ? data['stoken'] : null;
    if (!_isTicket(ticket)) {
      throw PublicationFailure(
        data is Map && data['need_passcode'] == true
            ? PublicationProblem.shareCode
            : PublicationProblem.invalid,
      );
    }
    return ticket as String;
  }

  Future<_QuarkPage> _page(
    String id,
    String ticket,
    String parent,
    int index,
    CancellationToken token, {
    GuestShareSession? guest,
    QuarkAccountSession? account,
  }) async {
    final (result, _) = await _request(
      'share/sharepage/detail',
      token,
      guest: guest,
      account: account,
      query: {
        'pwd_id': id,
        'stoken': ticket,
        'pdir_fid': parent,
        'ver': '2',
        '_page': '$index',
        '_size': '$_pageSize',
        '_fetch_total': '1',
        '_sort': 'file_type:asc,file_name:asc',
      },
    );
    final data = result['data'];
    final rows = data is Map ? data['list'] : null;
    if (rows is! List || rows.length > _pageSize) {
      throw const PublicationFailure(PublicationProblem.invalid);
    }
    final metadata = result['metadata'];
    final total = metadata is Map ? metadata['_total'] : null;
    return (
      rows: rows.whereType<Map>().toList(),
      more: total is int ? index * _pageSize < total : rows.length == _pageSize,
    );
  }

  Future<PublicationDownload> _download(
    String id,
    String ticket,
    String fid,
    String fileTicket,
    CancellationToken token,
    GuestShareSession? guest,
    QuarkAccountSession? account,
  ) async {
    final (result, cookies) = await _request(
      'file/download',
      token,
      guest: guest,
      account: account,
      query: {'sys': 'win32', 've': _downloadVersion},
      body: {
        'pwd_id': id,
        'stoken': ticket,
        'fids': [fid],
        'fids_token': [fileTicket],
        'speedup_session': '',
        'token': '',
      },
    );
    final files = result['data'];
    final row = files is List && files.length == 1 ? files.first : null;
    final raw = row is Map && row['fid'] == fid ? row['download_url'] : null;
    final url = raw is String && raw.length <= 8192 ? Uri.tryParse(raw) : null;
    if (account != null) {
      account.checkActive();
      if (url != null && !_cdn.hasMatch(url.host)) {
        return _accountDownload(raw, account);
      }
    }
    if (url == null ||
        url.scheme != 'https' ||
        url.port != 443 ||
        url.hasFragment ||
        url.userInfo.isNotEmpty ||
        !_cdn.hasMatch(url.host)) {
      throw const PublicationFailure(PublicationProblem.unsupported);
    }
    final issued = _guestCookies(cookies);
    final stored = guest
        ?.forAddress(_api.resolve('file/download'))
        ?.split('; ')
        .first;
    return bindPublicationGuest(
      url,
      _origin,
      'quark.cn',
      [
        if (issued.isNotEmpty)
          ...issued
        else if (stored != null)
          Cookie('__pugs', stored.substring('__pugs='.length))
            ..domain = 'quark.cn'
            ..path = '/'
            ..secure = true,
      ],
      allowAnonymous: true,
      userAgent: _downloadAgent,
      rangeChunkBytes: _downloadChunkBytes,
      responseProblem: _downloadProblem,
    );
  }

  static PublicationProblem? _downloadProblem(int status) => switch (status) {
    HttpStatus.forbidden => PublicationProblem.downloadLinkRejected,
    HttpStatus.preconditionFailed => PublicationProblem.login,
    _ => null,
  };

  static List<Cookie> _guestCookies(List<Cookie> cookies) => [
    for (final cookie in cookies)
      if (cookie.name == '__pugs' &&
          const {'quark.cn', '.quark.cn'}.contains(cookie.domain) &&
          RegExp(r'^[^\x00-\x20\x7f;,]*$').hasMatch(cookie.value))
        cookie,
  ];

  Future<(Map, List<Cookie>)> _request(
    String path,
    CancellationToken token, {
    Map<String, String> query = const {},
    Map<String, Object?>? body,
    QuarkAccountSession? account,
    GuestShareSession? guest,
  }) async {
    final endpoint = _api
        .resolve(path)
        .replace(queryParameters: {'pr': 'ucpro', 'fr': 'pc', ...query});
    final response = await http.open(
      endpoint,
      token,
      json: body,
      referer: _origin,
      guest: account?.forOrigin(endpoint) ?? guest?.freeze(),
      userAgent: path == 'file/download' ? _downloadAgent : null,
      scope: (target) {
        if (target != endpoint) {
          throw const PublicationFailure(PublicationProblem.unsupported);
        }
      },
      redirect: false,
      interactive: true,
    );
    final status = response.response.statusCode;
    final mime = response.response.headers.contentType?.mimeType;
    // The API also uses HTTP 400 to carry structured guest-limit failures.
    if (status == HttpStatus.preconditionFailed) {
      await discardPublicationResponse(response);
      throw const PublicationFailure(PublicationProblem.login);
    }
    final guestFailure =
        status == HttpStatus.badRequest && mime == 'application/json';
    if (status == HttpStatus.ok && mime == 'text/html') {
      await discardPublicationResponse(response);
      throw const PublicationFailure(PublicationProblem.challenge);
    }
    final text = await http.readText(
      response,
      token,
      maxBytes: 768 << 10,
      acceptedStatuses: guestFailure
          ? const {HttpStatus.badRequest}
          : const {HttpStatus.ok},
    );
    final Object? result;
    try {
      result = jsonDecode(text);
    } on FormatException {
      throw const PublicationFailure(PublicationProblem.invalid);
    }
    if (result is! Map) {
      throw const PublicationFailure(PublicationProblem.invalid);
    }
    account?.checkActive();
    if (guestFailure || result['code'] != 0 || result['status'] != 200) {
      throw _failure(result);
    }
    final cookies = response.response.cookies;
    guest?.receive(endpoint, _guestCookies(cookies));
    return (result, cookies);
  }

  PublicationFailure _failure(Map result) {
    final message = publicationLabel(result['message']).toLowerCase();
    final problem = switch ((result['code'], result['status'])) {
      (23018, _) => PublicationProblem.guestLimit,
      (31001, _) || (_, 401) || (_, 412) => PublicationProblem.login,
      // Protected shares use business status 404 for both code errors.
      (41007 || 41008, _) => PublicationProblem.shareCode,
      (_, 404 || 410) => PublicationProblem.missing,
      (_, 429) => PublicationProblem.rateLimit,
      _ when message.contains('提取码') || message.contains('passcode') =>
        PublicationProblem.shareCode,
      _ when message.contains('验证码') || message.contains('captcha') =>
        PublicationProblem.challenge,
      (_, 403) => PublicationProblem.challenge,
      _ => PublicationProblem.unsupported,
    };
    return PublicationFailure(problem);
  }
}
