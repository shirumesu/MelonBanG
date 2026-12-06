import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'cancellation.dart';
import 'error_message.dart';
import 'json.dart';
import 'proxy.dart';

export 'cancellation.dart';

Future<dynamic> decodeJsonBytes(List<int> bytes) async {
  if (bytes.length < 256 * 1024) return jsonDecode(utf8.decode(bytes));
  final transfer = TransferableTypedData.fromList([
    if (bytes is Uint8List) bytes else Uint8List.fromList(bytes),
  ]);
  return await Isolate.run(
    () => jsonDecode(utf8.decode(transfer.materialize().asUint8List())),
  );
}

extension AbortableSend on http.Client {
  /// Sends a request that stops once [abort] completes, which it does on its
  /// own when no response arrives within [timeout]; the request then fails
  /// with [message].
  Future<http.StreamedResponse> sendAbortable(
    String method,
    Uri uri, {
    required Completer<void> abort,
    required Duration timeout,
    required String message,
    Map<String, String> headers = const {},
  }) {
    final request = http.AbortableRequest(
      method,
      uri,
      abortTrigger: abort.future,
    )..headers.addAll(headers);
    return send(request).timeout(
      timeout,
      onTimeout: () {
        if (!abort.isCompleted) abort.complete();
        throw TimeoutException(message, timeout);
      },
    );
  }
}

/// An HTTP client that reaches each site whichever way works for it: the
/// proxy setting's way, or direct for a site learned to need it. A GET or
/// HEAD that cannot connect is sent once the other way, and a success is
/// remembered ([NetworkRoutes]); writes are never sent twice. A proxy app
/// that is not running teaches nothing: the proxy is looked for again.
class RoutedClient extends http.BaseClient {
  RoutedClient({
    Duration idleTimeout = const Duration(seconds: 15),
    this.race = true,
  }) : _proxy = NetworkProxy.installed {
    HttpClient open(String Function(Uri) route) => HttpClient()
      ..idleTimeout = idleTimeout
      ..connectionTimeout = connectTimeout
      ..findProxy = route;
    _direct = IOClient(open((_) => 'DIRECT'));
    // Asked only once a request is sent through the proxy; the setting can
    // drop it in between, and then the request goes direct.
    _proxied = IOClient(
      open((uri) => _proxy?.configuredFor(uri)?.directive ?? 'DIRECT'),
    );
  }

  /// How long a connection may take to open: a blocked site that never
  /// answers fails over to the other way after this.
  static const connectTimeout = Duration(seconds: 5);

  /// When trying direct first with a proxy configured, start racing the proxy
  /// after this delay so blocked hosts fail over in ~1.5 s instead of 5 s.
  static const _raceDelay = Duration(milliseconds: 1500);

  static final _exhausted = Expando<bool>('routedExhausted');

  /// Whether both direct and proxy routes already failed for [error].
  static bool bothRoutesFailed(Object error) => _exhausted[error] == true;

  /// Whether a read that goes direct also tries the proxy once direct is
  /// slow; off where a second connection counts against a limit per link,
  /// and then only a failure tries the other way.
  final bool race;

