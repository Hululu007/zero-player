import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../../../core/network/cancellation_token.dart';
import '../domain/publication.dart';
import 'prelogin_cipher.dart';
import 'publication_http.dart';
import 'publication_share_provider.dart';
import 'publication_store.dart';

enum PreloginSite {
  pan123('123 云盘', 'https://user.123pan.cn/api/user/sign_in'),
  zlibraryBy('Z-Library（.by）', 'https://zh.z101.by/eapi/user/login'),
  zlibrarySk('Z-Library（.sk）', 'https://zh.z-library.sk/eapi/user/login'),
  website('自定义网址', null);

  const PreloginSite(this.label, this.endpoint);
  final String label;
  final String? endpoint;
}

typedef PreloginProfile = ({PreloginSite site, Uri page, String username});
typedef PreloginCredentials = ({Uri page, String username, String password});
typedef _StoredProfile = ({PreloginSite site, PreloginCredentials credentials});

final class PublicationPrelogin {
  PublicationPrelogin(
    this.store,
    this.http,
    this.authorize, {
    this.reloadPolicy,
    this.onChanged,
    this.moduleAccess,
  });

  final PublicationStore store;
  final PublicationHttp http;
  final void Function(String) authorize;
  final Future<void> Function()? reloadPolicy;
  final void Function()? onChanged;
  final CancellationToken Function()? moduleAccess;
  static const _key = 'prelogin_credentials_v1';
  static const _cipher = PreloginCipher();
  final _pending = <String, _LoginAttempt>{};
  final _failedAt = <String, DateTime>{};
  String? _observed;
  bool _loaded = false;
  int _revision = 0;
  int get revision => _revision;

  Future<List<PreloginProfile>> profiles() async {
    final access = moduleAccess?.call();
    authorize('预登录配置');
    final profiles = await _read();
    access?.check();
    authorize('预登录配置');
    return [
      for (final (site: site, credentials: credentials) in profiles.values)
        (site: site, page: credentials.page, username: credentials.username),
    ];
  }

  Future<Uri?> websitePage(Uri address) async {
    final encrypted = await _encoded();
    final version = revision;
    final profile = (await _decode(encrypted))[address.origin];
    return version == revision && profile?.site == PreloginSite.website
        ? profile?.credentials.page
        : null;
  }

  Future<void> save(
    PreloginSite site,
    String website,
    String username,
    String password,
  ) async {
    final access = moduleAccess?.call();
    final page = _loginPage(site.endpoint ?? website.trim());
    if (site == PreloginSite.website &&
        PublicationShareProvider.of(page) != PublicationShareProvider.direct) {
      throw const FormatException('此网盘使用「网盘账号」中的授权或会话入口');
    }
    final origin = page.origin;
    final account = username.trim();
    if (account.isEmpty ||
        account.length > 320 ||
        password.isEmpty ||
        password.length > 512 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(account)) {
      throw const FormatException('请输入有效的账号和密码');
    }
    _authorize(page);
    await store.initialize();
    await store.db.atomic(() async {
      final profiles = await _read();
      if (!profiles.containsKey(origin) && profiles.length >= 24) {
        throw const FormatException('最多可配置 24 个站点');
      }
      profiles[origin] = (
        site: site,
        credentials: (page: page, username: account, password: password),
      );
      await _write(profiles, () {
        access?.check();
        _authorize(page);
      });
    }, tables: {'publication_preferences'});
    await refresh();
  }

  Future<void> remove(PreloginProfile profile) async {
    final access = moduleAccess?.call();
    authorize('预登录配置');
    await store.initialize();
    await store.db.atomic(() async {
      final profiles = await _read();
      if (profiles.remove(profile.page.origin) == null) return;
      await _write(profiles, () {
        access?.check();
        authorize('预登录配置');
      });
    }, tables: {'publication_preferences'});
    await refresh();
  }

