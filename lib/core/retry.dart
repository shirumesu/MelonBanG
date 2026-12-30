import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'app_log.dart';
import 'routed_client.dart';

/// A failure that is a site's answer, with its HTTP [status]; 0 for none.
abstract interface class HttpFailure {
  int get status;
}

/// How a request may arrive more than once.
enum Repeat {
  /// It adds something, such as a comment, or its second try goes elsewhere.
  never,

  /// It sets something, the same twice as once.
  inTurn,

  /// It only asks: both ways to its site may even be tried at once.
  freely,
}

/// Hears that a request to [uri] is sent again, and then whether it went
/// through.
typedef RetryListener = void Function(Uri uri, Future<bool> recovered);

const _pause = Duration(milliseconds: 600);

/// Runs [send] with [client], and once more when the network failed it
/// rather than the site; what may [Repeat.never] arrive twice only when it
/// never left. The second try opens a connection of its own: those kept open
/// may be as dead as the one that went silent.
Future<T> retryOnce<T>(
  Uri uri,
  RoutedClient client,
  Future<T> Function(RoutedClient client) send, {
  required Repeat repeat,
  Future<void>? cancelled,
  RetryListener? onRetry,
}) async {
  final Object failure;
  final clock = Stopwatch()..start();
  try {
    return await send(client);
  } catch (error) {
    final again = _mayRepeat(error, repeat);
    _log(uri, error, clock.elapsed, again: again);
    if (!again) rethrow;
    failure = error;
  }
  final recovered = Completer<bool>();
  onRetry?.call(uri, recovered.future);
  final fresh = RoutedClient();
  try {
    // Some networks reset a few percent of new TLS connections (measured ~2%
    // to api.bgm.tv); the next one opens without a wait.
    if (failure is! HandshakeException) {
      await Future.any([Future<void>.delayed(_pause), ?cancelled]);
    }
    clock.reset();
    final result = await send(fresh);
    recovered.complete(true);
    return result;
  } catch (error) {
    _log(uri, error, clock.elapsed);
    rethrow;
  } finally {
    fresh.retire();
    if (!recovered.isCompleted) recovered.complete(false);
  }
}

/// Every request that fails is in the log by its address, also one the app
/// does without. A site's own refusal, such as 404 for a show not collected,
/// is often what was asked about.
void _log(Uri uri, Object error, Duration took, {bool again = false}) {
  final seconds = (took.inMilliseconds / 1000).toStringAsFixed(1);
  appLog.record(
    again || !networkFailed(error) ? LogLevel.info : LogLevel.warning,
    '请求 ${uri.host}${uri.path}',
    error,
    more: '用时 $seconds 秒${again ? '，再试一次' : ''}',
  );
}

bool _mayRepeat(Object error, Repeat repeat) =>
    networkFailed(error) &&
    (repeat != Repeat.never || RoutedClient.neverSent(error));

/// Whether [error] is the network's doing, or a gateway's that did not reach
/// the site behind it, so that a second try may go through. What the site
/// answered stands, and so does a certificate that fails its check.
bool networkFailed(Object error) => switch (error) {
  http.RequestAbortedException() || CertificateException() => false,
  HandshakeException(:final osError) =>
    osError?.message.contains('CERTIFICATE_VERIFY_FAILED') != true,
  TimeoutException() ||
  SocketException() ||
  TlsException() ||
  http.ClientException() => true,
  HttpFailure(:final status) => _gatewayFailures.contains(status),
  _ => false,
};

/// The last five are Cloudflare's, which Bangumi and Melon API are behind.
const _gatewayFailures = {502, 503, 504, 520, 521, 522, 523, 524};
