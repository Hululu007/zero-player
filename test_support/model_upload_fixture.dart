import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'model_tls_fixture.dart';

/// Keep the native HTTP writer and TLS handshake. Optionally hold the tail of
/// the first small POST so a fast loopback cannot finish it before revoke.
final class ModelUploadFixture extends HttpOverrides {
  ModelUploadFixture(this.tls, [this.tailBytes]);

  final ModelTlsFixture tls;
  final int Function()? tailBytes;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.findProxy = (_) => 'DIRECT';
    client.connectionFactory = (uri, proxy, port) async {
      final task = await tls.connect(uri);
      final hold = tailBytes;
      if (hold == null || tls.attempts.length != 1) return task;
      final gated = task.socket.then((s) => _PausedUpload(s, hold()));
      return ConnectionTask.fromSocket(gated, task.cancel);
    };
    return _RoutedClient(client);
  }
}

final class _RoutedClient implements HttpClient {
  _RoutedClient(this.client);

  final HttpClient client;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) =>
      client.openUrl(method, url);

  @override
  void close({bool force = false}) => client.close(force: force);

  // MediaHttpClient normally installs its own connection factory here.
  @override
  set connectionFactory(Object? value) {}

  @override
  set findProxy(Object? value) {}

  @override
  set autoUncompress(bool value) => client.autoUncompress = value;

  @override
  set maxConnectionsPerHost(int? value) => client.maxConnectionsPerHost = value;

  @override
  set connectionTimeout(Duration? value) => client.connectionTimeout = value;

  @override
  set idleTimeout(Duration value) => client.idleTimeout = value;

  @override
  set userAgent(String? value) => client.userAgent = value;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _PausedUpload extends Stream<Uint8List> implements SecureSocket {
  _PausedUpload(this.socket, this.tailBytes);
  final Socket socket;
  final int tailBytes;
  final _pending = BytesBuilder();
  final _released = Completer<void>();

  @override
  void add(List<int> data) => _pending.add(data);

  @override
  Future<void> addStream(Stream<List<int>> stream) => stream.forEach(add);

  @override
  Future<void> flush() async {
    final data = _pending.takeBytes();
    if (data.isNotEmpty) {
      final cut = data.length - tailBytes;
      socket.add(data.sublist(0, cut));
      await socket.flush();
      // Fail open only to this test's loopback peer. A missing abort then
      // produces a completed upload, which the reader test must reject.
      await _released.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () async {
          socket.add(data.sublist(cut));
          await socket.flush();
        },
      );
    }
  }

  @override
  void destroy() {
    socket.destroy();
    if (!_released.isCompleted) _released.complete();
  }

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => socket.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  InternetAddress get address => socket.address;

  @override
  InternetAddress get remoteAddress => socket.remoteAddress;

  @override
  int get remotePort => socket.remotePort;

  @override
  int get port => socket.port;

  @override
  bool setOption(SocketOption option, bool enabled) =>
      socket.setOption(option, enabled);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