  Future<T?> attempt<T extends Object>(
    PreloginSite site,
    Uri address,
    CancellationToken request,
    Future<T> Function(PreloginCredentials, CancellationToken) signIn,
  ) async {
    request.check();
    if (address.scheme != 'https' || address.port != 443) return null;
    final origin = address.origin;
    _authorize(address);
    final encrypted = await _encoded();
    final version = revision;
    final stored = (await _decode(encrypted))[origin];
    request.check();
    if (stored == null || stored.site != site) return null;
    await reloadPolicy?.call();
    _authorize(stored.credentials.page);
    request.check();
    if (version != revision) throw const RequestCancelled();
    final failedAt = _failedAt[origin];
    if (failedAt != null &&
        DateTime.now().difference(failedAt) < const Duration(seconds: 30)) {
      return null;
    }

    final pending = _pending.putIfAbsent(origin, () {
      final token = CancellationToken();
      return _LoginAttempt(token, () async {
        try {
          return await signIn(stored.credentials, token);
        } on PublicationFailure catch (error) {
          if (version == revision &&
              (error.problem == PublicationProblem.login ||
                  error.problem == PublicationProblem.challenge)) {
            _failedAt[origin] = DateTime.now();
          }
          rethrow;
        } finally {
          if (identical(_pending[origin]?.token, token)) {
            _pending.remove(origin);
          }
        }
      }());
    });
    pending.waiters++;
    final cancelled = Completer<Object>();
    final detach = request.listen(
      () => cancelled.completeError(const RequestCancelled()),
    );
    try {
      final value = await Future.any([pending.result, cancelled.future]);
      request.check();
      await refresh();
      request.check();
      if (version != revision) throw const RequestCancelled();
      _authorize(stored.credentials.page);
      return value as T;
    } finally {
      detach();
      if (--pending.waiters == 0) {
        if (identical(_pending[origin], pending)) _pending.remove(origin);
        pending.token.cancel();
      }
    }
  }

  void revoke() {
    _revision++;
    final active = _pending.values.toList();
    _pending.clear();
    _failedAt.clear();
    for (final attempt in active) {
      attempt.token.cancel();
    }
  }

  void _authorize(Uri page) {
    authorize('预登录 ${page.host}');
    http.authorize(page);
  }

  Future<void> refresh() async => _encoded();

  Future<String?> _encoded() async {
    final encoded = await store.preference(_key);
    final changed = _loaded && _observed != encoded;
    _observed = encoded;
    _loaded = true;
    if (changed) {
      revoke();
      onChanged?.call();
    }
    return encoded;
  }

  Future<Map<String, _StoredProfile>> _read() async =>
      _decode(await _encoded());

  Future<Map<String, _StoredProfile>> _decode(String? encoded) async {
    if (encoded == null || encoded.isEmpty) return {};
    final Uint8List data;
    try {
      data = await _transform(base64Decode(encoded), seal: false);
    } on FormatException {
      throw const PublicationFailure(PublicationProblem.storage);
    }
    try {
      final rows = jsonDecode(utf8.decode(data)) as List;
      return {
        for (final row in rows.cast<Map>())
          _loginPage(row['page'] as String).origin: (
            site: PreloginSite.values.byName(row['site'] as String),
            credentials: (
              page: _loginPage(row['page'] as String),
              username: row['username'] as String,
              password: row['password'] as String,
            ),
          ),
      };
    } on Object {
      throw const PublicationFailure(PublicationProblem.storage);
    } finally {
      data.fillRange(0, data.length, 0);
    }
  }

  Future<void> _write(
    Map<String, _StoredProfile> profiles,
    void Function() check,
  ) async {
    if (profiles.isEmpty) {
      check();
      store.db.beforeCommit(check);
      await store.setPreference(_key, '');
      return;
    }
    final plaintext = Uint8List.fromList(
      utf8.encode(
        jsonEncode([
          for (final (site: site, credentials: entry) in profiles.values)
            {
              'site': site.name,
              'page': entry.page.toString(),
              'username': entry.username,
              'password': entry.password,
            },
        ]),
      ),
    );
    final encrypted = await _transform(plaintext, seal: true);
    check();
    store.db.beforeCommit(check);
    await store.setPreference(_key, base64Encode(encrypted));
  }

  Future<Uint8List> _transform(Uint8List value, {required bool seal}) async {
    try {
      return await _cipher.transform(value, seal: seal);
    } on Exception {
      throw const PublicationFailure(PublicationProblem.storage);
    } finally {
      value.fillRange(0, value.length, 0);
    }
  }
}

final class _LoginAttempt {
  _LoginAttempt(this.token, this.result);
  final CancellationToken token;
  final Future<Object> result;
  int waiters = 0;
}

Uri _loginPage(String value) {
  final page = Uri.tryParse(value);
  if (page == null ||
      page.scheme != 'https' ||
      page.port != 443 ||
      !page.host.contains('.') ||
      InternetAddress.tryParse(page.host) != null ||
      page.userInfo.isNotEmpty ||
      page.hasFragment ||
      page.hasQuery ||
      value.length > 2048) {
    throw const FormatException('请输入网站的 HTTPS 登录页地址');
  }
  validatePublicationAddress(page);
  return page;
}
