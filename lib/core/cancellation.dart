import 'dart:async';

class RequestCancelled implements Exception {
  const RequestCancelled();
  @override
  String toString() => '请求已取消';
}

class RequestCancellation {
  RequestCancellation({this.onStarted});

  /// Hears that a request under this one leaves the queue of its host.
  final void Function()? onStarted;
  bool _cancelled = false;
  final _listeners = <void Function()>{};
  bool get isCancelled => _cancelled;
  void throwIfCancelled() {
    if (_cancelled) throw const RequestCancelled();
  }

  void Function() listen(void Function() listener) {
    if (_cancelled) {
      listener();
      return () {
        // Already cancelled; nothing to unregister.
        return;
      };
    }
    _listeners.add(listener);
    return () => _listeners.remove(listener);
  }

  /// [work], or [RequestCancelled] as soon as this is cancelled: for work
  /// that cannot be stopped itself and then ends unheard.
  Future<T> race<T>(Future<T> work) async {
    final cancelled = Completer<T>();
    final stop = listen(
      () => cancelled.completeError(const RequestCancelled()),
    );
    try {
      return await Future.any([work, cancelled.future]);
    } finally {
      stop();
    }
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final listener in _listeners.toList()) {
      listener();
    }
    _listeners.clear();
  }
}
