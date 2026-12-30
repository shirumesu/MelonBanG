import 'dart:async';
import 'dart:typed_data';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'app_log.dart';
import 'image_sample.dart';
import 'network.dart';
import 'store.dart';

/// The image was removed or the artwork slot is blank; retrying soon will
/// not help.
class MissingImage implements Exception {
  const MissingImage(this.url);
  final String url;
  @override
  String toString() => '图片不可用：$url';
}

class ContentCache {
  ContentCache(this.api, this.store);
  final ApiClient api;
  final AppStore store;
  static const retention = Duration(days: 120);

  /// Catalogue entries named by the day they are for, which no later day
  /// reads.
  static const _daily = ['today:', 'week-forward:'];
  static const int maxImageBytes = 100 * 1024 * 1024;
  static const int _trimSlackBytes = 4 * 1024 * 1024;
  static const _missingFor = Duration(minutes: 30);
  final _requests = <String, Future<Uint8List>>{};
  final _downloads = <String, _ImageQueue>{};
  final _missing = <String, DateTime>{};
  final _touched = <String, int>{};
  final _verified = <String>{};
  final _touchedSession = <String>{};
  final _available = StreamController<String>.broadcast();
  Timer? _initialPrune;
  Timer? _timer;
  Timer? _touchTimer;
  Future<void>? _cleaning;
  bool _closed = false;
  int _generation = 0;
  int? _imageBytes;
  int get generation => _generation;

  /// Addresses whose bytes have just been read, so views that failed earlier
  /// can show them without waiting for their own retry.
  Stream<String> get available => _available.stream;

  void initialize() {
    // Prune after startup settles rather than blocking the first screen.
    _initialPrune = Timer(
      const Duration(seconds: 30),
      () => unawaited(prune()),
    );
    _timer = Timer.periodic(const Duration(days: 1), (_) => unawaited(prune()));
  }

  Future<Uint8List> image(String url) {
    prioritize(url);
    return _requests.putIfAbsent(url, () async {
      try {
        return await _loadImage(url);
      } finally {
        unawaited(_requests.remove(url));
      }
    });
  }

  /// Moves a queued download ahead of older requests, e.g. when it is shown again.
  void prioritize(String url) =>
      _downloads[Uri.tryParse(url)?.host]?.prioritize(url);

  /// Drops stored bytes that turned out to be unusable.
  Future<void> discard(String url) async {
    _imageBytes = null;
    _touched.remove(url);
    _verified.remove(url);
    _touchedSession.remove(url);
    await store.database.transaction((tx) async {
      await tx.delete('cached_images', where: 'url=?', whereArgs: [url]);
      await tx.delete('cached_image_access', where: 'url=?', whereArgs: [url]);
    });
  }

  Future<Uint8List> _loadImage(String url) async {
    final generation = _generation;
    final cached = await _readCached(url);
    if (cached != null) return _publish(url, cached);
    final missingUntil = _missing[url];
    if (missingUntil != null) {
      if (missingUntil.isAfter(DateTime.now())) throw MissingImage(url);
      _missing.remove(url);
    }
    final bytes = await _fetchVerified(url);
    if (bytes.length <= maxImageBytes && generation == _generation) {
      await _storeImage(url, bytes, generation);
    }
    return _publish(url, bytes);
  }

  Future<Uint8List?> _readCached(String url) async {
    final cutoff =
        DateTime.now().millisecondsSinceEpoch - retention.inMilliseconds;
    final rows = await store.database.rawQuery(
      'SELECT c.bytes, COALESCE(a.verified, 0) AS verified '
      'FROM cached_images c '
      'LEFT JOIN cached_image_access a ON a.url = c.url '
      'WHERE c.url=? AND c.saved>?',
      [url, cutoff],
    );
    if (rows.isEmpty) return null;
    final bytes = rows.single['bytes']! as Uint8List;
    final verified = (rows.single['verified']! as int) == 1;
    if (!verified) {
      final bool blank;
      try {
        blank = await isBlankImage(bytes);
      } catch (error) {
        appLog.ignored('解码图片 $url', error);
        await discard(url);
        rethrow;
      }
      if (blank) {
        await discard(url);
        _markMissing(url);
        throw MissingImage(url);
      }
      _verified.add(url);
    }
    _touch(url, bytes.length, force: !verified);
    return bytes;
  }

