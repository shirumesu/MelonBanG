import 'dart:math';

import '../../core/json.dart';
import '../../core/network.dart';
import '../../domain/catalog.dart';
import '../../domain/remote_collection.dart';
import 'account.dart';
import 'next_shapes.dart';
import 'paging.dart';
import 'servers.dart';

class BangumiCollection implements RemoteCollection {
  BangumiCollection(this.account);
  final AccountRepository account;
  BangumiServers get _servers => account.servers;

  Future<dynamic> _send(
    BangumiCall call,
    String path, {
    String method = 'GET',
    Json? body,
    Repeat? repeat,
  }) => call.send(
    path,
    (uri, cancel) => account.request(
      uri,
      method: method,
      body: body,
      repeat: repeat,
      cancel: cancel,
    ),
  );

  String get _user =>
      '/v0/users/${Uri.encodeComponent('${account.profile!.username}')}';

  @override
  Future<({Map<String, Json> entries, bool complete})> entries() =>
      _servers.read(
        api: (call) async {
          final rows = await everyRow(
            50,
            (offset) => _send(
              call,
              '$_user/collections?subject_type=2&limit=50&offset=$offset',
            ),
            whole: '收藏列表',
          );
          _checkDistinct(rows.map((row) => row['subject_id']), '收藏列表');
          return (entries: _entries(rows), complete: true);
        },
        // It leaves out what it hides, such as merged and some NSFW subjects.
        next: (call) async {
          final rows = await everyRow(
            100,
            (offset) => _send(
              call,
              '/p1/collections/subjects?subjectType=2&limit=100&offset=$offset',
            ),
          );
          return (
            entries: _entries(rows.map(collectedFromNext).nonNulls),
            complete: false,
          );
        },
      );

  @override
  Future<Json?> entry(int subjectId) async {
    final row = await _servers.read(
      api: (call) async {
        try {
          return object(await _send(call, '$_user/collections/$subjectId'));
        } on ApiException catch (e) {
          if (e.status != 404) rethrow;
          return null;
        }
      },
      next: (call) async => collectedFromNext(
        object(await _send(call, '/p1/subjects/$subjectId')),
      ),
    );
    return row == null ? null : _entries([row]).values.firstOrNull;
  }

  @override
  Future<Map<int, EpisodeStatus>> progress(int subjectId) => _servers.read(
    api: (call) async {
      final rows = await everyRow(
        100,
        (offset) => _send(
          call,
          '/v0/users/-/collections/$subjectId/episodes?limit=100&offset=$offset',
        ),
        whole: '章节列表',
      );
      return _statuses([
        for (final row in rows) (object(row['episode'])['id'], row['type']),
      ]);
    },
    next: (call) async => _statuses([
      for (final episode in await _episodesOnNext(call, subjectId))
        (episode['id'], object(episode['collection'])['status']),
    ]),
  );

  /// The episodes of [subjectId], each with the user's status of it.
  Future<List<Json>> _episodesOnNext(BangumiCall call, int subjectId) =>
      everyRow(
        1000,
        (offset) => _send(
          call,
          '/p1/subjects/$subjectId/episodes?limit=1000&offset=$offset',
        ),
        whole: '章节列表',
      );

  static Map<int, EpisodeStatus> _statuses(List<(Object?, Object?)> rows) {
    _checkDistinct(rows.map((row) => row.$1), '章节列表');
    return {
      for (final (id, type) in rows)
        number(id).toInt(): EpisodeStatus.fromRemote(number(type).toInt()),
    };
  }

  /// Entries that shifted from one page to the next while it was read come
  /// twice, and others not at all.
  static void _checkDistinct(Iterable<Object?> ids, String list) {
    if (ids.toSet().length != ids.length) {
      throw FormatException('$list未完整接收，请稍后再试');
    }
  }

  static Map<String, Json> _entries(Iterable<Json> rows) => {
    for (final row in rows)
      if (number(row['type']) != 0) '${row['subject_id']}': _entry(row),
  };

