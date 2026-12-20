import 'dart:async';
import 'dart:io';
import 'gbk_search_path.dart';
import 'lan_access_policy.dart';
import 'source_certificate.dart';

/// Block non-HTTP resources and private targets unless a LAN origin is granted.
/// The blanket private-network bypass is only for explicit test fixtures.
final class NetworkTargetPolicy {
  const NetworkTargetPolicy({
    this.allowPrivateNetworks = false,
    this.allowLanOrigin,
    this.allowLegacyQueryEncoding = false,
  });
  final bool allowPrivateNetworks;
  final bool Function(Uri)? allowLanOrigin;
  final bool allowLegacyQueryEncoding;

  static void validateUri(Uri uri, {bool legacyQueryEncoding = false}) {
    final checked = GbkSearchPath.forValidation(uri);
    final decoded = Uri.decodeFull(
      (legacyQueryEncoding ? checked.replace(query: '') : checked).toString(),
    );
    if (!{'http', 'https'}.contains(uri.scheme) ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.port < 1 ||
        uri.port > 65535 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(decoded) ||
        (legacyQueryEncoding &&
            RegExp(
              r'%(?:[01][0-9a-f]|7f)',
              caseSensitive: false,
            ).hasMatch(uri.query))) {
      throw const FormatException('仅允许不含凭据的 HTTP(S) 媒体地址');
    }
  }

  void validateAddress(InternetAddress address, {Uri? uri}) {
    final approved =
        uri != null &&
        isLanAddress(address) &&
        InternetAddress.tryParse(uri.host)?.address == address.address &&
        allowLanOrigin?.call(uri) == true;
    if (!allowPrivateNetworks && !approved && isPrivate(address)) {
      throw const FormatException('已拦截来源对本机或私有网络的访问');
    }
  }

  void validateAccess(
    Uri uri, {
    required bool originalOrigin,
    bool legacyQueryEncoding = false,
  }) {
    validateUri(
      uri,
      legacyQueryEncoding: allowLegacyQueryEncoding || legacyQueryEncoding,
    );
    if (allowPrivateNetworks) return;
    final address = InternetAddress.tryParse(uri.host);
    if (address == null || !isPrivate(address)) return;
    if (!originalOrigin) {
      throw const FormatException('渠道重定向或跨站资源不能获得局域网权限');
    }
    validateAddress(address, uri: uri);
  }

