import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'cancellation_token.dart';
import 'header_policy.dart';
import 'media_http_client.dart';
import 'request_scheduler.dart';
import 'network_budget.dart';
import 'document_encoding.dart';
import 'source_certificate.dart';

enum FailureKind {
  cancelled,
  timeout,
  network,
  http,
  invalid,
  unsupported,
  storage,
}

final _documentRetriesDisabled = Object();

bool get documentRetriesAllowed =>
    Zone.current[_documentRetriesDisabled] != true;

/// A caller that owns retry and backoff for a logical operation can avoid
/// multiplying its attempts with the default retries on each GET.
Future<T> withoutDocumentRetries<T>(Future<T> Function() action) =>
    runZoned(action, zoneValues: {_documentRetriesDisabled: true});

final class RemoteFailure implements Exception {
  const RemoteFailure(this.kind, this.message, {this.status, this.retryAfter});
  final FailureKind kind;
  final String message;
  final int? status;
  final Duration? retryAfter;
  @override
  String toString() => message;
}

/// Inspect one response without following redirects or retrying HTTP errors.
enum DocumentProbe { get, head }

final class Document {
  const Document(
    this.uri,
    this.bytes, {
    this.contentType,
    this.statusCode = 200,
    this.retryAfter,
    this.contentLength,
    this.location,
  });
  final int statusCode;
  final Duration? retryAfter;
  final int? contentLength;
  final String? location;
  final Uri uri;
  final List<int> bytes;
  final String? contentType;
  String get text => decodeDocumentText(bytes, contentType: contentType);
  Object? get json => jsonDecode(text);
}

final class DocumentClient {
  const DocumentClient(this.http, {this.sourceCertificates = false})
    : _siteCookies = null;

  DocumentClient.withSiteCookies(DocumentClient base, HttpSiteCookies cookies)
    : http = base.http,
      sourceCertificates = base.sourceCertificates,
      _siteCookies = cookies;

  final HttpSiteCookies? _siteCookies;
  final MediaHttpClient http;
  final bool sourceCertificates;

  /// Never replays a POST. A caller inspecting a 301, 302 or 303 must
  /// validate its Location separately before making any new request.
  Future<Document> postJson(
    Uri uri,
    Object data, {
    Map<String, String> headers = const {},
    int maxBytes = 2 * 1024 * 1024,
    CancellationToken? cancellation,
    bool captureRedirect = false,
  }) async {
    if (data is! Map<String, Object?> && data is! List<Object?>) {
      throw const FormatException('JSON 请求体应为对象或数组');
    }
    final bytes = utf8.encode(jsonEncode(data));
    return _post(
      uri,
      bytes,
      'application/json',
      captureRedirect: captureRedirect,
      headers: headers,
      maxBytes: maxBytes,
      cancellation: cancellation,
    );
  }

  /// Fixed form APIs only; redirects and automatic retries remain disabled.
  Future<Document> postForm(
    Uri uri,
    Map<String, String> data, {
    Map<String, String> headers = const {},
    int maxBytes = 2 * 1024 * 1024,
    CancellationToken? cancellation,
    Encoding encoding = utf8,
    bool captureRedirect = false,
  }) => _post(
    uri,
    utf8.encode(encodeDocumentForm(data, encoding)),
    'application/x-www-form-urlencoded;charset=${encoding == utf8 ? 'UTF-8' : encoding.name}',
    captureRedirect: captureRedirect,
    headers: headers,
    maxBytes: maxBytes,
    cancellation: cancellation,
  );

  Future<Document> postFormFields(
    Uri uri,
    Iterable<(String, String?)> fields, {
    required Map<String, String> headers,
    required int maxBytes,
    required CancellationToken cancellation,
    required Encoding encoding,
    required bool captureRedirect,
  }) => _post(
    uri,
    utf8.encode(encodeDocumentFormFields(fields, encoding)),
    'application/x-www-form-urlencoded;charset=${encoding == utf8 ? 'UTF-8' : encoding.name}',
    captureRedirect: captureRedirect,
    headers: headers,
    maxBytes: maxBytes,
    cancellation: cancellation,
  );

  /// UTF-8 text POST for speech. Shares form/JSON limits and redirect policy.
  Future<Document> postText(
    Uri uri,
    String body, {
    Map<String, String> headers = const {},
    required int maxBytes,
    required CancellationToken cancellation,
  }) => _post(
    uri,
    utf8.encode(body),
    'text/plain;charset=UTF-8',
    headers: headers,
    maxBytes: maxBytes,
    cancellation: cancellation,
  );

