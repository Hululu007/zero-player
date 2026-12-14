import 'dart:async';
import 'dart:io';

typedef ModelFixtureCall = ({
  Uri uri,
  Map<String, String> headers,
  List<int> bytes,
  bool followsRedirects,
});

typedef ModelFixtureResponse = ({
  int status,
  Map<String, String> headers,
  Stream<List<int>> body,
});

/// Exercises the application's request writer without creating any sockets.
final class ModelHttpFixture implements HttpClient {
  ModelHttpFixture(
    this.endpoint,
    this.respond, {
    this.connected,
    this.expectedMethod = 'POST',
  });

  final Uri endpoint;
  final ModelFixtureResponse Function(ModelFixtureCall) respond;
  final Future<void> Function()? connected;
  final String expectedMethod;
  final opened = <Uri>[];
  final sent = <ModelFixtureCall>[];
  int writtenBytes = 0;
  int aborted = 0;

  T run<T>(T Function() action) =>
      HttpOverrides.runZoned(action, createHttpClient: (_) => this);

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    opened.add(url);
    if (method != expectedMethod || url != endpoint || url.scheme != 'https') {
      throw const SocketException(
        'Only the synthetic HTTPS request is allowed',
      );
    }
    await connected?.call();
    return _ModelRequest(this);
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

final class _ModelRequest implements HttpClientRequest {
  _ModelRequest(this.fixture);
  final ModelHttpFixture fixture;
  final _body = <int>[];
  final _result = Completer<HttpClientResponse>();
  bool _aborted = false;

  @override
  final _FixtureHeaders headers = _FixtureHeaders({});

  @override
  bool followRedirects = true;

  @override
  void add(List<int> data) {
    fixture.writtenBytes += data.length;
    _body.addAll(data);
  }

  @override
  Future<HttpClientResponse> get done => _result.future;

  @override
  Future<HttpClientResponse> close() {
    if (!_aborted && !_result.isCompleted) {
      final call = (
        uri: fixture.endpoint,
        headers: Map<String, String>.unmodifiable(headers.values),
        bytes: List<int>.unmodifiable(_body),
        followsRedirects: followRedirects,
      );
      fixture.sent.add(call);
      _result.complete(_ModelResponse(fixture.respond(call)));
    }
    return done;
  }

  @override
  void abort([Object? error, StackTrace? stackTrace]) {
    if (_aborted) return;
    _aborted = true;
    fixture.aborted++;
    if (!_result.isCompleted) {
      _result.completeError(
        error ?? const SocketException('Aborted'),
        stackTrace,
      );
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

final class _ModelResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _ModelResponse(this.response) : headers = _FixtureHeaders(response.headers);

  final ModelFixtureResponse response;

  @override
  final HttpHeaders headers;

  @override
  int get statusCode => response.status;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => response.body.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

final class _FixtureHeaders implements HttpHeaders {
  _FixtureHeaders(Map<String, String> values) : values = {...values};

  final Map<String, String> values;

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name.toLowerCase()] = value.toString();
  }

  @override
  String? value(String name) => values[name.toLowerCase()];

  @override
  void forEach(void Function(String, List<String>) action) {
    values.forEach((name, value) => action(name, [value]));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
