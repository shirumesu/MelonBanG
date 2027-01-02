import 'dart:async';

import '../../core/network.dart';
import '../../core/retry.dart';

/// Bangumi's two servers. They share one database and one login, and each
/// goes down without the other.
enum BangumiServer {
  api('api.bgm.tv'),

  /// The website's own. It hides some subjects, allows few writes and may
  /// change unannounced, so only what it does answer counts: its refusal
  /// leaves the question to [api].
  next('next.bgm.tv');

  const BangumiServer(this.host);
  final String host;
  BangumiServer get other => this == api ? next : api;

  /// Whether the other server may still answer after this one's [error].
  bool _leavesOpen(Object error) => switch (this) {
    api => networkFailed(error) || error is ApiException && error.status >= 500,
    next => error is Exception,
  };
}

/// What a question to next.bgm.tv ends with when its answer does not settle
/// the matter: the other server is asked as if it had refused.
class BangumiUnsettled implements Exception {
  const BangumiUnsettled();
}

typedef BangumiRequest<T> = Future<T> Function(
  Uri uri,
  RequestCancellation cancel,
);

/// How one server is asked for a [T], in one request or several.
typedef BangumiQuestion<T> = Future<T> Function(BangumiCall call);

/// One server's turn at a question.
class BangumiCall {
  BangumiCall._(this._server, [this._onSilent]);
  final BangumiServer _server;
  final void Function()? _onSilent;
  final _cancel = RequestCancellation();

  /// How long a server may stay silent before the other is asked as well.
  static const _patience = Duration(seconds: 3);

  Future<T> send<T>(String path, BangumiRequest<T> request) async {
    Timer? silence;
    final cancel = RequestCancellation(
      onStarted: () {
        // A request sent again with a renewed login starts over.
        silence?.cancel();
        if (_onSilent case final onSilent?) {
          silence = Timer(_patience, onSilent);
        }
      },
    );
    final release = _cancel.listen(cancel.cancel);
    try {
      return await request(Uri.parse('https://${_server.host}$path'), cancel);
    } finally {
      release();
      silence?.cancel();
    }
  }
}

/// Asks whichever of Bangumi's servers answers. One that let the other step
/// in is asked second for a while.
class BangumiServers {
  static const _avoidance = Duration(minutes: 5);
  ({BangumiServer server, DateTime until})? _avoided;

  bool _avoids(BangumiServer server) => switch (_avoided) {
    final avoided? =>
      avoided.server == server && DateTime.now().isBefore(avoided.until),
    null => false,
  };

  void _avoid(BangumiServer server) =>
      _avoided = (server: server, until: DateTime.now().add(_avoidance));

  /// Asks [first], and the other server too once that fails or stays silent;
  /// the first answer wins. Without [next], only the public API can answer.
  Future<T> read<T>({
    required BangumiQuestion<T> api,
    required BangumiQuestion<T>? next,
    BangumiServer first = BangumiServer.api,
  }) => next == null
      ? api(BangumiCall._(BangumiServer.api))
      : _Reading(this, {
          BangumiServer.api: api,
          BangumiServer.next: next,
        }).run(_avoids(first) ? first.other : first);

  /// Sets something, by the other server once the first has failed: in turn,
  /// as the one that went silent may still have set it.
  Future<void> write({
    required BangumiQuestion<void> api,
    required BangumiQuestion<void> next,
  }) async {
    final nextFirst = _avoids(BangumiServer.api);
    if (nextFirst) {
      try {
        return await next(BangumiCall._(BangumiServer.next));
      } on Exception catch (_) {
        // Asked of the public API below, whose failure is the one to tell.
      }
    }
    try {
      await api(BangumiCall._(BangumiServer.api));
      if (nextFirst) _avoided = null;
    } on Exception catch (error, stack) {
      if (nextFirst || !BangumiServer.api._leavesOpen(error)) rethrow;
      try {
        await next(BangumiCall._(BangumiServer.next));
      } on Exception catch (_) {
        Error.throwWithStackTrace(error, stack);
      }
      _avoid(BangumiServer.api);
    }
  }
}

class _Reading<T> {
  _Reading(this._servers, this._questions);
  final BangumiServers _servers;
  final Map<BangumiServer, BangumiQuestion<T>> _questions;
  final _calls = <BangumiServer, BangumiCall>{};
  final _failures = <BangumiServer, (Object, StackTrace)>{};
  final _answer = Completer<T>();
  late final BangumiServer _first;

  Future<T> run(BangumiServer first) {
    _first = first;
    _ask(first);
    return _answer.future;
  }

  void _ask(BangumiServer server) {
    if (_answer.isCompleted || _calls.containsKey(server)) return;
    final call = _calls[server] = BangumiCall._(
      server,
      () => _ask(server.other),
    );
    unawaited(
      _questions[server]!(call).then(
        (value) => _answered(server, value),
        onError: (Object error, StackTrace stack) =>
            _failed(server, error, stack),
      ),
    );
  }

  void _answered(BangumiServer server, T value) {
    if (_answer.isCompleted) return;
    // The second one asked may not have had the time to answer.
    if (server != _first || _failures.containsKey(server.other)) {
      _servers._avoid(server.other);
    }
    _answer.complete(value);
    _stop();
  }

  void _failed(BangumiServer server, Object error, StackTrace stack) {
    if (_answer.isCompleted) return;
    if (!server._leavesOpen(error)) return _fail(error, stack);
    _failures[server] = (error, stack);
    // What is left of a question asked in several requests.
    _calls[server]!._cancel.cancel();
    if (_failures.length < BangumiServer.values.length) {
      return _ask(server.other);
    }
    final (told, trace) = _failures[BangumiServer.api]!;
    _fail(told, trace);
  }

  void _fail(Object error, StackTrace stack) {
    _answer.completeError(error, stack);
    _stop();
  }

  void _stop() {
    for (final call in _calls.values) {
      call._cancel.cancel();
    }
  }
}