  Future<Document> _post(
    Uri uri,
    List<int> bytes,
    String contentType, {
    required Map<String, String> headers,
    required int maxBytes,
    required CancellationToken? cancellation,
    bool captureRedirect = false,
  }) async {
    if (bytes.length > 65536) throw const FormatException('请求体超过大小限制');
    final token = CancellationToken();
    final unlink = cancellation?.listen(token.cancel);
    final budget = NetworkBudget(const Duration(seconds: 25), token);
    try {
      final response = await http.open(
        uri,
        siteCookies: _siteCookies,
        method: 'POST',
        body: bytes,
        policy: HeaderPolicy({
          uri: {...headers, 'Content-Type': contentType},
        }),
        cancellation: token,
        priority: currentRequestPriority,
        onActivity: budget.activity,
      );
      if (response.response.statusCode != 200) {
        await response.body.take(0).drain<void>();
        if (captureRedirect &&
            const {301, 302, 303}.contains(response.response.statusCode)) {
          return _document(response, const []);
        }
        throw RemoteFailure(
          FailureKind.http,
          '服务返回错误 ${response.response.statusCode}',
          status: response.response.statusCode,
          retryAfter: _retryAfter(
            response.response.headers.value('retry-after'),
          ),
        );
      }
      return await _readDocument(response, maxBytes, false);
    } on RequestCancelled {
      throw RemoteFailure(
        cancellation?.isCancelled == true
            ? FailureKind.cancelled
            : FailureKind.timeout,
        cancellation?.isCancelled == true ? '操作已取消' : '请求超时',
      );
    } finally {
      budget.dispose();
      unlink?.call();
    }
  }

  Future<Document> get(
    Uri uri, {
    Map<String, String> headers = const {},
    int maxBytes = 2 * 1024 * 1024,
    CancellationToken? cancellation,
    RequestPriority? priority,
    bool gzip = false,
    void Function(int received)? onBytes,
    Duration? bodyIdleTimeout,
    void Function(bool active)? onActivity,
    Duration networkTimeout = const Duration(seconds: 25),
    bool retryRateLimit = true,
    DocumentProbe? probe,
    void Function(Uri target)? validateTarget,
    Uri Function(Uri target)? mapRedirect,
  }) async {
    final token = CancellationToken();
    final unlink = cancellation?.listen(token.cancel);
    final budget = NetworkBudget(networkTimeout, token, onActivity: onActivity);
    try {
      for (var attempt = 0; ; attempt++) {
        try {
          return await _getOnce(
            uri,
            headers: headers,
            maxBytes: maxBytes,
            cancellation: token,
            priority: priority ?? currentRequestPriority,
            gzip: gzip,
            onBytes: onBytes,
            bodyIdleTimeout: bodyIdleTimeout,
            onActivity: budget.activity,
            validateTarget: validateTarget,
            mapRedirect: mapRedirect,
            probe: probe,
          );
        } on RemoteFailure catch (failure) {
          final transient =
              failure.kind == FailureKind.network ||
              failure.kind == FailureKind.timeout ||
              {429, 502, 503, 504}.contains(failure.status);
          if (probe != null ||
              !transient ||
              !documentRetriesAllowed ||
              (!retryRateLimit && failure.status == 429) ||
              attempt >= 1 ||
              token.isCancelled ||
              (failure.retryAfter != null &&
                  failure.retryAfter! > const Duration(seconds: 3))) {
            rethrow;
          }
          budget.activity(false);
          await _delay(
            failure.retryAfter ?? const Duration(milliseconds: 400),
            token,
          );
        }
      }
    } on RequestCancelled {
      throw RemoteFailure(
        cancellation?.isCancelled == true
            ? FailureKind.cancelled
            : FailureKind.timeout,
        cancellation?.isCancelled == true ? '操作已取消' : '请求超时',
      );
    } on RemoteFailure {
      if (token.isCancelled && cancellation?.isCancelled != true) {
        throw const RemoteFailure(FailureKind.timeout, '请求超时');
      }
      rethrow;
    } finally {
      budget.dispose();
      unlink?.call();
    }
  }

  Future<void> _delay(Duration duration, CancellationToken token) async {
    token.check();
    final done = Completer<void>();
    final timer = Timer(
      duration > const Duration(seconds: 3)
          ? const Duration(seconds: 3)
          : duration,
      () {
        if (!done.isCompleted) done.complete();
      },
    );
    final unlink = token.listen(() {
      timer.cancel();
      if (!done.isCompleted) done.completeError(const RequestCancelled());
    });
    try {
      await done.future;
    } finally {
      unlink();
    }
  }

