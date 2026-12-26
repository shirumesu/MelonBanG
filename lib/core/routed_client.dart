import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'proxy.dart';
import 'proxy_bridge.dart';

/// A request that can be aborted. [repeatable] when it only asks, whatever
/// its method: sending it twice does no harm.
class RoutedRequest extends http.Request with http.Abortable {
  RoutedRequest(
    super.method,
    super.url, {
    required this.abortTrigger,
    this.repeatable = false,
  });
  @override
  final Future<void>? abortTrigger;
  final bool repeatable;
}

/// An HTTP client that reaches each site whichever way works for it: direct,
/// or through the proxy the proxy setting names. The way that last worked
/// goes first; the other starts as soon as it fails or stays silent for a
/// moment, and the first usable answer wins ([_Race]). What was learned is
/// kept in [NetworkRoutes].
///
/// A write is sent once: only when it never left is it sent the other way,
/// and a site not reached yet is asked something harmless first.
class RoutedClient extends http.BaseClient {
  RoutedClient({
    Duration idleTimeout = const Duration(seconds: 15),
    this.race = true,
  }) : _proxy = NetworkProxy.installed {
    HttpClient open(String Function(Uri) route) {
      final sockets = HttpClient()
        ..idleTimeout = idleTimeout
        ..connectionTimeout = connectTimeout
        ..findProxy = route;
      _sockets.add(sockets);
      return sockets;
    }

    _direct = IOClient(open((_) => 'DIRECT'));
    // Asked only once a request is sent through the proxy; the setting can
    // drop it in between, and then the request goes direct.
    _proxied = IOClient(
      open((uri) => _proxy?.configuredFor(uri)?.directive ?? 'DIRECT'),
    );
  }

  /// How long a connection may take to open.
  static const connectTimeout = Duration(seconds: 5);

  /// How long a way may stay silent before the other is tried beside it: a
  /// site that has answered it since the app started is only slow, any other
  /// may be blocked.
  static const _patience = Duration(milliseconds: 1500);
  static const _firstPatience = Duration(milliseconds: 400);

  /// Whether both ways may run side by side; off where a second connection
  /// counts against a limit per link, and then only a failure tries the
  /// other way.
  final bool race;

