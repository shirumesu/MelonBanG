import 'dart:async';

import '../core/app_log.dart';
import '../core/content_cache.dart';
import '../core/json.dart';
import '../core/network.dart';
import '../core/recent_reads.dart';
import '../core/store.dart';
import '../domain/catalog.dart';
import '../domain/episode_release.dart';
import 'bangumi/servers.dart';
import 'bangumi/subjects.dart';
import 'melon_api/source_rules.dart' show melonApiOrigin;

/// The cached full or playback detail, whichever was saved last: the detail
/// page refreshes one, playback and the home page the other.
Future<Json?> cachedSubjectDetail(AppStore store, int id) async {
  final full = await store.get('catalog', 'detail:$id');
  final playback = await store.get('catalog', 'playback-detail:$id');
  final cached = switch ((full, playback)) {
    (final a?, final b?) =>
      number(a['savedAt']) >= number(b['savedAt']) ? a : b,
    (final a, final b) => a ?? b,
  };
  return cached == null ? null : object(object(cached['value'])['data']);
}

typedef _Load = Future<({Object? value, String? etag})> Function(Json? cached);

/// Subjects, search and covers come from Bangumi itself; Melon API supplies the
/// trending list, the schedule, its heat and the aliases.
class CatalogRepository implements Catalog {
  CatalogRepository(
    this.api,
    this.store,
    this.cache,
    BangumiServers servers, {
    Future<String?> Function()? authToken,
    this.isSignedIn,
  }) : bangumi = BangumiSubjects(api, servers, authToken: authToken);
  final ApiClient api;
  final AppStore store;
  final ContentCache cache;
  final bool Function()? isSignedIn;
  final BangumiSubjects bangumi;

  final _requests = <String, Future<Object?>>{};
  final _credits = RecentReads<CreditProfile>(const Duration(minutes: 10));
  bool _closed = false;
  final _coverChanges = StreamController<int>.broadcast();
  final _covers = <int, String>{};
  final _coverRequests = <int, Future<void>>{};
  @override
  String? coverFor(int id) => _covers[id];
  @override
  Stream<int> get coverUpdates => _coverChanges.stream;

  void _rememberCover(Json value) {
    final id = number(value['subjectId'] ?? value['id']).toInt();
    final cover = coverAddress(value['coverUrl']);
    if (_closed || id <= 0 || cover == null || _covers[id] == cover) return;
    _covers.remove(id);
    if (_covers.length >= 2048) _covers.remove(_covers.keys.first);
    _covers[id] = cover;
    _coverChanges.add(id);
  }

  @override
  Future<void> resolveCover(int id) {
    if (_closed || id <= 0 || _covers.containsKey(id)) return Future.value();
    return _coverRequests.putIfAbsent(id, () async {
      try {
        final cached = await cachedSubjectDetail(store, id);
        if (!_closed && cached != null && !_covers.containsKey(id)) {
          _rememberCover(cached);
        }
        if (!_closed && !_covers.containsKey(id)) {
          // Covers seldom change: this saves a request each on every launch.
          final response = await _cached(
            'basic-detail:$id',
            (_) async =>
                (value: {'data': await bangumi.subject(id)}, etag: null),
            ttl: const Duration(days: 1),
          );
          _rememberCover(object(object(response)['data']));
        }
      } finally {
        unawaited(_coverRequests.remove(id));
      }
    });
  }

