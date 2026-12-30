import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'app_log.dart';
import 'proxy.dart';

/// Local loopback HTTP proxy that forwards requests to an upstream HTTPS or
/// SOCKS5 proxy, so both Dart's [HttpClient] and mpv (which only speak plain
/// HTTP proxies) work transparently with HTTPS and SOCKS5 proxies.
class ProxyBridge {
  ProxyBridge(this._upstream);
  final ProxyServer? Function() _upstream;

  ServerSocket? _server;
  Future<int>? _starting;
  final _sockets = <Socket>{};

  int? get port => _server?.port;

  /// What a request is told when the upstream proxy is not there, rather
  /// than failing to reach the site.
  static const notAnswering = 'Proxy Not Answering';

  Future<int> ensureStarted() {
    if (_server case final server?) return Future.value(server.port);
    return _starting ??= _start().whenComplete(() => _starting = null);
  }

  Future<int> _start() async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    server.listen((client) => unawaited(_handle(client)));
    return server.port;
  }

  Future<void> close() async {
    final server = _server;
    _server = null;
    await server?.close();
    for (final socket in _sockets.toList()) {
      socket.destroy();
    }
    _sockets.clear();
  }

  /// Relays each chunk as it arrives instead of holding small writes back.
  static void _tuneSocket(Socket socket) =>
      socket.setOption(SocketOption.tcpNoDelay, true);

  Future<void> _handle(Socket client) async {
    _sockets.add(client);
    Socket? remote;
    try {
      _tuneSocket(client);
      final reader = _SocketReader(client);
      final headBytes = await reader
          .readUntil(_headerEnd, maxBytes: 64 * 1024)
          .timeout(_connectTimeout);
      if (headBytes == null) {
        client.destroy();
        return;
      }
      final head = latin1.decode(headBytes);
      final lines = head.split('\r\n');
      final parts = lines.first.split(' ');
      if (parts.length < 3) {
        await _replyError(client, 400, 'Bad Request');
        return;
      }
      final method = parts[0].toUpperCase();
      final target = parts[1];
      final version = parts[2];
      final upstream = _upstream();
      if (upstream == null) {
        await _replyError(client, 502, 'No Upstream Proxy');
        return;
      }

      final route = method == 'CONNECT'
          ? await _openTunnel(client, upstream, target)
          : await _openRequest(client, upstream, lines, (
              method: method,
              target: target,
              version: version,
            ));
      if (route == null) return;
      final (opened, remoteReader) = route;
      remote = opened;
      _sockets.add(opened);
      _tuneSocket(opened);
      await _pipe(client, reader, opened, remoteReader);
    } on Object catch (error) {
      appLog.ignored('经由代理建立连接', error);
      try {
        await _replyError(
          client,
          502,
          error is _UpstreamDown ? notAnswering : 'Bad Gateway',
        );
      } on Object catch (_) {
        // Client connection may already be closed.
      }
      client.destroy();
      remote?.destroy();
    } finally {
      _sockets.remove(client);
      if (remote != null) _sockets.remove(remote);
    }
  }

  /// Opens a tunnel to the CONNECT [target] and tells the client so.
  Future<(Socket, _SocketReader)?> _openTunnel(
    Socket client,
    ProxyServer upstream,
    String target,
  ) async {
    final (host, port) = _splitHostPort(target, 443);
    if (host.isEmpty || port <= 0) {
      await _replyError(client, 400, 'Bad Request');
      return null;
    }
    final route = await _dialTunnel(upstream, host, port);
    client.add(ascii.encode('HTTP/1.1 200 Connection Established\r\n\r\n'));
    return route;
  }

  /// Forwards a plain HTTP request: as written to an HTTPS proxy, or to the
  /// site itself through SOCKS5 with its absolute target made origin-form.
  Future<(Socket, _SocketReader)?> _openRequest(
    Socket client,
    ProxyServer upstream,
    List<String> lines,
    ({String method, String target, String version}) head,
  ) async {
    if (upstream.scheme == ProxyScheme.https) {
      return await _dialHttpsRequest(upstream, lines);
    }
    final origin = _origin(head.target, lines);
    if (origin == null) {
      await _replyError(client, 400, 'Bad Request');
      return null;
    }
    final route = await _dialSocks5(upstream, origin.host, origin.port);
    route.$1.add(
      latin1.encode(
        _originRequest(
          lines,
          '${head.method} ${origin.path} ${head.version}',
          origin,
        ),
      ),
    );
    return route;
  }

  static const _connectTimeout = Duration(seconds: 10);
  static const _headerEnd = [13, 10, 13, 10]; // \r\n\r\n
  static final _http200 = RegExp(r'^HTTP/1\.[01] 200\b');

  static Future<void> _replyError(
    Socket client,
    int code,
    String reason,
  ) async {
    client.add(
      ascii.encode(
        'HTTP/1.1 $code $reason\r\nContent-Length: 0\r\nConnection: close\r\n\r\n',
      ),
    );
    await client.flush();
    client.destroy();
  }

  static Future<(Socket, _SocketReader)> _dialTunnel(
    ProxyServer upstream,
    String host,
    int port,
  ) => upstream.scheme == ProxyScheme.socks5
      ? _dialSocks5(upstream, host, port)
      : _dialHttpsConnect(upstream, host, port);

  /// Where an absolute-form [target] points, else the Host header; null when
  /// neither says.
  static _Origin? _origin(String target, List<String> lines) {
    final uri = Uri.tryParse(target);
    if (uri != null && uri.host.isNotEmpty) {
      final path = uri.path.isEmpty ? '/' : uri.path;
      return (
        host: uri.host,
        port: uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80),
        path: uri.hasQuery ? '$path?${uri.query}' : path,
      );
    }
    final hostHeader = _headerValue(lines, 'host');
    if (hostHeader == null) return null;
    final (host, port) = _splitHostPort(hostHeader, 80);
    return (
      host: host,
      port: port,
      path: target.startsWith('/') ? target : '/$target',
    );
  }

  /// The request head with [requestLine] in origin-form, without the proxy's
  /// own headers, and a Host header for [origin] when it had none.
  static String _originRequest(
    List<String> lines,
    String requestLine,
    _Origin origin,
  ) {
    final buffer = StringBuffer('$requestLine\r\n');
    var hasHost = false;
    for (var i = 1; i < lines.length; i++) {
      final line = lines[i];
      if (line.isEmpty) continue;
      final lower = line.toLowerCase();
      if (lower.startsWith('proxy-connection:') ||
          lower.startsWith('proxy-authorization:')) {
        continue;
      }
      if (lower.startsWith('host:')) hasHost = true;
      buffer.write('$line\r\n');
    }
    if (!hasHost) {
      final (:host, :port, path: _) = origin;
      final hostValue = host.contains(':') ? '[$host]' : host;
      buffer.write('Host: ${port == 80 ? hostValue : '$hostValue:$port'}\r\n');
    }
    buffer.write('\r\n');
    return buffer.toString();
  }

  static Future<Socket> _dial(ProxyServer upstream) async {
    final ProxyServer(:host, :port, :scheme) = upstream;
    try {
      return scheme == ProxyScheme.https
          ? await SecureSocket.connect(host, port, timeout: _connectTimeout)
          : await Socket.connect(host, port, timeout: _connectTimeout);
    } on SocketException catch (error, stack) {
      Error.throwWithStackTrace(_UpstreamDown(error), stack);
    }
  }

  static Future<(Socket, _SocketReader)> _dialHttpsConnect(
    ProxyServer upstream,
    String host,
    int port,
  ) async {
    final socket = await _dial(upstream);
    try {
      final authority = '${host.contains(':') ? '[$host]' : host}:$port';
      final request = StringBuffer(
        'CONNECT $authority HTTP/1.1\r\nHost: $authority\r\n',
      );
      if (_basicAuth(upstream) case final auth?) {
        request.write('Proxy-Authorization: $auth\r\n');
      }
      request.write('\r\n');
      socket.add(latin1.encode(request.toString()));
      final reader = _SocketReader(socket);
      final reply = await reader
          .readUntil(_headerEnd, maxBytes: 16 * 1024)
          .timeout(_connectTimeout);
      if (reply == null) throw const SocketException('Proxy closed connection');
      final statusLine = latin1.decode(reply).split('\r\n').first;
      if (!_http200.hasMatch(statusLine)) {
        throw SocketException('HTTPS proxy refused tunnel: $statusLine');
      }
      return (socket, reader);
    } catch (_) {
      socket.destroy();
      rethrow;
    }
  }

  static Future<(Socket, _SocketReader)> _dialHttpsRequest(
    ProxyServer upstream,
    List<String> lines,
  ) async {
    final socket = await _dial(upstream);
    try {
      socket.add(latin1.encode(_injectProxyAuth(lines, upstream)));
      return (socket, _SocketReader(socket));
    } catch (_) {
      socket.destroy();
      rethrow;
    }
  }

  static Future<(Socket, _SocketReader)> _dialSocks5(
    ProxyServer upstream,
    String host,
    int port,
  ) async {
    final socket = await _dial(upstream);
    try {
      final reader = _SocketReader(socket);
      await _socks5Greet(socket, reader, upstream);
      socket.add(_socks5Connect(host, port));

      final reply = await reader.readExact(4).timeout(_connectTimeout);
      if (reply[0] != 0x05 || reply[1] != 0x00) {
        throw SocketException('SOCKS5 connect failed (code ${reply[1]})');
      }
      final addrLen = switch (reply[3]) {
        0x01 => 4,
        0x04 => 16,
        0x03 => (await reader.readExact(1).timeout(_connectTimeout))[0],
        final atyp => throw SocketException('Invalid SOCKS5 ATYP: $atyp'),
      };
      await reader.readExact(addrLen + 2).timeout(_connectTimeout);
      return (socket, reader);
    } catch (_) {
      socket.destroy();
      rethrow;
    }
  }

  static Future<void> _socks5Greet(
    Socket socket,
    _SocketReader reader,
    ProxyServer upstream,
  ) async {
    final hasAuth = upstream.userInfo.isNotEmpty;
    socket.add(
      hasAuth ? const [0x05, 0x02, 0x00, 0x02] : const [0x05, 0x01, 0x00],
    );
    final greeting = await reader.readExact(2).timeout(_connectTimeout);
    if (greeting[0] != 0x05) {
      throw const SocketException('Invalid SOCKS5 proxy response');
    }
    final method = greeting[1];
    if (method == 0x02) {
      if (!hasAuth) {
        throw const SocketException('SOCKS5 proxy requires authentication');
      }
      final (user, pass) = upstream.decodedCredentials;
      final userBytes = utf8.encode(user);
      final passBytes = utf8.encode(pass);
      if (userBytes.length > 255 || passBytes.length > 255) {
        throw const SocketException('SOCKS5 credentials too long');
      }
      socket.add([
        0x01,
        userBytes.length,
        ...userBytes,
        passBytes.length,
        ...passBytes,
      ]);
      final authReply = await reader.readExact(2).timeout(_connectTimeout);
      if (authReply[1] != 0x00) {
        throw const SocketException('SOCKS5 authentication failed');
      }
    } else if (method != 0x00) {
      throw SocketException('Unsupported SOCKS5 auth method: $method');
    }
  }

  static Uint8List _socks5Connect(String host, int port) {
    final addr = InternetAddress.tryParse(host);
    final request = BytesBuilder(copy: false)
      ..add(const [0x05, 0x01, 0x00]); // VER=5, CMD=CONNECT, RSV=0
    if (addr != null && addr.type == InternetAddressType.IPv4) {
      request
        ..addByte(0x01)
        ..add(addr.rawAddress);
    } else if (addr != null && addr.type == InternetAddressType.IPv6) {
      request
        ..addByte(0x04)
        ..add(addr.rawAddress);
    } else {
      final hostBytes = utf8.encode(host);
      if (hostBytes.length > 255) {
        throw const SocketException('Hostname too long for SOCKS5');
      }
      request
        ..addByte(0x03)
        ..addByte(hostBytes.length)
        ..add(hostBytes);
    }
    request
      ..addByte((port >> 8) & 0xff)
      ..addByte(port & 0xff);
    return request.takeBytes();
  }

  static Future<void> _pipe(
    Socket client,
    _SocketReader clientReader,
    Socket remote,
    _SocketReader remoteReader,
  ) async {
    final clientLeft = clientReader.takeBuffered();
    if (clientLeft.isNotEmpty) remote.add(clientLeft);
    final remoteLeft = remoteReader.takeBuffered();
    if (remoteLeft.isNotEmpty) client.add(remoteLeft);
    Future<void> forward(Stream<Uint8List> source, Socket sink) async {
      try {
        await sink.addStream(source);
        await sink.close();
      } on Object catch (_) {
        client.destroy();
        remote.destroy();
      }
    }

    await Future.wait([
      forward(clientReader.stream, remote),
      forward(remoteReader.stream, client),
    ]);
    await clientReader.dispose();
    await remoteReader.dispose();
    client.destroy();
    remote.destroy();
  }

  static String? _basicAuth(ProxyServer upstream) {
    if (upstream.userInfo.isEmpty) return null;
    final (user, pass) = upstream.decodedCredentials;
    return 'Basic ${base64Encode(utf8.encode('$user:$pass'))}';
  }

  static String _injectProxyAuth(List<String> lines, ProxyServer upstream) {
    final auth = _basicAuth(upstream);
    final buffer = StringBuffer('${lines.first}\r\n');
    var hadAuth = false;
    for (var i = 1; i < lines.length; i++) {
      final line = lines[i];
      if (line.isEmpty) continue;
      if (line.toLowerCase().startsWith('proxy-authorization:')) {
        hadAuth = true;
      }
      buffer.write('$line\r\n');
    }
    if (auth != null && !hadAuth) {
      buffer.write('Proxy-Authorization: $auth\r\n');
    }
    buffer.write('\r\n');
    return buffer.toString();
  }

  static String? _headerValue(List<String> lines, String name) {
    final prefix = '${name.toLowerCase()}:';
    for (var i = 1; i < lines.length; i++) {
      if (lines[i].toLowerCase().startsWith(prefix)) {
        return lines[i].substring(prefix.length).trim();
      }
    }
    return null;
  }

  static (String, int) _splitHostPort(String value, int defaultPort) {
    final trimmed = value.trim();
    if (trimmed.startsWith('[')) {
      final close = trimmed.indexOf(']');
      if (close < 0) return ('', 0);
      final host = trimmed.substring(1, close);
      final rest = trimmed.substring(close + 1);
      if (rest.isEmpty) return (host, defaultPort);
      if (!rest.startsWith(':')) return ('', 0);
      return (host, int.tryParse(rest.substring(1)) ?? 0);
    }
    final colon = trimmed.lastIndexOf(':');
    if (colon < 0) return (trimmed, defaultPort);
    return (
      trimmed.substring(0, colon),
      int.tryParse(trimmed.substring(colon + 1)) ?? 0,
    );
  }
}