  static bool isPrivate(InternetAddress address) {
    final bytes = address.rawAddress;
    if (bytes.length == 4) {
      return bytes[0] == 0 ||
          bytes[0] == 10 ||
          bytes[0] == 127 ||
          (bytes[0] == 100 && bytes[1] >= 64 && bytes[1] <= 127) ||
          (bytes[0] == 169 && bytes[1] == 254) ||
          (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
          (bytes[0] == 192 &&
              (bytes[1] == 168 ||
                  (bytes[1] == 0 && (bytes[2] == 0 || bytes[2] == 2)))) ||
          (bytes[0] == 198 && (bytes[1] == 18 || bytes[1] == 19)) ||
          bytes[0] >= 224;
    }
    if (bytes.take(10).every((v) => v == 0) &&
        bytes[10] == 255 &&
        bytes[11] == 255) {
      return isPrivate(InternetAddress.fromRawAddress(bytes.sublist(12)));
    }
    // Permit only global unicast; excludes loopback, link-local, ULA, multicast
    // and IPv4-compatible/tunnel addresses that could conceal local targets.
    return bytes[0] & 0xe0 != 0x20 ||
        (bytes[0] == 0x20 && bytes[1] == 0x02) ||
        (bytes[0] == 0x20 &&
            bytes[1] == 0x01 &&
            bytes[2] == 0 &&
            bytes[3] == 0);
  }

  static final _systemOrderOrigin = Object();

  /// Scope resolver order to the requested HTTPS origin. Forcing IPv4 first
  /// can stall a dual-stack site after TCP connects but before TLS completes.
  static Future<T> withSystemAddressOrder<T>(
    Uri uri,
    Future<T> Function() send,
  ) {
    if (uri.scheme != 'https') return send();
    return runZoned(send, zoneValues: {_systemOrderOrigin: uri.origin});
  }

  List<InternetAddress> validatedCandidates(
    Uri uri,
    List<InternetAddress> addresses, {
    SourceCertificate? certificate,
  }) {
    if (addresses.isEmpty) {
      throw const SocketException('DNS returned no address');
    }
    for (final address in addresses) {
      validateAddress(address, uri: uri);
      if (certificate != null && isPrivate(address)) {
        throw const FormatException('证书例外仅可用于公网来源');
      }
    }
    // Validate the entire answer before truncating or selecting a family.
    if (uri.scheme == 'https' &&
        Zone.current[_systemOrderOrigin] == uri.origin) {
      return addresses.take(4).toList(growable: false);
    }
    return [
      ...addresses.where((a) => a.type == InternetAddressType.IPv4),
      ...addresses.where((a) => a.type != InternetAddressType.IPv4),
    ].take(4).toList(growable: false);
  }

  Future<ConnectionTask<Socket>> connect(
    Uri uri,
    String? proxyHost,
    int? proxyPort, {
    SourceCertificate? certificate,
    Duration timeout = const Duration(seconds: 15),
    bool legacyQueryEncoding = false,
  }) async {
    validateUri(
      uri,
      legacyQueryEncoding: allowLegacyQueryEncoding || legacyQueryEncoding,
    );
    if (proxyHost != null) throw const FormatException('不支持未校验的代理目标');
    final addresses = await InternetAddress.lookup(
      uri.host,
    ).timeout(const Duration(seconds: 5));
    final ordered = validatedCandidates(
      uri,
      addresses,
      certificate: certificate,
    );
    final attempt = _VerifiedConnection(uri, ordered, timeout);
    final socket = attempt.open().then<Socket>(
      (socket) => uri.scheme == 'https'
          ? secureSocket(socket, uri, certificate)
          : socket,
    );
    socket.ignore();
    return ConnectionTask.fromSocket(
      socket,
      Zone.current.bindCallback(attempt.cancel),
    );
  }

  Future<Socket> secureSocket(
    Socket socket,
    Uri uri,
    SourceCertificate? certificate,
  ) async {
    // Keep SNI and certificate verification bound to the original hostname.
    SourceCertificateFailure? rejected;
    try {
      return await SecureSocket.secure(
        socket,
        host: uri.host,
        onBadCertificate: (leaf) {
          final failure = SourceCertificateFailure(uri, leaf);
          if (certificate?.accepts(uri, failure) == true) return true;
          rejected = failure;
          return false;
        },
      );
    } on HandshakeException {
      socket.destroy();
      if (rejected != null) throw rejected!;
      rethrow;
    }
  }
}

final class _VerifiedConnection {
  _VerifiedConnection(this.uri, this.addresses, this.timeout);
  final Uri uri;
  final List<InternetAddress> addresses;
  final Duration timeout;
  ConnectionTask<Socket>? _pending;
  Socket? _connected;
  bool _cancelled = false;

  Future<Socket> open() async {
    final watch = Stopwatch()..start();
    SocketException? lastError;
    for (var i = 0; i < addresses.length; i++) {
      final remaining = timeout - watch.elapsed;
      if (_cancelled || remaining <= Duration.zero) break;
      const fallbackDelay = Duration(seconds: 3);
      final limit = i == addresses.length - 1 || remaining < fallbackDelay
          ? remaining
          : fallbackDelay;
      try {
        return await _dial(addresses[i], limit);
      } on SocketException catch (error) {
        lastError = error;
      }
    }
    throw lastError ?? const SocketException('Connection no longer available');
  }

  Future<Socket> _dial(InternetAddress address, Duration limit) async {
    final task = _pending = await Socket.startConnect(address, uri.port);
    task.socket.ignore();
    if (_cancelled) task.cancel();
    try {
      final socket = await task.socket.timeout(
        limit,
        onTimeout: () {
          task.cancel();
          throw const SocketException('Connection attempt timed out');
        },
      );
      if (_cancelled) {
        socket.destroy();
        throw const SocketException('Connection cancelled');
      }
      return _connected = socket;
    } finally {
      _pending = null;
    }
  }

  void cancel() {
    _cancelled = true;
    _pending?.cancel();
    _connected?.destroy();
  }
}