  final NetworkProxy? _proxy;
  final _sockets = <HttpClient>[];
  late final IOClient _direct;
  late final IOClient _proxied;
  final _failingOver = <String, Completer<void>>{};

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (!_reads(request)) {
      var aborted = false;
      if (request case http.Abortable(:final abortTrigger?)) {
        unawaited(abortTrigger.whenComplete(() => aborted = true));
      }
      await findWay(request.url.resolve('/'));
      if (aborted) throw http.RequestAbortedException(request.url);
    }
    return await _send(request);
  }

  Future<http.StreamedResponse> _send(
    http.BaseRequest request, {
    bool anyAnswer = false,
  }) async {
    final proxy = _proxy;
    if (proxy == null || proxy.configuredFor(request.url) == null) {
      return await _named(request.url, _direct.send(request));
    }
    final host = request.url.host;
    // A failover in progress settles which way the site goes.
    if (_failingOver[host] case final settling?) await settling.future;
    final routes = proxy.routes;
    final proxied = routes.prefersProxy(host);
    final spare = _copy(request);
    if (spare == null) return await _sendBy(proxied: proxied, request);
    return await _Race(
      client: this,
      routes: routes,
      host: host,
      first: _Way(proxied: proxied, request),
      second: _Way(proxied: !proxied, spare),
      patience: !race || !_reads(request)
          ? null
          : routes.answeredBy(host) == null
          ? _firstPatience
          : _patience,
      repeatable: _reads(request),
      anyAnswer: anyAnswer,
    ).run();
  }

  /// The proxy to reach [uri]'s site through, null for a direct connection,
  /// found out now unless it is known: for what cannot try both ways itself,
  /// such as a write or the player.
  Future<ProxyServer?> findWay(
    Uri uri, {
    Map<String, String> headers = const {},
  }) async {
    final proxy = _proxy;
    if (proxy == null || proxy.configuredFor(uri) == null) return null;
    if (proxy.routes.answeredBy(uri.host) != null) return proxy.serverFor(uri);
    final timedOut = Completer<void>();
    final request = http.AbortableRequest(
      'GET',
      uri,
      abortTrigger: timedOut.future,
    )..headers.addAll({...headers, HttpHeaders.rangeHeader: 'bytes=0-0'});
    try {
      _discard(
        await _send(request, anyAnswer: true).timeout(
          connectTimeout,
          onTimeout: () {
            timedOut.complete();
            throw const SocketException(_connectTimedOut);
          },
        ),
      );
    } on Exception catch (_) {
      // What it was asked for goes next, and says why it fails.
    }
    return proxy.serverFor(uri);
  }

  Future<http.StreamedResponse> _sendBy(
    http.BaseRequest request, {
    required bool proxied,
  }) => _named(
    request.url,
    proxied ? _sendProxied(request) : _direct.send(request),
  );

  /// Through the proxy, or through another one found here when the one that
  /// is set does not answer.
  Future<http.StreamedResponse> _sendProxied(http.BaseRequest request) async {
    final proxy = _proxy!;
    final spare = _copy(request);
    final asked = '${proxy.configuredFor(request.url)}';
    bool replaced() => switch (proxy.configuredFor(request.url)) {
      final server? => '$server' != asked,
      null => false,
    };
    try {
      return await _proxied.send(request);
    } on http.ClientException catch (error, stack) {
      if (spare == null || !_proxyDown(error)) rethrow;
      if (!replaced()) {
        try {
          await proxy.refresh();
        } on Exception catch (_) {
          // The settings page says why it could not look.
          Error.throwWithStackTrace(error, stack);
        }
      }
      if (!replaced()) rethrow;
      return await _proxied.send(spare);
    }
  }

  /// [response], its failure naming the site: a failed TLS handshake does
  /// not say whose it was.
  static Future<T> _named<T>(Uri url, Future<T> response) async {
    try {
      return await response;
    } on HandshakeException catch (error, stack) {
      Error.throwWithStackTrace(_SiteHandshakeException(error, url), stack);
    }
  }

  /// Holds further requests to [host] while a failover finds the way it
  /// answers; null when one already does.
  Completer<void>? _holdHost(String host) =>
      _failingOver.containsKey(host) ? null : _failingOver[host] = Completer();

  void _releaseHost(String host, Completer<void>? hold) {
    if (hold == null) return;
    _failingOver.remove(host);
    hold.complete();
  }

  static bool _reads(http.BaseRequest request) =>
      request.method == 'GET' ||
      request.method == 'HEAD' ||
      request is RoutedRequest && request.repeatable;

  /// Statuses that indicate the current route is blocked or its gateway failed.
  static bool _blocked(int status) =>
      status == 403 || status == 451 || _gatewayDown(status);

  static bool _gatewayDown(int status) =>
      status == 502 || status == 503 || status == 504;

  /// Whether [error] left the request unanswered: no connection, a refused
  /// tunnel or a reset before the response began. A cancelled request is
  /// not.
  static bool _unreachable(Object error) => switch (error) {
    http.RequestAbortedException() => false,
    http.ClientException() || SocketException() || TlsException() => true,
    HttpException() => true,
    _ => false,
  };

  /// Whether [error] is that of a connection that never opened, so that the
  /// request was not sent.
  static bool neverSent(Object error) => switch (error) {
    HandshakeException() => true,
    SocketException(:final message, :final osError) =>
      _noConnection.contains(osError?.errorCode) ||
          message.startsWith(_connectTimedOut) ||
          message.startsWith('Failed host lookup'),
    http.ClientException(:final message) => message.startsWith(
      'Proxy failed to',
    ),
    _ => false,
  };

  /// Whether [error], from a request through the proxy, is the proxy itself
  /// not answering (its app closed while the system still points at it): the
  /// socket opens to the proxy alone, so a refused or timed-out connection is
  /// its, while a reset or refused tunnel is it failing to reach the site.
  static bool _proxyDown(Object error) => switch (error) {
    SocketException(:final message, :final osError) =>
      _noConnection.contains(osError?.errorCode) ||
          message.startsWith(_connectTimedOut),
    http.ClientException(:final message) => message.contains(
      ProxyBridge.notAnswering,
    ),
    _ => false,
  };

  static const _connectTimedOut = 'HTTP connection timed out';

  /// Errors of a connection that never opened, by system.
  static const _noConnection = {
    // Windows: refused (1225 for this machine's ports), timed out, network
    // and host unreachable.
    1225, 10061, 10060, 10051, 10065,
    // Linux: refused, timed out, network and host unreachable.
    111, 110, 101, 113,
    // macOS: refused, timed out, network and host unreachable.
    61, 60, 51, 65,
  };

  /// [request] as a second one to send, when its body is known.
  static http.Request? _copy(http.BaseRequest request) {
    if (request is! http.Request) return null;
    final abortTrigger = switch (request) {
      http.Abortable(:final abortTrigger) => abortTrigger,
      _ => null,
    };
    final copy =
        http.AbortableRequest(
            request.method,
            request.url,
            abortTrigger: abortTrigger,
          )
          ..headers.addAll(request.headers)
          ..followRedirects = request.followRedirects
          ..maxRedirects = request.maxRedirects
          ..persistentConnection = request.persistentConnection;
    if (request.bodyBytes.isNotEmpty) copy.bodyBytes = request.bodyBytes;
    return copy;
  }

  /// Closes a response nobody reads without downloading its body.
  static void _discard(http.StreamedResponse? response) {
    if (response != null) unawaited(response.stream.listen(null).cancel());
  }

  /// Takes no more requests and closes as those under way end: the way that
  /// lost a race still finds out whether it works.
  void retire() {
    for (final sockets in _sockets) {
      sockets.close();
    }
  }

  @override
  void close() {
    _direct.close();
    _proxied.close();
  }
}

/// A failed TLS handshake with the site at [uri].
class _SiteHandshakeException extends http.ClientException
    implements HandshakeException {
  _SiteHandshakeException(this.cause, Uri uri) : super(cause.message, uri);
  final HandshakeException cause;

  @override
  String get type => cause.type;
  @override
  OSError? get osError => cause.osError;
}