  Future<Object?> _cached(
    String key,
    _Load load, {
    Duration ttl = const Duration(minutes: 5),
    bool refresh = false,
    FutureOr<void> Function(Object?)? onCached,
  }) async {
    if (_closed) throw StateError('番剧服务已关闭');
    final generation = cache.generation;
    final cached = await store.get('catalog', key);
    if (_closed) throw StateError('番剧服务已关闭');
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!refresh &&
        cached != null &&
        now - number(cached['savedAt']) < ttl.inMilliseconds &&
        _serverFresh(cached['value'], now)) {
      return cached['value'];
    }
    if (cached != null && onCached != null) await onCached(cached['value']);
    try {
      return await _requests.putIfAbsent(key, () async {
        try {
          final result = await load(cached);
          if (_closed) throw StateError('番剧服务已关闭');
          if (generation == cache.generation) {
            await store.put('catalog', key, {
              'value': result.value,
              'etag': result.etag,
              'savedAt': DateTime.now().millisecondsSinceEpoch,
            });
          }
          return result.value;
        } finally {
          unawaited(_requests.remove(key));
        }
      });
    } catch (error) {
      if (refresh || cached == null) rethrow;
      appLog.ignored('更新番剧资料', error);
      return cached['value'];
    }
  }

  _Load _melon(String path) => (cached) async {
    final response = await api.send(
      Uri.parse('$melonApiOrigin$path'),
      headers: {'If-None-Match': ?cached?['etag'] as String?},
      acceptedStatuses: const {304},
    );
    return (
      value: response.statusCode == 304
          ? _revalidated(cached, response.headers)
          : await decodeJsonBytes(response.bodyBytes),
      etag: response.headers['etag'] ?? cached?['etag'] as String?,
    );
  };

  Json _revalidated(Json? cached, Map<String, String> headers) {
    if (cached == null) throw const FormatException('番剧资料没能读取，请重试');
    final value = object(cached['value']);
    return {
      ...value,
      'cache': {
        ...object(value['cache']),
        'expiresAt': ?headers['x-cache-expires-at'],
        'stale': headers['x-cache-stale'] == 'true',
      },
    };
  }

  bool _serverFresh(Object? value, int now) {
    final cache = object(object(value)['cache']);
    if (cache['stale'] == true) return false;
    final expiresAt = DateTime.tryParse('${cache['expiresAt'] ?? ''}');
    return expiresAt == null || expiresAt.millisecondsSinceEpoch > now;
  }

  @override
  Subject card(Json value) {
    _rememberCover(value);
    return Subject.fromJson(value);
  }

  @override
  Future<Subject?> cached(int id) async {
    final detail = await cachedSubjectDetail(store, id);
    return detail == null ? null : card(detail);
  }

  static const _searchPage = 10;

  @override
  Future<SubjectResults> search(
    SubjectQuery query, {
    int offset = 0,
    void Function(SubjectResults)? onCached,
  }) async {
    SubjectResults page(Object? value) {
      final response = object(value);
      return SubjectResults(
        items: objects(response['data']).map(card).toList(),
        // Bangumi leaves subjects it hides out of a page, which may be short.
        offset: (response['offset'] as num).toInt() + _searchPage,
        total: (response['total'] as num).toInt(),
        hasMore: response['hasMore'] as bool,
      );
    }

    final authScope = isSignedIn?.call() == true ? 'auth' : 'guest';
    final response = object(
      await _cached(
        'search:$authScope:${query.key}:$_searchPage:$offset',
        (_) async => (
          value: await bangumi.search(
            query,
            limit: _searchPage,
            offset: offset,
          ),
          etag: null,
        ),
        onCached: onCached == null ? null : (value) => onCached(page(value)),
      ),
    );
    return page(response);
  }

  @override
  Future<List<Subject>> trending({
    required int limit,
    bool refresh = false,
    void Function(List<Subject>)? onCached,
  }) async {
    List<Subject> valuesFrom(Object? value) =>
        objects(object(value)['data']).map(card).take(limit).toList();
    return valuesFrom(
      await _cached(
        'trending:$limit:0',
        _melon('/v1/trending/current?limit=$limit&offset=0'),
        refresh: refresh,
        ttl: const Duration(hours: 1),
        onCached: onCached == null
            ? null
            : (value) => onCached(valuesFrom(value)),
      ),
    );
  }

  // The schedule API counts its days in Asia/Shanghai.
  @override
  String get scheduleDate => DateTime.now()
      .toUtc()
      .add(const Duration(hours: 8))
      .toIso8601String()
      .substring(0, 10);

  Subject _scheduled(Json item) {
    final begin = DateTime.tryParse('${object(item['source'])['begin'] ?? ''}');
    return card({
      ...item,
      if (item['platform'] == null && item['type'] is String)
        'platform': (item['type'] as String).toUpperCase(),
      if (item['airDate'] == null && begin != null)
        'airDate': shanghaiDay(begin).toIso8601String().substring(0, 10),
    });
  }

  SchedulePage _today(Object? value) {
    final response = object(value);
    return SchedulePage(
      date: response['date'] as String?,
      items: objects(response['items'])
          .where((item) => number(item['subjectId']) > 0)
          .map(_scheduled)
          .toList(),
    );
  }

  @override
  Future<SchedulePage> today({
    bool refresh = false,
    void Function(SchedulePage)? onCached,
  }) async {
    final response = object(
      await _cached(
        'today:$scheduleDate',
        _melon('/v1/schedule/today'),
        refresh: refresh,
        ttl: const Duration(minutes: 15),
        onCached: onCached == null ? null : (value) => onCached(_today(value)),
      ),
    );
    return _today(response);
  }

  @override
  Future<List<ScheduleDay>> calendar({
    void Function(List<ScheduleDay>)? onCached,
  }) async {
    // Read once: midnight may pass before the answer.
    final today = scheduleDate;
    final response = object(
      await _cached(
        'week-forward:$today',
        _melon('/v1/schedule/latest?startDate=$today&dayCount=7&view=byDate'),
        ttl: const Duration(hours: 1),
        onCached: onCached == null
            ? null
            : (value) => onCached(_calendar(value, today)),
      ),
    );
    return _calendar(response, today);
  }

  @override
  Future<ScheduleWeek> week(
    String monday, {
    void Function(ScheduleWeek)? onCached,
  }) async {
    ScheduleWeek parse(Object? value) {
      final response = object(value);
      final byDate = object(response['byDate']);
      final start = DateTime.parse('${monday}T00:00:00Z');
      return ScheduleWeek(
        monday: monday,
        incomplete: intOrNull(response['incomplete']) ?? 0,
        days: [
          for (var day = 0; day < 7; day++)
            [
              for (final item in objects(
                byDate[start
                    .add(Duration(days: day))
                    .toIso8601String()
                    .substring(0, 10)],
              ))
                if (number(item['subjectId']) > 0)
                  ScheduleSlot.fromJson(_scheduled(item), item),
            ],
        ],
      );
    }

    // A week still missing details expires on the server within a minute.
    return parse(
      await _cached(
        'week:$monday',
        _melon('/v1/schedule/latest?startDate=$monday&dayCount=7&view=byDate'),
        ttl: const Duration(hours: 1),
        onCached: onCached == null ? null : (value) => onCached(parse(value)),
      ),
    );
  }

  @override
  Future<WeekHeat> weekHeat(
    String monday, {
    void Function(WeekHeat)? onCached,
  }) async {
    WeekHeat parse(Object? value) => WeekHeat.fromJson(object(value));
    // The longest the server keeps the current week's.
    return parse(
      await _cached(
        'heat:$monday',
        _melon('/v1/schedule/heat?week=$monday'),
        ttl: const Duration(minutes: 15),
        onCached: onCached == null ? null : (value) => onCached(parse(value)),
      ),
    );
  }

  List<ScheduleDay> _calendar(Object? value, String from) {
    final response = object(value);
    final byDate = object(response['byDate']);
    final start = DateTime.parse('${from}T00:00:00Z');
    final dates = List.generate(
      7,
      (index) =>
          start.add(Duration(days: index)).toIso8601String().substring(0, 10),
    );
    return [
      for (final date in dates)
        ScheduleDay(
          date: date,
          items: objects(byDate[date])
              .where((item) => number(item['subjectId']) > 0)
              .map(_scheduled)
              .toList(),
        ),
    ];
  }

  @override
  Future<CreditProfile> credit(int id, {required bool character}) async {
    if (_closed) throw StateError('番剧服务已关闭');
    return await _credits.get(
      '${character ? 'c' : 'p'}:$id',
      () => bangumi.credit(id, character: character),
    );
  }

  @override
  Future<Subject> subject(
    int id, {
    FutureOr<void> Function(Subject)? onAvailable,
    bool forPlayback = false,
  }) async {
    // A full detail holds all that playback needs.
    if (forPlayback) {
      final full = await store.get('catalog', 'detail:$id');
      final now = DateTime.now().millisecondsSinceEpoch;
      if (full != null &&
          now - number(full['savedAt']) <
              const Duration(hours: 1).inMilliseconds &&
          _serverFresh(full['value'], now)) {
        return _subject(id, full['value']);
      }
    }
    // A saved detail stays shown and is replaced whole, rather than by a
    // partial one whose sections load again.
    final response = object(
      await _cached(
        forPlayback ? 'playback-detail:$id' : 'detail:$id',
        (cached) async => (
          value: {
            'data': await _detail(
              id,
              forPlayback,
              cached == null ? onAvailable : null,
            ),
          },
          etag: null,
        ),
        ttl: const Duration(hours: 1),
        onCached: onAvailable == null
            ? null
            : (value) => onAvailable(_subject(id, value)),
      ),
    );
    return _subject(id, response);
  }

  /// Publishes each part as it arrives, with `base` pending until the base
  /// metadata does: the page shows the parts on the card it opened from. A
  /// failed part fails the detail once the others settle.
  Future<Json> _detail(
    int id,
    bool forPlayback,
    FutureOr<void> Function(Subject)? onAvailable,
  ) async {
    Json? base;
    final parts = <String, dynamic>{};
    final pending = {
      'episodes',
      'aliases',
      if (!forPlayback) ...['characters', 'staff'],
    };
    var published = Future<void>.value();
    void publish() {
      if (onAvailable == null) return;
      final value = Subject.fromJson({
        ..._subjectJson(id, {
          'data': {...?base, ...parts},
        }),
        'subjectId': id,
        '_pending': [...pending, if (base == null) 'base'],
      });
      published = published.then((_) => onAvailable(value));
    }

    Future<void> part(String name, Future<void> Function() load) async {
      await load();
      pending.remove(name);
      publish();
    }

    try {
      await Future.wait([
        bangumi.subject(id).then((value) {
          base = value;
          publish();
        }),
        part('episodes', () async {
          await for (final page in bangumi.episodes(id)) {
            // Specials arrive last: each goes where it aired, undated ones at
            // the end.
            double order(Object? value) {
              final e = object(value);
              return e['type'] != 'special'
                  ? number(e['absolute'])
                  : e['order'] == null
                  ? double.infinity
                  : number(e['order']);
            }

            parts['episodes'] = [...?parts['episodes'] as List?, ...page]
              ..sort((a, b) {
                final placed = order(a).compareTo(order(b));
                return placed != 0
                    ? placed
                    : number(object(a)['absolute'])
                          .compareTo(number(object(b)['absolute']));
              });
            publish();
          }
        }),
        // Aliases only add search terms: a Melon API outage must not leave a
        // show unplayable or its subscription unchecked. Failed, they stay
        // pending, which the resource search tells.
        () async {
          try {
            final response = await api.json(
              Uri.parse('$melonApiOrigin/v1/subjects/$id/aliases'),
            );
            parts['aliases'] = object(response)['data'];
            pending.remove('aliases');
          } on Exception catch (error) {
            appLog.ignored('读取番剧的别名', error);
          }
          publish();
        }(),
        if (!forPlayback) ...[
          part('characters', () async {
            parts['characters'] = await bangumi.characters(id);
          }),
          part('staff', () async {
            parts['staff'] = await bangumi.persons(id);
          }),
        ],
      ]);
    } finally {
      await published;
    }
    return {
      ...base!,
      ...parts,
      if (pending.isNotEmpty) '_pending': [...pending],
    };
  }

  Subject _subject(int id, Object? value) =>
      Subject.fromJson(_subjectJson(id, value));

  Json _subjectJson(int id, Object? value) {
    final data = object(object(value)['data']);
    _rememberCover(data);
    data['episodes'] = objects(data['episodes'])
        .where((e) {
          final type = e['type'];
          return type == null || type == 'main' || type == 'special';
        })
        .map((e) => {...e, 'subjectId': id, 'status': 'unwatched'})
        .toList();
    return data;
  }

  Future<void> close() async {
    _closed = true;
    await Future.wait(
      [..._coverRequests.values, ..._requests.values].map((request) async {
        try {
          await request;
        } on Object catch (_) {
          // The callers receive the failures.
        }
      }),
    );
    await _coverChanges.close();
  }
}