  final NetworkProxy? _proxy;
  late final IOClient _direct;
  late final IOClient _proxied;
  final _failingOver = <String, Completer<void>>{};

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final proxy = _proxy;
    final server = proxy?.configuredFor(request.url);
    if (proxy == null || server == null) return await _direct.send(request);
    final host = request.url.host;
    // A failover in progress settles which way the site goes.
    if (_failingOver[host] case final settling?) await settling.future;
    final useProxy = proxy.routes.usesProxy(host);
    final again = _copy(request);
    if (race && !useProxy && again != null) {
      return await _sendRaced(proxy, host, request, again);
    }
    try {
      final response = await (useProxy ? _proxied : _direct).send(request);
      if (again != null && _retryStatus(response.statusCode)) {
        return await _fallbackOnStatus(
          proxy,
          host,
          useProxy: useProxy,
          first: response,
          again: again,
        );
      }
      return response;
    } catch (error, stack) {
      if (again == null || !_unreachable(error)) rethrow;
      return await _fallbackOnError(
        proxy,
        host,
        useProxy: useProxy,
        error: error,
        stack: stack,
        again: again,
      );
    }
  }

  Future<http.StreamedResponse> _fallbackOnError(
    NetworkProxy proxy,
    String host, {
    required bool useProxy,
    required Object error,
    required StackTrace stack,
    required http.BaseRequest again,
  }) async {
    final proxyDown = useProxy && _proxyDown(error);
    if (proxyDown) unawaited(proxy.refresh());
    final hold = _holdHost(host);
    try {
      final response = await (useProxy ? _direct : _proxied).send(again);
      if (!proxyDown) proxy.routes.learn(host, proxied: !useProxy);
      return response;
    } on Object catch (_) {
      _exhausted[error] = true;
      // Neither way connects: the way the site was expected to work
      // says why.
      Error.throwWithStackTrace(error, stack);
    } finally {
      _releaseHost(host, hold);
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

  /// Tries direct first; if it stays silent past [_raceDelay] or fails, races
  /// the proxy so blocked hosts do not stall for the full [connectTimeout].
  Future<http.StreamedResponse> _sendRaced(
    NetworkProxy proxy,
    String host,
    http.BaseRequest directRequest,
    http.BaseRequest proxiedRequest,
  ) => _RouteRace(
    client: this,
    proxy: proxy,
    host: host,
    directRequest: directRequest,
    proxiedRequest: proxiedRequest,
  ).run();

  /// Statuses that indicate the current route is blocked or its gateway failed.
  static bool _retryStatus(int status) =>
      status == 403 ||
      status == 451 ||
      status == 502 ||
      status == 503 ||
      status == 504;

  Future<http.StreamedResponse> _fallbackOnStatus(
    NetworkProxy proxy,
    String host, {
    required bool useProxy,
    required http.StreamedResponse first,
    required http.BaseRequest again,
  }) async {
    final http.StreamedResponse second;
    try {
      second = await (useProxy ? _direct : _proxied).send(again);
    } on Object catch (_) {
      return first;
    }
    if (_retryStatus(second.statusCode) || second.statusCode >= 500) {
      second.stream.drain<void>().ignore();
      return first;
    }
    first.stream.drain<void>().ignore();
    proxy.routes.learn(host, proxied: !useProxy);
    return second;
  }

  /// Whether [error] left the request unanswered: no connection, a refused
  /// tunnel or a reset before the response began. A cancelled request is
  /// not.
  static bool _unreachable(Object error) => switch (error) {
    http.RequestAbortedException() => false,
    http.ClientException() || SocketException() || TlsException() => true,
    HttpException() => true,
    _ => false,
  };

  /// Whether [error], from a request through the proxy, is the proxy itself
  /// not answering (its app closed while the system still points at it): the
  /// socket opens to the proxy alone, so a refused or timed-out connection is
  /// its, while a reset or refused tunnel is it failing to reach the site.
  static bool _proxyDown(Object error) =>
      error is SocketException &&
      (_noConnection.contains(error.osError?.errorCode) ||
          error.message.startsWith('HTTP connection timed out'));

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

  /// [request] as a second one to send, for a read whose body is known.
  static http.BaseRequest? _copy(http.BaseRequest request) {
    if ((request.method != 'GET' && request.method != 'HEAD') ||
        request is! http.Request) {
      return null;
    }
    final copy = switch (request) {
      http.Abortable(:final abortTrigger) => http.AbortableRequest(
        request.method,
        request.url,
        abortTrigger: abortTrigger,
      ),
      _ => http.Request(request.method, request.url),
    };
    copy
      ..headers.addAll(request.headers)
      ..followRedirects = request.followRedirects
      ..maxRedirects = request.maxRedirects
      ..persistentConnection = request.persistentConnection;
    if (request.bodyBytes.isNotEmpty) copy.bodyBytes = request.bodyBytes;
    return copy;
  }

  @override
  void close() {
    _direct.close();
    _proxied.close();
  }
}

/// Sends a read direct and, once that fails, answers with a blocked status
/// or stays silent past [RoutedClient._raceDelay], through the proxy too;
/// the first usable answer wins. The site is learned as needing the proxy
/// only once the direct request has failed, even if that comes after the
/// proxy already answered: a slow site is not a blocked one.
class _RouteRace {
  _RouteRace({
    required this.client,
    required this.proxy,
    required this.host,
    required this.directRequest,
    required this.proxiedRequest,
  });

  final RoutedClient client;
  final NetworkProxy proxy;
  final String host;
  final http.BaseRequest directRequest;
  final http.BaseRequest proxiedRequest;

  final _winner = Completer<http.StreamedResponse>();
  Completer<void>? _hold;
  bool _proxyStarted = false;
  bool _directDone = false;
  bool _proxyDone = false;

  /// The proxy answered while the direct request was still pending.
  bool _proxyFirst = false;
  http.StreamedResponse? _directRetry;
  http.StreamedResponse? _proxyRetry;
  late Object _directError;
  late StackTrace _directStack;
  Timer? _raceTimer;

  Future<http.StreamedResponse> run() {
    _raceTimer = Timer(RoutedClient._raceDelay, () => _startProxy());
    unawaited(
      client._direct
          .send(directRequest)
          .then(_onDirectResponse, onError: _onDirectError),
    );
    return _winner.future;
  }

  /// Closes a response nobody reads without downloading its body.
  static void _discard(http.StreamedResponse? response) {
    if (response != null) unawaited(response.stream.listen(null).cancel());
  }

  void _settle() {
    _raceTimer?.cancel();
    client._releaseHost(host, _hold);
    _hold = null;
  }

  void _win(http.StreamedResponse response) {
    if (_winner.isCompleted) return _discard(response);
    for (final held in [_directRetry, _proxyRetry]) {
      if (!identical(held, response)) _discard(held);
    }
    _directRetry = _proxyRetry = null;
    _winner.complete(response);
    _settle();
  }

  void _fail(Object error, StackTrace stack, {bool exhausted = false}) {
    _discard(_directRetry);
    _discard(_proxyRetry);
    _directRetry = _proxyRetry = null;
    if (!_winner.isCompleted) {
      if (exhausted) RoutedClient._exhausted[error] = true;
      _winner.completeError(error, stack);
    }
    _settle();
  }

  /// Once direct has [failed], further requests to the site wait for which
  /// way it answers; a direct request that is only slow holds nothing up.
  void _startProxy({bool failed = false}) {
    if (_winner.isCompleted) return;
    if (failed) _hold ??= client._holdHost(host);
    if (_proxyStarted) return;
    _proxyStarted = true;
    unawaited(
      client._proxied
          .send(proxiedRequest)
          .then(_onProxyResponse, onError: _onProxyError),
    );
  }

  void _onDirectResponse(http.StreamedResponse response) {
    _directDone = true;
    _raceTimer?.cancel();
    final blocked = RoutedClient._retryStatus(response.statusCode);
    if (_winner.isCompleted) {
      if (_proxyFirst && blocked) proxy.routes.learn(host, proxied: true);
      return _discard(response);
    }
    if (!blocked || _proxyDone) return _win(response);
    _directRetry = response;
    _startProxy(failed: true);
  }

  void _onDirectError(Object error, StackTrace stack) {
    _directDone = true;
    _directError = error;
    _directStack = stack;
    _raceTimer?.cancel();
    final unreachable = RoutedClient._unreachable(error);
    if (_winner.isCompleted) {
      if (_proxyFirst && unreachable) proxy.routes.learn(host, proxied: true);
      return;
    }
    if (!unreachable) return _fail(error, stack);
    if (!_proxyDone) return _startProxy(failed: true);
    if (_proxyRetry case final held?) return _win(held);
    _fail(error, stack, exhausted: true);
  }

  void _onProxyResponse(http.StreamedResponse response) {
    _proxyDone = true;
    if (_winner.isCompleted) return _discard(response);
    if (!RoutedClient._retryStatus(response.statusCode) &&
        response.statusCode < 500) {
      if (_directDone) {
        proxy.routes.learn(host, proxied: true);
      } else {
        _proxyFirst = true;
      }
      return _win(response);
    }
    if (!_directDone) {
      _proxyRetry = response;
      return;
    }
    if (_directRetry case final held?) {
      _discard(response);
      return _win(held);
    }
    _win(response);
  }

  void _onProxyError(Object _, StackTrace _) {
    _proxyDone = true;
    if (_winner.isCompleted || !_directDone) return;
    if (_directRetry case final held?) return _win(held);
    _fail(_directError, _directStack, exhausted: true);
  }
}

class _HostRequests {
  int active = 0;
  final waiting = Queue<Completer<void>>();
  Future<T> run<T>(Future<T> Function() action) async {
    if (active >= ApiClient.maxRequestsPerHost) {
      final slot = Completer<void>();
      waiting.add(slot);
      await slot.future;
    } else {
      active++;
    }
    try {
      return await action();
    } finally {
      if (waiting.isEmpty) {
        active--;
      } else {
        waiting.removeFirst().complete();
      }
    }
  }
}

final _endsWithLatin = RegExp(r'[A-Za-z]$');
final _containsCjk = RegExp('[一-鿿]');

class ApiException implements UserFacingError {
  const ApiException(this.status, this.host, {this.reason, this.code});
  final int status;
  final String host;
  final String? reason;

  /// The machine-readable error, such as OAuth's `invalid_grant`.
  final String? code;
  @override
  String toString() =>
      '$host 请求失败（HTTP $status）'
      '${reason == null || reason!.isEmpty ? '' : '：$reason'}';

  /// The service's own Chinese reason, else what the status means.
  @override
  String get userMessage {
    final name = serviceName(host);
    // Latin names stand apart from the Chinese after them.
    final service = _endsWithLatin.hasMatch(name) ? '$name ' : name;
    final base = switch (status) {
      401 => '$service登录已失效，请重新登录',
      403 => '$service拒绝了这次访问',
      404 => '内容不存在或已被删除',
      429 => '请求太频繁，请稍后再试',
      >= 500 => '$service暂时无法访问，请稍后再试',
      _ => '$service没有接受这次请求',
    };
    final detail = reason?.trim();
    if (detail != null && detail.isNotEmpty) {
      return _containsCjk.hasMatch(detail)
          ? '$detail（HTTP $status）'
          : '$base（HTTP $status：$detail）';
    }
    return '$base（HTTP $status）';
  }
}

/// What the user calls the service at [host].
String serviceName(String host) => switch (host) {
  _ when host.endsWith('bgm.tv') || host.contains('bangumi') => 'Bangumi',
  _ when host.contains('github') => 'GitHub',
  _ when host.contains('pikpak') => 'PikPak',
  _ when host.contains('bilibili') => 'B 站',
  _ when host.contains('melon') || host.contains('konataizumi') => 'Melon 服务',
  _ => '网站',
};

class ApiClient {
  ApiClient({this.timeout = const Duration(seconds: 20)});

  /// A subject page reads six parts from Bangumi at once.
  static const maxRequestsPerHost = 6;
  final Duration timeout;
  final _active = <Completer<void>>{};
  final _hosts = <String, _HostRequests>{};
  bool _closed = false;

  // A new TLS connection took 0.2–3 s on the user's network, against 0.1 s
  // for a request on an open one; Dart drops idle connections after 15 s,
  // so opening a page after reading another would connect again. Bangumi's
  // and Melon API's servers (Cloudflare) close idle connections after 398 s.
  final http.Client client = RoutedClient(
    idleTimeout: const Duration(minutes: 5),
  );
  http.AbortableRequest _request(
    Uri uri, {
    required Completer<void> abort,
    String method = 'GET',
    Object? body,
    Map<String, String> headers = const {},
  }) {
    if (_closed) throw StateError('网络服务已关闭');
    final request = http.AbortableRequest(
      method,
      uri,
      abortTrigger: abort.future,
    );
    request.headers.addAll({
      'Accept': 'application/json',
      'User-Agent': 'Melonbang/1.0 (Flutter; ${Platform.operatingSystem})',
      ...headers,
    });
    if (body is Map<String, String>) {
      request.bodyFields = body;
    } else if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    return request;
  }

  Never _timedOut(Completer<void> abort) {
    if (!abort.isCompleted) abort.complete();
    throw TimeoutException('连接超时，请检查网络后重试', timeout);
  }

  void _checkResponse(http.Response response, Uri uri) {
    if (response.statusCode >= 200 && response.statusCode < 300) return;
    var reason = response.headers['x-error-message']?.trim();
    String? code;
    if (response.headers['content-type']?.contains('application/json') ==
        true) {
      // A gateway's error page can be labelled JSON; the status still says
      // what went wrong.
      final Json body;
      try {
        body = object(jsonDecode(response.body));
      } on FormatException catch (_, stackTrace) {
        Error.throwWithStackTrace(
          ApiException(response.statusCode, uri.host, reason: reason),
          stackTrace,
        );
      }
      final error = body['error'];
      // OAuth endpoints answer {error: code, error_description: text}.
      if (error is String) {
        code = error;
        reason ??= body['error_description'] is String
            ? '${body['error_description']}（$error）'
            : error;
      } else {
        if (object(error)['code'] case final String value) code = value;
        if (object(error)['message'] case final String value) reason ??= value;
      }
    }
    throw ApiException(
      response.statusCode,
      uri.host,
      reason: reason,
      code: code,
    );
  }

  Future<http.Response> send(
    Uri uri, {
    String method = 'GET',
    Object? body,
    Map<String, String> headers = const {},
    Set<int> acceptedStatuses = const {},
    RequestCancellation? cancel,
  }) => _exchange(
    uri,
    method: method,
    body: body,
    headers: headers,
    cancel: cancel,
    read: (streamed) async {
      final response = await http.Response.fromStream(streamed);
      if (!acceptedStatuses.contains(response.statusCode)) {
        _checkResponse(response, uri);
      }
      return response;
    },
  );

  /// [uri]'s body, read only up to [maxBytes]: a larger one stops
  /// downloading and fails with [tooLarge].
  Future<Uint8List> bytes(
    Uri uri, {
    required int maxBytes,
    required String tooLarge,
    Map<String, String> headers = const {},
    RequestCancellation? cancel,
  }) => _exchange(
    uri,
    headers: headers,
    cancel: cancel,
    read: (streamed) async {
      if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
        _checkResponse(await http.Response.fromStream(streamed), uri);
      }
      if ((streamed.contentLength ?? 0) > maxBytes) {
        await streamed.stream.listen(null).cancel();
        throw StateError(tooLarge);
      }
      final body = BytesBuilder(copy: false);
      await for (final chunk in streamed.stream) {
        body.add(chunk);
        if (body.length > maxBytes) throw StateError(tooLarge);
      }
      return body.takeBytes();
    },
  );

  /// [uri]'s text up to where [end] first matches, leaving the rest
  /// undownloaded: what a large page on a slow site holds near its top. The
  /// whole text when [end] never matches.
  Future<String> head(
    Uri uri,
    Pattern end, {
    Map<String, String> headers = const {},
    RequestCancellation? cancel,
  }) => _exchange(
    uri,
    headers: headers,
    cancel: cancel,
    read: (streamed) async {
      if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
        _checkResponse(await http.Response.fromStream(streamed), uri);
      }
      final text = StringBuffer();
      var nextCheck = 16384;
      var tail = '';
      await for (final chunk in streamed.stream.transform(
        const Utf8Decoder(allowMalformed: true),
      )) {
        text.write(chunk);
        if (end is String) {
          if (end.isEmpty) break;
          final window = tail.isEmpty ? chunk : '$tail$chunk';
          if (window.contains(end)) break;
          final overlap = end.length - 1;
          tail = overlap <= 0
              ? ''
              : window.length <= overlap
              ? window
              : window.substring(window.length - overlap);
          continue;
        }
        if (text.length < nextCheck) continue;
        if (end.allMatches('$text').isNotEmpty) break;
        nextCheck = nextCheck < 262144 ? nextCheck * 2 : text.length + 262144;
      }
      return '$text';
    },
  );

  Future<T> _exchange<T>(
    Uri uri, {
    required Future<T> Function(http.StreamedResponse) read,
    String method = 'GET',
    Object? body,
    Map<String, String> headers = const {},
    RequestCancellation? cancel,
  }) async {
    cancel?.throwIfCancelled();
    final abort = Completer<void>();
    _active.add(abort);
    final unsubscribe = cancel?.listen(() {
      if (!abort.isCompleted) abort.complete();
    });
    try {
      final queue = _hosts.putIfAbsent(uri.host, _HostRequests.new);
      final started = Completer<void>();
      final receiving = queue
          .run(() {
            started.complete();
            return _sendRetrying(
              uri,
              abort,
              read: read,
              method: method,
              body: body,
              headers: headers,
            );
          })
          .whenComplete(() {
            if (queue.active == 0 && identical(_hosts[uri.host], queue)) {
              _hosts.remove(uri.host);
            }
          });
      receiving.ignore();
      final cancelled = abort.future.then<T>(
        (_) => throw const RequestCancelled(),
      );
      // Waiting behind the host's other requests is not the request taking
      // long: a search reading a dozen feeds of one site queues most of them.
      await Future.any([started.future, cancelled]);
      final result = await Future.any([receiving, cancelled])
          .timeout(timeout, onTimeout: () => _timedOut(abort));
      cancel?.throwIfCancelled();
      return result;
    } catch (_) {
      cancel?.throwIfCancelled();
      rethrow;
    } finally {
      unsubscribe?.call();
      _active.remove(abort);
    }
  }

  Future<T> _sendRetrying<T>(
    Uri uri,
    Completer<void> abort, {
    required Future<T> Function(http.StreamedResponse) read,
    required String method,
    required Object? body,
    required Map<String, String> headers,
  }) async {
    for (var attempt = 0; ; attempt++) {
      if (abort.isCompleted) throw const RequestCancelled();
      final request = _request(
        uri,
        abort: abort,
        method: method,
        body: body,
        headers: headers,
      );
      try {
        return await client.send(request).then(read);
      } on HandshakeException {
        // Some networks reset a few percent of new TLS connections
        // (measured ~2% to api.bgm.tv); the request was never sent and
        // a fresh connection succeeds.
        if (attempt > 0) rethrow;
      } catch (error) {
        if (attempt > 0 ||
            !_transient(error) ||
            RoutedClient.bothRoutesFailed(error) ||
            abort.isCompleted ||
            (method != 'GET' && method != 'HEAD')) {
          rethrow;
        }
        await Future<void>.delayed(const Duration(milliseconds: 600));
      }
    }
  }

  /// A read dropped midway or a gateway briefly down usually answers a
  /// second try; writes are never repeated.
  static bool _transient(Object error) => switch (error) {
    SocketException() || http.ClientException() => true,
    ApiException(:final status) => const {502, 503, 504}.contains(status),
    _ => false,
  };

  Future<dynamic> json(
    Uri uri, {
    String method = 'GET',
    Object? body,
    Map<String, String> headers = const {},
    RequestCancellation? cancel,
  }) async {
    final response = await send(
      uri,
      method: method,
      body: body,
      headers: headers,
      cancel: cancel,
    );
    return response.bodyBytes.isEmpty
        ? null
        : await decodeJsonBytes(response.bodyBytes);
  }

  Future<Json> map(
    Uri uri, {
    String method = 'GET',
    Object? body,
    Map<String, String> headers = const {},
    RequestCancellation? cancel,
  }) async => object(
    await json(
      uri,
      method: method,
      body: body,
      headers: headers,
      cancel: cancel,
    ),
  );
  void close() {
    if (_closed) return;
    _closed = true;
    for (final abort in _active) {
      if (!abort.isCompleted) abort.complete();
    }
    client.close();
  }
}
