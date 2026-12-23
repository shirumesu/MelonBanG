import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'cancellation.dart';
import 'error_message.dart';
import 'json.dart';
import 'routed_client.dart';

export 'cancellation.dart';
export 'routed_client.dart' show RoutedClient;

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
  _ => host,
};

/// What a request carries; repeatable as [RoutedRequest.repeatable] says.
typedef _Content = ({
  String method,
  Object? body,
  Map<String, String> headers,
  bool repeatable,
});

_Content _get(Map<String, String> headers) =>
    (method: 'GET', body: null, headers: headers, repeatable: true);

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
  final client = RoutedClient(idleTimeout: const Duration(minutes: 5));
  http.Request _request(Uri uri, Completer<void> abort, _Content content) {
    if (_closed) throw StateError('网络服务已关闭');
    final (:method, :body, :headers, :repeatable) = content;
    final request =
        RoutedRequest(
            method,
            uri,
            abortTrigger: abort.future,
            repeatable: repeatable,
          )
          ..headers.addAll({
            'Accept': 'application/json',
            'User-Agent':
                'Melonbang/1.0 (Flutter; ${Platform.operatingSystem})',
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

  Never _timedOut(Uri uri, Completer<void> abort) {
    if (!abort.isCompleted) abort.complete();
    throw TimeoutException('连接 ${uri.host} 超时，请检查网络后重试', timeout);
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
    content: (
      method: method,
      body: body,
      headers: headers,
      repeatable: method == 'GET' || method == 'HEAD',
    ),
    cancel: cancel,
    read: (streamed) => _readWhole(streamed, uri, acceptedStatuses),
  );

  /// POSTs [body] to something that only answers it, such as a search: unlike
  /// a write it may try both ways to the site at once, and once more after a
  /// failure.
  Future<Json> ask(
    Uri uri,
    Json body, {
    Map<String, String> headers = const {},
    RequestCancellation? cancel,
  }) async {
    final response = await _exchange(
      uri,
      content: (method: 'POST', body: body, headers: headers, repeatable: true),
      cancel: cancel,
      read: (streamed) => _readWhole(streamed, uri, const {}),
    );
    return object(await decodeJsonBytes(response.bodyBytes));
  }

  Future<http.Response> _readWhole(
    http.StreamedResponse streamed,
    Uri uri,
    Set<int> acceptedStatuses,
  ) async {
    final response = await http.Response.fromStream(streamed);
    if (!acceptedStatuses.contains(response.statusCode)) {
      _checkResponse(response, uri);
    }
    return response;
  }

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
    content: _get(headers),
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
    content: _get(headers),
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
    required _Content content,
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
            return _sendRetrying(uri, abort, content, read);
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
          .timeout(timeout, onTimeout: () => _timedOut(uri, abort));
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
    Completer<void> abort,
    _Content content,
    Future<T> Function(http.StreamedResponse) read,
  ) async {
    for (var attempt = 0; ; attempt++) {
      if (abort.isCompleted) throw const RequestCancelled();
      final request = _request(uri, abort, content);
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
            !content.repeatable) {
          rethrow;
        }
        await Future<void>.delayed(const Duration(milliseconds: 600));
      }
    }
  }

  /// A read dropped midway or a gateway briefly down usually answers a
  /// second try; a site that takes no connection does not. Writes are never
  /// repeated.
  static bool _transient(Object error) => switch (error) {
    SocketException() ||
    http.ClientException() => !RoutedClient.neverSent(error),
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
