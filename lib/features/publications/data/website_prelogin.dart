import '../../../core/network/cancellation_token.dart';
import '../../../core/network/media_http_client.dart';
import '../domain/publication.dart';
import 'publication_http.dart';
import 'publication_prelogin.dart';
import 'publication_website_markup.dart';
import 'publication_website_target.dart';

final class WebsitePrelogin {
  WebsitePrelogin(this.accounts);

  final PublicationPrelogin accounts;
  final _sessions = <String, (int, GuestShareSession)>{};
  PublicationHttp get _http => accounts.http;

  Future<PublicationDownload> bind(
    Uri link,
    PublicationDownload original,
  ) async {
    if (!eligible(link, original)) return original;
    final Uri? page;
    try {
      page = await accounts.websitePage(link);
    } on PublicationFailure catch (error) {
      if (error.problem != PublicationProblem.storage) rethrow;
      return original;
    }
    if (page == null) return original;
    final revision = accounts.revision;
    final session = _sessions[link.origin];
    final cookies = session?.$1 == revision && session!.$2.hasCookies
        ? session.$2.freeze()
        : null;
    if (cookies == null) {
      _sessions.remove(link.origin);
    }
    return PublicationDownload(
      original.uri,
      scope: (target) {
        if (revision != accounts.revision) throw const RequestCancelled();
        original.scope?.call(target);
      },
      guest: cookies,
      referer: original.referer,
      detectGuestQuota: original.detectGuestQuota,
      allowRanges: original.allowRanges,
      rangeChunkBytes: original.rangeChunkBytes,
      preferWhole: original.preferWhole,
      rangeTarget: original.rangeTarget,
      mapRedirect: original.mapRedirect,
      userAgent: original.userAgent,
      responseProblem: original.responseProblem,
      preloginPage: page,
    );
  }

  bool eligible(Uri link, PublicationDownload original) =>
      original.guest == null &&
      original.takeResponse == null &&
      publicationSameWebsite(link, original.uri);

  Future<bool> signIn(Uri link, CancellationToken token) async {
    final origin = link.origin;
    final revision = accounts.revision;
    final cookies = await accounts.attempt(
      PreloginSite.website,
      link,
      token,
      (credentials, token) => _signIn(link, credentials, token),
    );
    if (cookies == null) return false;
    _sessions[origin] = (revision, cookies);
    return true;
  }

  void revoke() => _sessions.clear();

  Future<GuestShareSession> _signIn(
    Uri target,
    PreloginCredentials credentials,
    CancellationToken token,
  ) => withPublicationRequestDeadline(token, publicationCatalogueDeadline, (
    request,
  ) async {
    final page = credentials.page;
    bool allowed(Uri address) => publicationSameWebsite(page, address);
    void scope(Uri address) {
      if (!allowed(address)) {
        throw const PublicationFailure(PublicationProblem.unsupported);
      }
    }

    final cookies = GuestShareSession(allowed);
    final start = await _http.open(page, request, scope: scope, guest: cookies);
    final document = await _readPage(start, request, scope, allowed);
    final alternatives = [
      for (final form in document.forms)
        if (_credentials(form, credentials) case final values?) (form, values),
    ];
    final match = alternatives.singleOrNull;
    if (match == null) {
      throw const PublicationFailure(PublicationProblem.challenge);
    }
    final (form, values) = match;
    final before = cookies.forAddress(form.action);
    final targetBefore = cookies.forAddress(target);
    final response = await _http.open(
      form.action,
      request,
      scope: scope,
      guest: cookies,
      referer: document.uri,
      plainForm: true,
      form: values,
      redirect: false,
    );
    final status = response.response.statusCode;
    if (const {301, 302, 303}.contains(status)) {
      final location = response.response.headers.value('location');
      await discardPublicationResponse(response);
      if (location == null || location.length > 2048) {
        throw const PublicationFailure(PublicationProblem.challenge);
      }
      scope(response.uri.resolve(location));
    } else {
      final result = await _readPage(response, request, scope, allowed);
      if (result.forms.any((form) => form.passwordLogin)) {
        throw const PublicationFailure(PublicationProblem.login);
      }
    }
    if (cookies.forAddress(target) == null ||
        (cookies.forAddress(target) == targetBefore &&
            cookies.forAddress(form.action) == before)) {
      throw const PublicationFailure(PublicationProblem.login);
    }
    return cookies;
  });

  Future<PublicationWebsitePage> _readPage(
    HttpPayload response,
    CancellationToken token,
    PublicationRequestGuard scope,
    bool Function(Uri) allowed,
  ) async {
    final headers = response.response.headers;
    if (!publicationWebsiteHtml(headers.contentType?.mimeType) ||
        headers.value('cf-mitigated') == 'challenge') {
      await discardPublicationResponse(response);
      throw const PublicationFailure(PublicationProblem.challenge);
    }
    final markup = await _http.readText(
      response,
      token,
      maxBytes: 384 << 10,
      scope: scope,
      allowGzip: true,
    );
    return parsePublicationWebsitePage(markup, response.uri, allowed);
  }
}

Map<String, String>? _credentials(
  PublicationWebsiteForm form,
  PreloginCredentials credentials,
) {
  final fields = form.fields
      .where(
        (field) =>
            field.kind != PublicationWebsiteFieldKind.check || field.required,
      )
      .toList();
  if (!form.passwordLogin || fields.length != 2) return null;
  final user = fields
      .where(
        (field) => const {
          PublicationWebsiteFieldKind.text,
          PublicationWebsiteFieldKind.email,
          PublicationWebsiteFieldKind.phone,
        }.contains(field.kind),
      )
      .singleOrNull;
  final password = fields
      .where((field) => field.kind == PublicationWebsiteFieldKind.password)
      .singleOrNull;
  return user == null || password == null
      ? null
      : form.encode({
          user.name: credentials.username,
          password.name: credentials.password,
        });
}