  Future<Document> _getOnce(
    Uri uri, {
    Map<String, String> headers = const {},
    int maxBytes = 2 * 1024 * 1024,
    CancellationToken? cancellation,
    RequestPriority priority = RequestPriority.interactive,
    bool gzip = false,
    void Function(int received)? onBytes,
    Duration? bodyIdleTimeout,
    void Function(bool active)? onActivity,
    void Function(Uri target)? validateTarget,
    Uri Function(Uri target)? mapRedirect,
    DocumentProbe? probe,
  }) async {
    try {
      final response = await http.open(
        uri,
        siteCookies: _siteCookies,
        method: probe == DocumentProbe.head ? 'HEAD' : 'GET',
        followRedirects: probe == null,
        policy: HeaderPolicy({uri: headers}),
        cancellation: cancellation,
        priority: priority,
        onActivity: onActivity,
        bodyIdleTimeout: bodyIdleTimeout,
        validateTarget: validateTarget,
        mapRedirect: mapRedirect,
        certificate: sourceCertificates ? SourceCertificate.current : null,
      );
      if (probe == DocumentProbe.head) {
        await response.body.take(0).drain<void>();
        return _document(response, const []);
      }
      if (probe == null && response.response.statusCode != 200) {
        await response.body.take(0).drain<void>();
        throw RemoteFailure(
          FailureKind.http,
          '服务返回错误 ${response.response.statusCode}',
          status: response.response.statusCode,
          retryAfter: _retryAfter(
            response.response.headers.value('retry-after'),
          ),
        );
      }
      return await _readDocument(response, maxBytes, gzip, onBytes: onBytes);
    } on RequestCancelled {
      throw const RemoteFailure(FailureKind.cancelled, '操作已取消');
    } on TimeoutException {
      throw const RemoteFailure(FailureKind.timeout, '请求超时，请稍后重试');
    } on SocketException {
      throw const RemoteFailure(FailureKind.network, '无法连接，请检查网络和来源地址');
    } on HttpException {
      throw const RemoteFailure(FailureKind.network, '来源连接中断或响应不完整');
    } on HandshakeException catch (error) {
      if (sourceCertificates && error is SourceCertificateFailure) rethrow;
      throw const RemoteFailure(FailureKind.network, '来源的安全连接验证失败');
    } on FormatException {
      throw const RemoteFailure(FailureKind.invalid, '来源数据格式不正确');
    }
  }

  Future<Document> _readDocument(
    HttpPayload response,
    int maxBytes,
    bool gzipFile, {
    void Function(int received)? onBytes,
  }) async {
    final encodings =
        (response.response.headers.value('content-encoding') ?? '')
            .toLowerCase()
            .split(',')
            .map((value) => value.trim())
            .where((value) => value.isNotEmpty && value != 'identity')
            .toList();
    if (encodings.any(
      (value) => !{'gzip', 'x-gzip', 'deflate'}.contains(value),
    )) {
      await response.body.take(0).drain<void>();
      throw const RemoteFailure(FailureKind.unsupported, '来源使用未支持的压缩编码');
    }
    if (encodings.isEmpty && gzipFile) encodings.add('gzip');
    var body = response.body;
    for (final encoding in encodings.reversed) {
      body = encoding == 'deflate'
          ? ZLibCodec().decoder.bind(body)
          : GZipCodec().decoder.bind(body);
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in body) {
      if (bytes.length + chunk.length > maxBytes) {
        throw const RemoteFailure(FailureKind.invalid, '文件超过大小限制');
      }
      bytes.add(chunk);
      onBytes?.call(bytes.length);
    }
    return _document(response, bytes.takeBytes());
  }

  Document _document(HttpPayload response, List<int> bytes) {
    final raw = response.response;
    return Document(
      response.uri,
      bytes,
      contentType: raw.headers.value('content-type'),
      contentLength: int.tryParse(
        raw.headers['content-length']?.singleOrNull ?? '',
      ),
      statusCode: raw.statusCode,
      retryAfter: raw.statusCode == 429
          ? _retryAfter(raw.headers.value('retry-after'))
          : null,
      location: raw.statusCode >= 300 && raw.statusCode < 400
          ? raw.headers['location']?.singleOrNull
          : null,
    );
  }
}

Duration? _retryAfter(String? value) {
  if (value == null) return null;
  final seconds = int.tryParse(value);
  if (seconds != null) return Duration(seconds: seconds.clamp(0, 86400));
  try {
    final wait = HttpDate.parse(value).difference(DateTime.now());
    return wait.isNegative ? Duration.zero : wait;
  } catch (_) {
    return null;
  }
}