typedef _Origin = ({String host, int port, String path});

/// Incremental byte reader over a [Socket] that preserves unread bytes for
/// handoff into backpressure-aware raw stream piping.
class _SocketReader {
  _SocketReader(Socket socket) {
    _controller = StreamController<Uint8List>(
      onPause: () => _subscription.pause(),
      onResume: () => _subscription.resume(),
      onCancel: () => _subscription.cancel(),
    );
    _subscription = socket.listen(
      (chunk) {
        if (_piping) {
          _controller.add(chunk);
          return;
        }
        _buffer.add(chunk);
        _wake();
      },
      onError: (Object error, StackTrace stack) {
        _error = error;
        _stackTrace = stack;
        if (_piping) {
          _controller.addError(error, stack);
        } else {
          _wake();
        }
      },
      onDone: () {
        _done = true;
        if (_piping) {
          unawaited(_controller.close());
        } else {
          _wake();
        }
      },
    );
  }

  late final StreamSubscription<Uint8List> _subscription;
  late final StreamController<Uint8List> _controller;
  final _buffer = BytesBuilder(copy: false);
  Completer<void>? _waiter;
  Object? _error;
  StackTrace? _stackTrace;
  bool _done = false;
  bool _piping = false;

  void _wake() {
    final waiter = _waiter;
    _waiter = null;
    if (waiter != null && !waiter.isCompleted) waiter.complete();
  }

