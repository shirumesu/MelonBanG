import 'dart:async';

/// What was read lately, by key: each value for [ttl], the [limit] used last.
/// Those who ask for a key while it is being read share that one read, so it
/// must not be one that stops when the first of them gives up.
class RecentReads<T> {
  RecentReads(this.ttl, {this.limit = 64});

  final Duration ttl;
  final int limit;

  /// The one used longest ago first.
  final _kept = <String, ({DateTime at, T value})>{};
  final _reading = <String, Future<T>>{};

  /// The value of [key], from [read] when none is fresh. With [refresh] it is
  /// always read anew, and an earlier read still going is not kept.
  Future<T> get(
    String key,
    Future<T> Function() read, {
    bool refresh = false,
  }) async {
    if (!refresh) {
      final kept = _kept.remove(key);
      if (kept != null && _fresh(kept.at)) {
        _kept[key] = kept;
        return kept.value;
      }
      if (_reading[key] case final reading?) return await reading;
    }
    final reading = read();
    _reading[key] = reading;
    try {
      final value = await reading;
      if (identical(_reading[key], reading)) _keep(key, value);
      return value;
    } finally {
      if (identical(_reading[key], reading)) unawaited(_reading.remove(key));
    }
  }

  /// Forgets the values whose key [test] accepts.
  void removeWhere(bool Function(String key) test) =>
      _kept.removeWhere((key, _) => test(key));

  bool _fresh(DateTime at) => DateTime.now().difference(at) < ttl;

  void _keep(String key, T value) {
    _kept
      ..remove(key)
      ..removeWhere((_, kept) => !_fresh(kept.at))
      ..[key] = (at: DateTime.now(), value: value);
    if (_kept.length > limit) _kept.remove(_kept.keys.first);
  }
}