  static Json _entry(Json row) {
    final s = object(row['subject']);
    return {
      'subjectId': row['subject_id'],
      'name': s['name'],
      'nameCn': s['name_cn'],
      'summary': s['short_summary'],
      'coverUrl': [
        for (final size in ['common', 'large', 'medium', 'small'])
          coverAddress(object(s['images'])[size]),
      ].whereType<String>().firstOrNull,
      'episodeTotal': s['eps'] ?? s['total_episodes'],
      'score': s['score'],
      'airDate': s['date'],
      'collectionTotal': s['collection_total'],
      'collectedAt': row['updated_at'],
      'status': CollectionStatus.fromRemote(number(row['type']).toInt()).key,
      'userScore': row['rate'],
      'collectionTags': row['tags'] is List ? row['tags'] : const <String>[],
      'comment': row['comment'] ?? '',
      'watchedEpisodes': row['ep_status'],
    };
  }

  // The second try of a write that api.bgm.tv did not answer is
  // next.bgm.tv's: hence no repeat there.

  @override
  Future<void> save(int subjectId, Json fields) => _servers.write(
    api: (call) => _send(
      call,
      '/v0/users/-/collections/$subjectId',
      method: 'POST',
      body: fields,
      repeat: Repeat.never,
    ),
    next: (call) => _send(
      call,
      '/p1/collections/subjects/$subjectId',
      method: 'PUT',
      body: fields,
    ),
  );

  @override
  Future<void> mark(
    int subjectId,
    List<int> episodeIds,
    EpisodeStatus status,
  ) => _servers.write(
    api: (call) => switch (episodeIds) {
      [final id] => _send(
        call,
        '/v0/users/-/collections/-/episodes/$id',
        method: 'PUT',
        body: {'type': status.remoteValue},
        repeat: Repeat.never,
      ),
      _ => _send(
        call,
        '/v0/users/-/collections/$subjectId/episodes',
        method: 'PATCH',
        body: {'episode_id': episodeIds, 'type': status.remoteValue},
        repeat: Repeat.never,
      ),
    },
    next: (call) => _markOnNext(call, subjectId, episodeIds.toSet(), status),
  );

  /// How many episodes next.bgm.tv lets a user mark in five minutes.
  static const _marksOnNext = 10;

  /// next.bgm.tv marks one episode, or every main one up to an episode as
  /// watched: several are marked that way when it comes to the same, and
  /// else one by one.
  Future<void> _markOnNext(
    BangumiCall call,
    int subjectId,
    Set<int> ids,
    EpisodeStatus status,
  ) async {
    Future<void> mark(Object? id, Json body) => _send(
      call,
      '/p1/collections/episodes/$id',
      method: 'PATCH',
      body: body,
      repeat: Repeat.inTurn,
    );
    if (ids.length == 1) {
      return await mark(ids.single, {'type': status.remoteValue});
    }
    final episodes = await _episodesOnNext(call, subjectId);
    bool chosen(Json episode) => ids.contains(intOrNull(episode['id']));
    bool isSet(Json episode) =>
        number(object(episode['collection'])['status']) == status.remoteValue;
    final changed = [
      for (final episode in episodes)
        if (chosen(episode) && !isSet(episode)) episode,
    ];
    if (changed.isEmpty) return;
    if (status == EpisodeStatus.watched) {
      final last = changed
          .map((episode) => number(episode['sort']))
          .reduce(max);
      final run = [
        for (final episode in episodes)
          if (number(episode['type']) == 0 && number(episode['sort']) <= last)
            episode,
      ];
      if (changed.every(run.contains) &&
          run.every((e) => chosen(e) || isSet(e))) {
        final end = run.firstWhere((e) => number(e['sort']) == last);
        return await mark(end['id'], {'batch': true});
      }
    }
    if (changed.length > _marksOnNext) {
      throw ApiException(429, BangumiServer.next.host);
    }
    for (final episode in changed) {
      await mark(episode['id'], {'type': status.remoteValue});
    }
  }
}
