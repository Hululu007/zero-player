import 'dart:convert';
import 'dart:io';

import '../../../core/network/cancellation_token.dart';
import '../domain/publication.dart';
import 'publication_catalogue.dart';
import 'publication_http.dart';
import 'publication_prelogin.dart';
import 'publication_website_markup.dart';

const zlibraryBySource = 'zlibrary-by';
const zlibrarySkSource = 'zlibrary-sk';
final zlibraryByHome = Uri.https('zh.z-lib.by', '/');
final zlibrarySkHome = Uri.https('zh.z-library.sk', '/');

bool isZlibrarySource(String id) =>
    id == zlibraryBySource || id == zlibrarySkSource;

Uri zlibraryWebsiteSearch(Uri home, String query) =>
    query.isEmpty ? home : home.replace(pathSegments: ['s', query]);

final _bookRef = RegExp(r'^[1-9][0-9]{0,15}/[a-fA-F0-9]{5,64}$');
final _accountId = RegExp(r'^[0-9]{1,20}$');
final _accountKey = RegExp(r'^[A-Za-z0-9_-]{8,256}$');
const _unsupported = PublicationFailure(PublicationProblem.unsupported);
const _loginRequired = PublicationFailure(PublicationProblem.login);
const _invalid = PublicationFailure(PublicationProblem.invalid);