/// One of the two ways a request can go.
class _Way {
  _Way(this.request, {required this.proxied});
  final http.BaseRequest request;
  final bool proxied;
  bool started = false;

  /// Whether it ended without a usable answer, and what it ended with.
  bool failed = false;
  http.StreamedResponse? blocked;
  (Object, StackTrace)? error;

  /// It failed because the proxy itself is not there, which says nothing
  /// about the site.
  bool proxyDown = false;
}

/// Sends a request by [first] and, once that fails, answers with a blocked
/// status or stays silent past [patience], by [second] too; the first usable
/// answer wins. A site is learned as needing one way only once the other has
/// failed, even if that comes after the answer: a slow way is not a blocked
/// one.
class _Race {
  _Race({
    required this.client,
    required this.routes,
    required this.host,
    required this.first,
    required this.second,
    required this.patience,
    required this.repeatable,
    required this.anyAnswer,
  });

  final RoutedClient client;
  final NetworkRoutes routes;
  final String host;
  final _Way first;
  final _Way second;

  /// Null to start [second] only once [first] has failed.
  final Duration? patience;

  /// Whether the request may arrive twice.
  final bool repeatable;

  /// Whether a refusal from the site is an answer as well.
  final bool anyAnswer;

  final _winner = Completer<http.StreamedResponse>();
  final _sinceWon = Stopwatch();
  Completer<void>? _hold;
  Timer? _timer;

  Future<http.StreamedResponse> run() {
    _start(first);
    if (patience case final patience?) {
      _timer = Timer(patience, () => _start(second));
    }
    return _winner.future;
  }

  void _start(_Way way) {
    if (way.started || _winner.isCompleted) return;
    way.started = true;
    unawaited(
      client
          ._sendBy(way.request, proxied: way.proxied)
          .then(
            (response) => _answered(way, response),
            onError: (Object error, StackTrace stack) =>
                _failed(way, error, stack),
          ),
    );
  }

  _Way _other(_Way way) => identical(way, first) ? second : first;

  bool _usable(_Way way, int status) {
    // A write that was answered is done, whatever the answer.
    if (!repeatable) return true;
    if (anyAnswer) return !RoutedClient._gatewayDown(status);
    if (RoutedClient._blocked(status)) return false;
    // The second way has to do better than fail in turn.
    return identical(way, first) || status < 500;
  }

  void _answered(_Way way, http.StreamedResponse response) {
    final status = response.statusCode;
    if (_usable(way, status)) {
      final needed = _other(way).failed && !_other(way).proxyDown;
      // A site that answers directly does not need the proxy.
      if (needed || !way.proxied && !RoutedClient._blocked(status)) {
        routes.learn(host, proxied: way.proxied);
      }
      // Direct is preferred, unless it kept the user waiting too long.
      if (!_winner.isCompleted ||
          !way.proxied && _sinceWon.elapsed < RoutedClient._patience) {
        routes.answered(host, proxied: way.proxied);
      }
      if (_winner.isCompleted) return RoutedClient._discard(response);
      _winner.complete(response);
      _sinceWon.start();
      for (final other in [first, second]) {
        RoutedClient._discard(other.blocked);
      }
      return _settle();
    }
    way.failed = true;
    if (_winner.isCompleted) {
      RoutedClient._discard(response);
    } else {
      way.blocked = response;
    }
    _next(way);
  }

  void _failed(_Way way, Object error, StackTrace stack) {
    final again = repeatable
        ? RoutedClient._unreachable(error)
        : RoutedClient.neverSent(error);
    if (!again) {
      if (!_winner.isCompleted) _fail(error, stack);
      return;
    }
    way
      ..failed = true
      ..error = (error, stack)
      ..proxyDown = way.proxied && RoutedClient._proxyDown(error);
    _next(way);
  }

  /// [way] has failed. Further requests to the site wait for which way it
  /// answers; while a way is only slow, nothing is held up.
  void _next(_Way way) {
    final other = _other(way);
    if (_winner.isCompleted) {
      // The other one answered: now it is known to be the one that works.
      if (!way.proxyDown) routes.learn(host, proxied: other.proxied);
      return;
    }
    routes.failed(host, proxied: way.proxied);
    if (!other.failed) {
      _hold ??= client._holdHost(host);
      return _start(other);
    }
    // Neither way works: the site's own refusal says more than a failed
    // connection, and that more than a proxy that is not there.
    for (final held in [first, second]) {
      if (held.blocked case final response?) {
        RoutedClient._discard(_other(held).blocked);
        _winner.complete(response);
        return _settle();
      }
    }
    final (error, stack) = (first.proxyDown ? second : first).error!;
    _fail(error, stack);
  }

  void _fail(Object error, StackTrace stack) {
    for (final way in [first, second]) {
      RoutedClient._discard(way.blocked);
    }
    _winner.completeError(error, stack);
    _settle();
  }

  void _settle() {
    _timer?.cancel();
    client._releaseHost(host, _hold);
    _hold = null;
  }
}
