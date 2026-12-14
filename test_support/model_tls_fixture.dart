import 'dart:io';

import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/core/network/source_certificate.dart';

import 'model_tls_fixture_material.dart';

/// A real TLS listener that can only receive the fixture's synthetic request.
final class ModelTlsFixture {
  ModelTlsFixture._(this._server, this._endpoints, this._trust);

  final HttpServer _server;
  final Set<Uri> _endpoints;
  final SecurityContext _trust;
  final attempts = <Uri>[];
  final listenerErrors = <Object>[];

  static Future<ModelTlsFixture> bind(
    Uri endpoint,
    Future<void> Function(HttpRequest) handle, {
    bool trustFixture = true,
    Iterable<Uri> pageEndpoints = const [],
  }) async {
    final endpoints = {endpoint, ...pageEndpoints};
    for (final address in endpoints) {
      if (address.scheme != 'https' ||
          address.host != 'models.example' ||
          address.origin != endpoint.origin ||
          address.userInfo.isNotEmpty ||
          address.hasFragment) {
        throw ArgumentError.value(address, 'endpoint');
      }
    }
    final serverContext = SecurityContext()
      ..useCertificateChainBytes(modelFixtureCertificate.codeUnits)
      ..usePrivateKeyBytes(modelFixtureKey.codeUnits);
    final clientContext = SecurityContext(withTrustedRoots: false);
    if (trustFixture) {
      clientContext.setTrustedCertificatesBytes(
        modelFixtureAuthority.codeUnits,
      );
    }
    final server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      serverContext,
    );
    final fixture = ModelTlsFixture._(server, endpoints, clientContext);
    server.listen(handle, onError: fixture.listenerErrors.add);
    return fixture;
  }

  MediaHttpClient client() => MediaHttpClient(publicHttpsRoute: connect);

  Future<ConnectionTask<Socket>> connect(
    Uri target, [
    SourceCertificate? certificate,
  ]) async {
    attempts.add(target);
    if (!_endpoints.contains(target) || certificate != null) {
      throw const SocketException('Unapproved TLS fixture target');
    }
    final task = await Socket.startConnect(
      InternetAddress.loopbackIPv4,
      _server.port,
    );
    Socket? active;
    final connected = task.socket.then<Socket>((socket) async {
      active = socket;
      try {
        return active = await SecureSocket.secure(
          socket,
          host: target.host,
          context: _trust,
        );
      } catch (_) {
        socket.destroy();
        rethrow;
      }
    });
    connected.ignore();
    return ConnectionTask.fromSocket(connected, () {
      task.cancel();
      active?.destroy();
    });
  }

  Future<void> close() => _server.close(force: true);
}