  Future<Uint8List> _fetchVerified(String url) async {
    final Uint8List bytes;
    try {
      bytes = await _download(url);
    } on ApiException catch (error, stackTrace) {
      if (error.status != 404 && error.status != 410) rethrow;
      _markMissing(url);
      Error.throwWithStackTrace(MissingImage(url), stackTrace);
    }
    if (await isBlankImage(bytes)) {
      _markMissing(url);
      throw MissingImage(url);
    }
    return bytes;
  }

  void _markMissing(String url) {
    _missing[url] = DateTime.now().add(_missingFor);
  }

  Future<void> _storeImage(String url, Uint8List bytes, int generation) =>
      store.database.transaction((tx) async {
        if (generation != _generation) return;
        final saved = DateTime.now().millisecondsSinceEpoch;
        final oldRows = await tx.query(
          'cached_image_access',
          columns: ['size'],
          where: 'url=?',
          whereArgs: [url],
        );
        final oldSize = oldRows.isEmpty ? 0 : oldRows.single['size']! as int;
        await tx.insert('cached_images', {
          'url': url,
          'bytes': bytes,
          'saved': saved,
          'accessed': saved,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        await tx.insert('cached_image_access', {
          'url': url,
          'accessed': saved,
          'size': bytes.length,
          'verified': 1,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        _touchedSession.add(url);
        var total = _imageBytes;
        if (total == null) {
          total = await _totalImageBytes(tx);
        } else {
          total += bytes.length - oldSize;
        }
        if (total > maxImageBytes + _trimSlackBytes) {
          await _trimImages(tx);
          total = await _totalImageBytes(tx);
        }
        _imageBytes = total;
      });

  Future<int> _totalImageBytes(DatabaseExecutor tx) async =>
      (await tx.rawQuery(
            'SELECT COALESCE(SUM(size), 0) AS total FROM cached_image_access',
          )).single['total']!
          as int;

  Uint8List _publish(String url, Uint8List bytes) {
    if (!_closed && _available.hasListener) _available.add(url);
    return bytes;
  }

  // Image downloads are scheduled here rather than in the API client queue,
  // whose deadline includes waiting time: a busy page must not time out the
  // artwork queued behind it.
  Future<Uint8List> _download(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasAuthority) throw MissingImage(url);
    final queue = _downloads.putIfAbsent(uri.host, _ImageQueue.new);
    await queue.acquire(url);
    try {
      if (_closed) throw StateError('图片缓存已关闭');
      final response = await api.send(
        uri,
        headers: const {'Accept': 'image/*'},
      );
      return response.bodyBytes;
    } finally {
      queue.release();
    }
  }

  void _touch(String url, int size, {bool force = false}) {
    if (!force && !_touchedSession.add(url)) return;
    if (_touchedSession.length > 4000) _touchedSession.clear();
    _touched[url] = size;
    _touchTimer ??= Timer(
      const Duration(seconds: 5),
      () => unawaited(_flushTouched()),
    );
  }

  Future<void> _flushTouched() async {
    _touchTimer?.cancel();
    _touchTimer = null;
    if (_touched.isEmpty) return;
    final entries = Map<String, int>.from(_touched);
    final verified = Set<String>.from(_verified);
    _touched.clear();
    _verified.clear();
    final accessed = DateTime.now().millisecondsSinceEpoch;
    final batch = store.database.batch();
    // An image trimmed or cleared since it was read gets no row back.
    for (final MapEntry(key: url, value: size) in entries.entries) {
      batch.rawInsert(
        'INSERT OR REPLACE INTO cached_image_access '
        '(url, accessed, size, verified) SELECT ?, ?, ?, 1 '
        'WHERE EXISTS (SELECT 1 FROM cached_images WHERE url=?)',
        [url, accessed, size, url],
      );
    }
    verified.removeAll(entries.keys);
    for (final url in verified) {
      batch.update(
        'cached_image_access',
        {'verified': 1},
        where: 'url=?',
        whereArgs: [url],
      );
    }
    await batch.commit(noResult: true);
  }

  /// Removes what [retention] and [maxImageBytes] leave no room for.
  Future<void> prune() => _inTurn(_removeExpired);

  /// What the images take, or those last shown before [before].
  Future<int> imageUsage({DateTime? before}) async {
    await _flushTouched();
    return (await store.database.rawQuery(
          'SELECT COALESCE(SUM(size),0) AS bytes FROM cached_image_access'
          '${before == null ? '' : ' WHERE accessed<?'}',
          [?before?.millisecondsSinceEpoch],
        )).single['bytes']!
        as int;
  }

  /// Removes what [imageUsage] counts.
  Future<void> clearImages({DateTime? before}) async {
    if (before == null) {
      // An image on its way is shown but not saved.
      _generation++;
      _missing.clear();
      _touched.clear();
      _verified.clear();
      _touchedSession.clear();
    } else {
      await _flushTouched();
    }
    await _inTurn(
      () => store.database.transaction((tx) async {
        if (before == null) {
          await tx.delete('cached_images');
          await tx.delete('cached_image_access');
        } else {
          final cutoff = before.millisecondsSinceEpoch;
          await tx.rawDelete(
            'DELETE FROM cached_images WHERE url IN '
            '(SELECT url FROM cached_image_access WHERE accessed<?)',
            [cutoff],
          );
          await tx.delete(
            'cached_image_access',
            where: 'accessed<?',
            whereArgs: [cutoff],
          );
        }
      }),
    );
    _imageBytes = null;
  }

  Future<void> _trimImages(DatabaseExecutor tx) async {
    final evicted = [
      for (final row in await tx.rawQuery(
        'SELECT url FROM ( '
        'SELECT url, SUM(size) OVER (ORDER BY accessed DESC, url) AS retained '
        'FROM cached_image_access) WHERE retained>?',
        [maxImageBytes],
      ))
        row['url']! as String,
    ];
    const chunk = 400;
    for (var start = 0; start < evicted.length; start += chunk) {
      final slice = evicted.sublist(
        start,
        start + chunk > evicted.length ? evicted.length : start + chunk,
      );
      final placeholders = List.filled(slice.length, '?').join(',');
      await tx.delete(
        'cached_images',
        where: 'url IN ($placeholders)',
        whereArgs: slice,
      );
      await tx.delete(
        'cached_image_access',
        where: 'url IN ($placeholders)',
        whereArgs: slice,
      );
    }
  }

  Future<void> _inTurn(Future<void> Function() action) {
    final operation = (_cleaning ?? Future<void>.value()).then((_) => action());
    _cleaning = operation;
    return operation.whenComplete(() {
      if (identical(_cleaning, operation)) _cleaning = null;
    });
  }

  Future<void> _removeExpired() async {
    final now = DateTime.now();
    _missing.removeWhere((_, until) => !until.isAfter(now));
    _touchedSession.clear();
    final cutoff = now.subtract(retention).millisecondsSinceEpoch;
    await store.database.transaction((tx) async {
      final images = await tx.delete(
        'cached_images',
        where: 'saved<=?',
        whereArgs: [cutoff],
      );
      if (images > 0) {
        await tx.rawDelete(
          'DELETE FROM cached_image_access '
          'WHERE url NOT IN (SELECT url FROM cached_images)',
        );
      }
      await tx.delete(
        'documents',
        where: 'scope=? AND updated<=?',
        whereArgs: ['catalog', cutoff],
      );
      final yesterday = now.subtract(const Duration(days: 1));
      for (final prefix in _daily) {
        await tx.delete(
          'documents',
          where: 'scope=? AND id LIKE ? AND updated<=?',
          whereArgs: ['catalog', '$prefix%', yesterday.millisecondsSinceEpoch],
        );
      }
      await _trimImages(tx);
    });
    _imageBytes = null;
  }

  Future<void> close() async {
    _closed = true;
    _initialPrune?.cancel();
    _timer?.cancel();
    _generation++;
    for (final queue in _downloads.values) {
      queue.close();
    }
    await _cleaning;
    // Each request's caller gets its error; closing only waits for them.
    await Future.wait(
      _requests.values.toList().map((request) async {
        try {
          await request;
        } on Object catch (_) {
          // Callers receive errors on their own futures.
        }
      }),
    );
    await _flushTouched();
    await _available.close();
  }
}

/// Per-host download slots, granted newest request first so artwork on the
/// current screen is not stuck behind requests from views already left.
class _ImageQueue {
  int active = 0;
  final waiting = <String, Completer<void>>{};
  final _order = <String>[];

  Future<void> acquire(String url) {
    if (active < ApiClient.maxRequestsPerHost) {
      active++;
      return Future.value();
    }
    return waiting.putIfAbsent(url, () {
      _order.add(url);
      return Completer<void>();
    }).future;
  }

  void prioritize(String url) {
    if (!waiting.containsKey(url)) return;
    _order
      ..remove(url)
      ..add(url);
  }

  void release() {
    while (_order.isNotEmpty) {
      final url = _order.removeLast();
      final slot = waiting.remove(url);
      if (slot != null) {
        slot.complete();
        return;
      }
    }
    active--;
  }

  void close() {
    for (final slot in waiting.values) {
      slot.completeError(StateError('图片缓存已关闭'));
    }
    waiting.clear();
    _order.clear();
  }
}
