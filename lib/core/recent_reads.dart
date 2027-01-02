import 'dart:async';

/// Values read within [ttl], the [limit] used last. A key asked for while it is
/// being read shares that read, which must not stop when the first of those
/// asking gives up.
class RecentReads<T> {
  RecentReads(this.ttl, {this.limit = 64});

  final Duration ttl;
  final int limit;

  /// The one used longest ago first.
  final _kept = <String, ({DateTime at, T value})>{};
  final _reading = <String, Future<T>>{};

  /// With [refresh] it is always read anew, and an earlier read still going is
  /// not kept.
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