  Future<void> _waitForMore() {
    final waiter = _waiter ??= Completer<void>();
    return waiter.future;
  }

  Future<Uint8List?> readUntil(
    List<int> delimiter, {
    required int maxBytes,
  }) async {
    var scanned = 0;
    while (true) {
      if (_buffer.length >= delimiter.length) {
        final bytes = _buffer.toBytes();
        final start = scanned > delimiter.length - 1
            ? scanned - (delimiter.length - 1)
            : 0;
        final index = _indexOf(bytes, delimiter, start);
        if (index >= 0) {
          final end = index + delimiter.length;
          _buffer.clear();
          if (end < bytes.length) _buffer.add(bytes.sublist(end));
          return Uint8List.sublistView(bytes, 0, end);
        }
        scanned = bytes.length;
      }
      if (_buffer.length > maxBytes) {
        throw const SocketException('Proxy header too large');
      }
      if (_error != null) {
        Error.throwWithStackTrace(_error!, _stackTrace ?? StackTrace.current);
      }
      if (_done) return null;
      await _waitForMore();
    }
  }

  Future<Uint8List> readExact(int count) async {
    while (_buffer.length < count) {
      if (_error != null) {
        Error.throwWithStackTrace(_error!, _stackTrace ?? StackTrace.current);
      }
      if (_done) throw const SocketException('Unexpected EOF from proxy');
      await _waitForMore();
    }
    final bytes = _buffer.takeBytes();
    if (count < bytes.length) _buffer.add(bytes.sublist(count));
    return Uint8List.sublistView(bytes, 0, count);
  }

  static int _indexOf(Uint8List data, List<int> pattern, int from) {
    final limit = data.length - pattern.length;
    outer:
    for (var i = from; i <= limit; i++) {
      for (var j = 0; j < pattern.length; j++) {
        if (data[i + j] != pattern[j]) continue outer;
      }
      return i;
    }
    return -1;
  }

  Uint8List takeBuffered() {
    _piping = true;
    final rest = _buffer.takeBytes();
    if (_error != null) _controller.addError(_error!, _stackTrace);
    if (_done) unawaited(_controller.close());
    return rest;
  }

  Stream<Uint8List> get stream => _controller.stream;

  Future<void> dispose() => _subscription.cancel();
}

/// The upstream proxy did not take the connection.
class _UpstreamDown implements Exception {
  const _UpstreamDown(this.cause);
  final SocketException cause;
  @override
  String toString() => '$cause';
}