final class ZlibraryCatalogue
    implements
        ProgressivePublicationCatalogue,
        DownloadablePublicationCatalogue {
  ZlibraryCatalogue.by(this.http)
    : source = zlibraryBySource,
      // The published .by entry currently redirects to this origin.
      origin = Uri.https('zh.z101.by', '/');
  ZlibraryCatalogue.sk(this.http)
    : source = zlibrarySkSource,
      origin = zlibrarySkHome;

  final PublicationHttp http;
  final String source;
  final Uri origin;
  PublicationPrelogin? prelogin;
  GuestShareSession? _session;
  CancellationToken? _login;
  bool _preconfiguredSession = false;

  bool get signedIn => _session != null;

  void signOut() {
    _login?.cancel();
    _session = null;
    _preconfiguredSession = false;
  }

  void revokePrelogin() {
    if (_preconfiguredSession) signOut();
  }

  Future<void> signIn(
    String email,
    String password,
    CancellationToken parent, {
    bool preconfigured = false,
  }) async {
    _login?.cancel();
    final token = _login = CancellationToken();
    final detach = parent.listen(token.cancel);
    try {
      if (email.trim().isEmpty ||
          email.length > 320 ||
          password.isEmpty ||
          password.length > 512) {
        throw const FormatException('请输入邮箱和密码');
      }
      final response = await _request(
        '/eapi/user/login',
        token,
        form: {'email': email.trim(), 'password': password},
        signingIn: true,
      );
      final user = response['user'];
      if (user is! Map) throw _invalid;
      final id = _identifier(user['id']);
      final key = user['remix_userkey'];
      if (!_accountId.hasMatch(id) ||
          key is! String ||
          !_accountKey.hasMatch(key)) {
        throw _invalid;
      }
      final cookies = GuestShareSession(_sameOrigin);
      cookies.receive(origin, [
        Cookie('remix_userid', id)..secure = true,
        Cookie('remix_userkey', key)..secure = true,
      ]);
      token.check();
      _session = cookies;
      _preconfiguredSession = preconfigured;
    } finally {
      detach();
      if (identical(_login, token)) _login = null;
    }
  }

  @override
  Future<void> check(CancellationToken token) async {
    await _listing('', 1, token);
  }

  @override
  Future<List<PublicationEdition>> search(
    String query,
    CancellationToken token, {
    required int maxPages,
    required bool Function(String) allowed,
    PublicationFieldSearch? filter,
    Future<void> Function(List<PublicationEdition>)? onProgress,
  }) async {
    final books = <String, PublicationEdition>{};
    final limit = query.isEmpty ? 1 : maxPages.clamp(1, 5);
    for (var page = 1; page <= limit; page++) {
      final List rows;
      try {
        rows = await _listing(query, page, token);
      } on Exception catch (error) {
        token.check();
        if (page == 1 || !isPublicationNetworkFailure(error)) rethrow;
        break;
      }
      final before = books.length;
      for (final row in rows.take(50).whereType<Map>()) {
        token.check();
        final book = _edition(row);
        if (book != null &&
            allowed('${book.title} ${book.author}') &&
            (filter?.matches(book) ?? true)) {
          books.putIfAbsent(book.id, () => book);
        }
      }
      if (rows.length < 25) break;
      if (page < limit && books.length > before) {
        await onProgress?.call(books.values.toList());
      }
    }
    return books.values.toList();
  }

  Future<List> _listing(String query, int page, CancellationToken token) async {
    final response = await _withPrelogin(
      token,
      () => _request(
        query.isEmpty ? '/eapi/book/most-popular' : '/eapi/book/search',
        token,
        form: query.isEmpty
            ? null
            : {'message': query, 'page': '$page', 'limit': '25'},
        session: _session,
      ),
    );
    final books = response['books'];
    if (books is! List) throw _invalid;
    return books;
  }

  PublicationEdition? _edition(Map row) {
    final ref = '${_identifier(row['id'])}/${row['hash']}';
    final title = publicationLabel(row['title']);
    if (!_bookRef.hasMatch(ref) || title.isEmpty) return null;
    final bookLink = _bookPage(ref);
    final publishedPage = publicationCoverUrl(
      origin,
      row['url'],
      (uri) =>
          _sameOrigin(uri) && uri.path.startsWith('/book/') && !uri.hasQuery,
    );
    final format = _format(row['extension']);
    final isbns =
        [
              ...publicationLabel(row['identifier'], max: 512).split(','),
              publicationLabel(row['isbn']),
            ]
            .map((value) => normalizedIsbn(value.trim()))
            .where((value) => value.isNotEmpty)
            .toSet();
    return PublicationEdition(
      id: publicationId('$source:$ref'),
      title: title,
      author: publicationLabel(row['author']),
      isbn: isbns.firstOrNull ?? '',
      alternateIsbns: isbns.skip(1).toList(),
      language: publicationLabel(row['language']),
      edition: publicationLabel(row['edition']),
      publisher: publicationLabel(row['publisher']),
      license: '书目来自 Z-Library · 按条目核对使用权限',
      page: publishedPage ?? bookLink,
      cover: publicationCoverUrl(
        origin,
        row['cover'],
        (uri) =>
            _sameOrigin(uri) ||
            hostIn(uri, 'z-libcdn.com') ||
            uri.host == 's3proxy-alp2-covers.cdn-zlib.sk',
      ),
      candidates: [
        if (format != null)
          AcquisitionCandidate(
            source: source,
            link: bookLink,
            page: bookLink,
            format: format,
          ),
      ],
    );
  }

  Uri _bookPage(String ref) => origin.resolve('/book/$ref');

  @override
  Future<PublicationDownload> download(
    AcquisitionCandidate candidate,
    CancellationToken token,
  ) => _withPrelogin(token, () => _file(candidate, token));

  Future<PublicationDownload> _file(
    AcquisitionCandidate candidate,
    CancellationToken token,
  ) async {
    final path = candidate.link.path;
    final ref = path.startsWith('/book/') ? path.substring(6) : '';
    if (candidate.source != source ||
        !_bookRef.hasMatch(ref) ||
        candidate.link != _bookPage(ref) ||
        candidate.page != candidate.link ||
        candidate.fileId != null) {
      throw _unsupported;
    }
    final session = _session;
    if (session == null) throw _loginRequired;
    final response = await _request(
      '/eapi/book/$ref/file',
      token,
      session: session,
    );
    final file = response['file'];
    if (file is! Map || _format(file['extension']) != candidate.format) {
      throw _invalid;
    }
    final rawLink = file['downloadLink'];
    final link = rawLink is String ? Uri.tryParse(rawLink) : null;
    if (link == null) throw _invalid;
    void restrict(Uri target) {
      if (!identical(_session, session)) throw _loginRequired;
      validatePublicationAddress(target);
      if (target.scheme != 'https' ||
          target.port != 443 ||
          target.userInfo.isNotEmpty ||
          target.hasFragment) {
        throw _unsupported;
      }
    }

    restrict(link);
    return PublicationDownload(link, scope: restrict, allowRanges: false);
  }

  Future<T> _withPrelogin<T>(
    CancellationToken token,
    Future<T> Function() work,
  ) async {
    final accounts = prelogin;
    await accounts?.refresh();
    try {
      return await work();
    } on PublicationFailure catch (error) {
      if (error.problem != PublicationProblem.login || accounts == null) {
        rethrow;
      }
      final loggedIn = await accounts.attempt(
        source == zlibraryBySource
            ? PreloginSite.zlibraryBy
            : PreloginSite.zlibrarySk,
        origin,
        token,
        (credentials, request) async {
          if (credentials.page != origin.resolve('/eapi/user/login')) {
            throw _unsupported;
          }
          await signIn(
            credentials.username,
            credentials.password,
            request,
            preconfigured: true,
          );
          return true;
        },
      );
      if (loggedIn != true) rethrow;
      return work();
    }
  }

  bool _sameOrigin(Uri target) =>
      target.scheme == 'https' &&
      target.port == 443 &&
      target.host == origin.host &&
      target.userInfo.isEmpty;

  Future<Map> _request(
    String path,
    CancellationToken token, {
    Map<String, String>? form,
    GuestShareSession? session,
    bool signingIn = false,
  }) async {
    final address = origin.resolve(path);
    void scope(Uri target) {
      if (target != address) throw _unsupported;
      if (session != null && !identical(_session, session)) {
        throw _loginRequired;
      }
    }

    try {
      return await withPublicationRequestDeadline(
        token,
        publicationCatalogueDeadline,
        (token) async {
          final payload = await http.open(
            address,
            token,
            scope: scope,
            form: form,
            plainForm: true,
            guest: session?.freeze(),
            redirect: false,
            interactive: signingIn,
            accept: 'application/json',
            acceptGzip: true,
            originHeaders: const {'source': 'android'},
          );
          final status = payload.response.statusCode;
          if ({301, 302, 303, 307, 308, 513, 517}.contains(status) ||
              payload.response.headers.value('cf-mitigated') == 'challenge') {
            await discardPublicationResponse(payload);
            throw const PublicationFailure(PublicationProblem.challenge);
          }
          final mime = payload.response.headers.contentType?.mimeType;
          if (status == 403 && mime != 'application/json') {
            await discardPublicationResponse(payload);
            throw const PublicationFailure(PublicationProblem.challenge);
          }
          if (status == 200 && publicationWebsiteHtml(mime)) {
            await discardPublicationResponse(payload);
            throw const PublicationFailure(PublicationProblem.challenge);
          }
          final body = await http.readText(
            payload,
            token,
            scope: scope,
            maxBytes: 768 << 10,
            allowGzip: true,
            acceptedStatuses: const {200, 400, 403, 422},
          );
          final data = jsonDecode(body);
          if (data is! Map) throw _invalid;
          if (data['success'] == true || data['success'] == 1) {
            if (status != 200) throw _invalid;
            return data;
          }
          final message = publicationLabel(data['error']).toLowerCase();
          if (message.contains('quota') ||
              message.contains('limit') ||
              message.contains('too many') ||
              message.contains('下载上限')) {
            throw const PublicationFailure(PublicationProblem.rateLimit);
          }
          if (signingIn ||
              message.contains('login') ||
              message.contains('log in') ||
              message.contains('auth') ||
              message.contains('登录') ||
              message.contains('登入') ||
              message.contains('登錄')) {
            throw _loginRequired;
          }
          if (message == 'access denied' ||
              message == '拒绝访问' ||
              message == '拒絕存取') {
            throw const PublicationFailure(PublicationProblem.sourceDenied);
          }
          if (status == 403) {
            throw const PublicationFailure(PublicationProblem.challenge);
          }
          if (message.contains('not found')) {
            throw const PublicationFailure(PublicationProblem.missing);
          }
          throw _invalid;
        },
      );
    } on PublicationFailure catch (error) {
      if (error.problem == PublicationProblem.login &&
          session != null &&
          identical(_session, session)) {
        _session = null;
      }
      rethrow;
    } on FormatException {
      throw _invalid;
    }
  }
}

String _identifier(Object? value) => switch (value) {
  String() => value,
  int() => '$value',
  _ => '',
};

PublicationFormat? _format(Object? extension) => extension is String
    ? PublicationFormat.fromName('book.${extension.trim()}')
    : null;
