import 'dart:async';
import 'dart:convert';
import 'dart:math';

import '../../core/error_message.dart';
import '../../core/json.dart';
import '../../core/network.dart';
import '../../core/store.dart';
import '../../domain/catalog.dart';
import '../../domain/collection_edit.dart';

/// A collection or progress edit Bangumi did not take; the local rows are
/// back to how they were. [userMessage] is only the reason: the caller says
/// what was being saved.
class SyncFailure implements UserFacingError {
  const SyncFailure(this.userMessage, this.cause);
  @override
  final String userMessage;
  final Object cause;

  @override
  String toString() => 'SyncFailure: $cause';
}

class TrackingRepository {
  TrackingRepository(this.store, this.account, this.catalog);
  final AppStore store;
  final Account account;
  final Catalog catalog;
  bool _closed = false;

  /// The running edit or upload of each `user:subject`; the next one waits.
  final _subjectQueues = <String, Future<void>>{};
  final _collectionRefreshes = <String, Future<void>>{};
  final _entryRefreshes = <String, Future<void>>{};
  final _entryRefreshedAt = <String, DateTime>{};

  /// Scores cleared on entering wish, keyed `user:subject`, restored on leaving it.
  final _heldScores = <String, int>{};
  final changes = StreamController<void>.broadcast();

  /// Uploads the edits a previous run left queued; those that fail stay
  /// queued for the next pull or edit of their subject.
  void start() {
    if (!_closed) {
      unawaited(
        _uploadQueued().catchError((Object _) {
          // Failed uploads remain queued for the next pull or edit.
          return;
        }),
      );
    }
  }

  String _collection(String user) => 'collection:$user';
  String _episodes(String user) => 'episodes:$user';
  Future<List<Subject>> collection() async {
    final user = account.userId;
    final items = await store.list(_collection(user));
    final watched = items.any((item) => item['watchedEpisodes'] == null)
        ? await store.watchedEpisodeCounts(_episodes(user))
        : const <int, int>{};
    return items.map((item) {
      item['watchedEpisodes'] ??=
          switch (item['subjectId']) {
            final num id => watched[id.toInt()],
            _ => null,
          } ??
          0;
      return catalog.card(item);
    }).toList();
  }

  Future<Subject> subject(
    int id, {
    void Function(Subject)? onAvailable,
    bool forPlayback = false,
  }) async {
    final user = account.userId;
    Future<void> publish(Subject detail) async {
      if (onAvailable != null) {
        onAvailable(await _withProgress(detail, user, id));
      }
    }

    // Public detail and personal progress are independent network requests.
    // A failed progress read keeps the saved progress and is retried on the
    // next visit.
    final personal = refreshEntry(id, useCache: true).catchError((Object _) {
      // Saved progress stays and will be retried on the next visit.
      return;
    });
    if (forPlayback) {
      unawaited(personal);
      return await _withProgress(
        await catalog.subject(id, forPlayback: true),
        user,
        id,
      );
    }
    final detail = await catalog.subject(id, onAvailable: publish);
    await publish(detail);
    await personal;
    return await _withProgress(detail, user, id);
  }

  /// [detail] with the saved collection entry and episode progress.
  Future<Subject> withProgress(Subject detail) =>
      _withProgress(detail, account.userId, detail.id);

  Future<Subject> _withProgress(Subject detail, String user, int id) async {
    if (user != account.userId) throw StateError('账号已经切换');
    final item = await store.get(_collection(user), '$id');
    final episodes = await _recorded(detail.episodes, user, id);
    if (user != account.userId) throw StateError('账号已经切换');
    return detail.copyWith(
      collection: item == null ? null : Subject.fromJson(item).collection,
      clearCollection: item == null,
      episodes: episodes,
    );
  }

  /// [episodes] of [subjectId] with the progress saved for [user].
  Future<List<Episode>> _recorded(
    List<Episode> episodes,
    String user,
    int subjectId,
  ) async {
    final status = {
      for (final e in await store.list(_episodes(user), subjectId: subjectId))
        e['episodeId']: e['status'],
    };
    return [
      for (final episode in episodes)
        episode.withStatus(
          status[episode.id] is String
              ? EpisodeStatus.parse(status[episode.id] as String)
              : EpisodeStatus.unwatched,
        ),
    ];
  }

  /// A collection row in the shape Bangumi pulls are stored.
  static Json _row(Subject subject) => {
    'subjectId': subject.id,
    'name': subject.name,
    'nameCn': subject.nameCn,
    'summary': subject.summary,
    'coverUrl': subject.coverUrl,
    'episodeTotal': subject.episodeTotal,
    'score': subject.score,
    'airDate': subject.airDate,
    if (subject.collectionStats.isNotEmpty)
      'collectionTotal': subject.collectionStats.values.reduce((a, b) => a + b),
    'collectedAt': DateTime.now().toUtc().toIso8601String(),
  };

  /// Saves [change] to [subjectId]'s entry. Returns the episodes it marked
  /// watched, each with the status it had, for an undo's
  /// [CollectionChange.episodes]: with [CollectionChange.completeEpisodes],
  /// the main episodes not watched yet.
  Future<Map<int, EpisodeStatus>> setCollection(
    int subjectId,
    CollectionChange change,
  ) {
    final user = account.userId;
    // The row is read in turn, after the subject's earlier edits wrote it.
    return _inOrder(user, subjectId, () async {
      final status = change.status;
      final comment = change.comment;
      final tags = change.tags;
      // What to mark, and what an undo puts back, are read from the
      // records, which a subject not opened here may lack or have stale.
      if (change.completeEpisodes) {
        await refreshEntry(subjectId, useCache: true);
      }
      final current =
          await store.get(_collection(user), '$subjectId') ??
          _row(await catalog.subject(subjectId));
      if (_closed || user != account.userId) throw StateError('账号已经切换');
      final score = _scoreToSend(user, subjectId, change, current);
      final fields = {
        'type': ?status?.remoteValue,
        'rate': ?score,
        'tags': ?tags,
        'comment': ?comment,
      };
      final marked = change.completeEpisodes
          ? await _unwatchedMain(user, subjectId)
          : const <int, EpisodeStatus>{};
      final episodes = <EpisodeStatus, List<int>>{};
      for (final MapEntry(:key, :value) in {
        for (final id in marked.keys) id: EpisodeStatus.watched,
        ...change.episodes,
      }.entries) {
        (episodes[value] ??= []).add(key);
      }
      if (fields.isEmpty && episodes.isEmpty) return marked;
      await _apply(
        user,
        subjectId,
        [
          (_collection(user), '$subjectId'),
          for (final ids in episodes.values)
            for (final id in ids) (_episodes(user), '$id'),
        ],
        () async => [
          if (fields.isNotEmpty)
            await store.mutate(
              (_collection(user), '$subjectId'),
              {
                'subjectId': subjectId,
                'status': ?status?.key,
                'userScore': ?score,
                'collectionTags': ?tags,
                'comment': ?comment,
              },
              (
                account: user,
                entity: 'subject:$subjectId',
                body: {
                  'kind': 'subject',
                  'subjectId': subjectId,
                  'fields': fields,
                },
              ),
              defaults: {...current, 'status': current['status'] ?? 'wish'},
              initialMutation: const {
                'fields': {'type': 1},
              },
            ),
          for (final MapEntry(key: mark, value: ids) in episodes.entries)
            await store.markEpisodes(
              _episodes(user),
              _collection(user),
              user,
              subjectId,
              ids,
              status: mark.key,
            ),
        ],
      );
      return marked;
    });
  }

  /// The score [change] sends for the subject, whose saved row is
  /// [current]: entering wish holds the score to clear it.
  int? _scoreToSend(
    String user,
    int subjectId,
    CollectionChange change,
    Json current,
  ) {
    final status = change.status;
    final score = change.score;
    if ((status?.key ?? current['status'] ?? 'wish') == 'wish') {
      if (status == CollectionStatus.wish && number(current['userScore']) > 0) {
        _heldScores['$user:$subjectId'] = number(current['userScore']).toInt();
        return 0;
      }
      return score;
    }
    if (score != null) {
      _heldScores.remove('$user:$subjectId');
      return score;
    }
    if (current['status'] == 'wish') {
      // Leaving wish restores the score Bangumi made us clear on entering it.
      return _heldScores.remove('$user:$subjectId');
    }
    return null;
  }

  /// The main episodes of [subjectId] not watched, each with its status.
  Future<Map<int, EpisodeStatus>> _unwatchedMain(
    String user,
    int subjectId,
  ) async {
    final detail = await catalog.subject(subjectId);
    final episodes = await _recorded(
      detail.episodes.where((e) => e.main && e.id > 0).toList(),
      user,
      subjectId,
    );
    if (_closed || user != account.userId) throw StateError('账号已经切换');
    return {
      for (final e in episodes)
        if (!e.watched) e.id: e.status,
    };
  }

  Future<void> setEpisode(
    int subjectId,
    int episodeId,
    EpisodeStatus status,
  ) async {
    if (_closed) throw StateError('收藏服务已关闭');
    final user = account.userId;
    await _commit(
      user,
      subjectId,
      [(_episodes(user), '$episodeId'), (_collection(user), '$subjectId')],
      () async => [
        await store.mutate(
          (_episodes(user), '$episodeId'),
          {
            'subjectId': subjectId,
            'episodeId': episodeId,
            'status': status.key,
          },
          (
            account: user,
            entity: 'episode:$episodeId',
            body: {
              'kind': 'episode',
              'subjectId': subjectId,
              'episodeId': episodeId,
              'status': status.key,
            },
          ),
          episodeCollectionScope: _collection(user),
        ),
      ],
    );
  }

  /// Marks several episodes at once using Bangumi's batch endpoint.
  Future<void> setEpisodes(
    int subjectId,
    List<int> episodeIds,
    EpisodeStatus status,
  ) async {
    if (episodeIds.isEmpty) return;
    if (episodeIds.length == 1) {
      await setEpisode(subjectId, episodeIds.single, status);
      return;
    }
    if (_closed) throw StateError('收藏服务已关闭');
    final user = account.userId;
    await _commit(
      user,
      subjectId,
      [
        for (final id in episodeIds) (_episodes(user), '$id'),
        (_collection(user), '$subjectId'),
      ],
      () async => [
        await store.markEpisodes(
          _episodes(user),
          _collection(user),
          user,
          subjectId,
          episodeIds,
          status: status.key,
        ),
      ],
    );
  }

  /// Runs [task] after the earlier edits and uploads of [subjectId].
  Future<T> _inOrder<T>(String user, int subjectId, Future<T> Function() task) {
    final key = '$user:$subjectId';
    final result = (_subjectQueues[key] ?? Future.value()).then((_) => task());
    // The caller gets [result]'s error; the queue only waits for it.
    final settled = result.then<void>(
      (_) {
        // Queue waits for completion only.
        return;
      },
      onError: (Object _, StackTrace _) {
        // Caller receives [result]'s error.
        return;
      },
    );
    _subjectQueues[key] = settled;
    unawaited(
      settled.then((_) {
        if (identical(_subjectQueues[key], settled)) {
          unawaited(_subjectQueues.remove(key));
        }
      }),
    );
    return result;
  }

  /// Writes an edit locally so it shows at once, then sends it to Bangumi,
  /// after the subject's earlier edits. When sending fails the [touched]
  /// rows go back to how they were and a [SyncFailure] names why. [write]
  /// returns the queued sequences.
  Future<void> _commit(
    String user,
    int subjectId,
    List<(String, String)> touched,
    Future<List<int?>> Function() write,
  ) => _inOrder(user, subjectId, () => _apply(user, subjectId, touched, write));

  /// [_commit] for a task already running in the subject's turn.
  Future<void> _apply(
    String user,
    int subjectId,
    List<(String, String)> touched,
    Future<List<int?>> Function() write,
  ) async {
    if (_closed || user != account.userId) throw StateError('账号已经切换');
    if (user == 'local') {
      await write();
      _changed();
      return;
    }
    DocumentSnapshot? before;
    var sequences = <int>[];
    try {
      // The edit is the user's own: ask the keychain even if it was refused.
      if (account.needsAuthorization) await account.unlock();
      // Older edits of this subject go first, or they would undo this one.
      await _upload(user, subjectId);
      before = await store.snapshot(touched);
      sequences = (await write()).nonNulls.toList();
      _changed();
      for (final row in await store.pending(user)) {
        final sequence = row['sequence'] as int;
        if (!sequences.contains(sequence)) continue;
        await _send(object(row['body']));
        await store.acknowledge(sequence);
      }
    } on Object catch (e, stackTrace) {
      if (before != null) {
        await store.restore(before, sequences);
        // A partly sent edit leaves Bangumi ahead of the restored rows.
        unawaited(
          refreshEntry(subjectId).catchError((Object _) {
            // Best-effort refresh after restoring local rows.
            return;
          }),
        );
      }
      // The account may have just turned out locked or expired.
      _changed();
      Error.throwWithStackTrace(SyncFailure(_failure(e), e), stackTrace);
    }
  }

  String _failure(Object error) => error is ApiException && error.status == 400
      ? 'Bangumi 没有接受这次修改'
      : errorMessage(error);

  /// Sends one queued edit to Bangumi.
  Future<void> _send(Json input) async {
    if (input['kind'] == 'subject') {
      await account.request(
        '/v0/users/-/collections/${input['subjectId']}',
        method: 'POST',
        body: collectionMutationFields(input),
      );
    } else if (input['kind'] == 'episodes') {
      final status = EpisodeStatus.parse('${input['status'] ?? 'watched'}');
      await account.request(
        '/v0/users/-/collections/${input['subjectId']}/episodes',
        method: 'PATCH',
        body: {'episode_id': input['episodeIds'], 'type': status.remoteValue},
      );
    } else {
      await account.request(
        '/v0/users/-/collections/-/episodes/${input['episodeId']}',
        method: 'PUT',
        body: {'type': EpisodeStatus.parse('${input['status']}').remoteValue},
      );
    }
  }

  /// Sends the queued edits of [subjectId], left by a run that closed or
  /// lost its connection mid-send. Bangumi rejecting one drops it and pulls
  /// the subject back; other failures keep them queued.
  Future<void> _upload(String user, int subjectId) async {
    final rows = [
      for (final row in await store.pending(user))
        if (object(row['body'])['subjectId'] == subjectId) row,
    ];
    if (rows.isEmpty) return;
    // Bangumi requires a subject collection before accepting episode edits.
    rows.sort((a, b) {
      final aEpisode = object(a['body'])['kind'] == 'subject' ? 0 : 1;
      final bEpisode = object(b['body'])['kind'] == 'subject' ? 0 : 1;
      final kind = aEpisode.compareTo(bEpisode);
      return kind != 0
          ? kind
          : (a['sequence'] as int).compareTo(b['sequence'] as int);
    });
    var rejected = false;
    for (final row in rows) {
      if (_closed || user != account.userId) throw StateError('账号已经切换');
      try {
        await _send(object(row['body']));
      } on ApiException catch (e) {
        if (e.status != 400 && e.status != 404) rethrow;
        rejected = true;
      }
      await store.acknowledge(row['sequence'] as int);
    }
    if (rejected) await refreshEntry(subjectId);
  }

  /// Uploads every queued edit of the current account, subject by subject.
  Future<void> _uploadQueued() async {
    final user = account.userId;
    if (user == 'local' || _closed) return;
    final subjects = {
      for (final row in await store.pending(user))
        number(object(row['body'])['subjectId']).toInt(),
    };
    for (final id in subjects) {
      await _inOrder(user, id, () => _upload(user, id));
    }
  }

  Future<void> refresh() {
    final user = account.userId;
    return _collectionRefreshes.putIfAbsent(user, () async {
      try {
        await _refreshCollection();
      } finally {
        unawaited(_collectionRefreshes.remove(user));
      }
    });
  }

  /// A Bangumi collection entry in the shape the collection is stored.
  static Json _remoteRow(Json row) {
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

  Future<void> _refreshCollection() async {
    if (account.profile == null) return;
    final requestedAt = DateTime.now().millisecondsSinceEpoch;
    final user = account.userId;
    final username = Uri.encodeComponent('${account.profile!.username}');
    final remote = <String, Json>{};
    // Keep pending episode counts even if the outbox finishes during the pull.
    final requestMutations = await store.pending(user);
    final pendingFields = <String, Set<String>>{};
    for (final row in requestMutations) {
      final body = object(row['body']);
      if (body['kind'] == 'subject') {
        pendingFields
            .putIfAbsent('${body['subjectId']}', () => {})
            .addAll(collectionMutationFields(body).keys);
      }
    }
    final pendingEpisodeSubjects = requestMutations
        .map((row) => object(row['body']))
        .where(
          (body) => body['kind'] == 'episode' || body['kind'] == 'episodes',
        )
        .map((body) => '${body['subjectId']}')
        .toSet();
    // The pull replaces the saved collection, so it must hold every entry:
    // a page cut short, or a collection that changed between pages and
    // shifted entries past one, would drop shows until the next pull.
    final seen = <Object?>{};
    const pageSize = 50;
    Future<Json> fetchPage(int offset) async => object(
      await account.request(
        '/v0/users/$username/collections?subject_type=2&limit=$pageSize&offset=$offset',
      ),
    );
    if (user != account.userId || _closed) return;
    final first = await fetchPage(0);
    final total = first['total'];
    if (total is! int || total < 0) {
      throw const FormatException('收藏列表未完整接收，请稍后再试');
    }
    final pages = [first, ...await _laterPages(total, pageSize, fetchPage)];
    if (user != account.userId || _closed) return;
    var received = 0;
    for (final response in pages) {
      if (response['total'] != total) {
        throw const FormatException('收藏列表未完整接收，请稍后再试');
      }
      final rows = objects(response['data']);
      for (final row in rows) {
        seen.add(row['subject_id']);
        if (number(row['type']) == 0) continue;
        remote['${row['subject_id']}'] = _remoteRow(row);
      }
      received += rows.length;
    }
    if (received != total || seen.length != total) {
      throw const FormatException('收藏列表未完整接收，请稍后再试');
    }
    if (user != account.userId || _closed) return;
    _entryRefreshedAt.removeWhere((k, _) => !k.startsWith('$user:'));
    await store.mergeRemoteSubjects(
      _collection(user),
      remote,
      (account: user, requestedAt: requestedAt),
      replace: true,
      preserveEpisodeCounts: pendingEpisodeSubjects,
      preserveFields: pendingFields,
    );
    _changed();
    // Edits left queued by an earlier run go up once Bangumi answers again.
    await _uploadQueued().catchError((Object _) {
      // Failed uploads stay queued for the next pull or edit.
      return;
    });
  }

  /// Pulls the collection entry and episode progress of [subjectId]; with
  /// [useCache], not again within a minute.
  Future<void> refreshEntry(int subjectId, {bool useCache = false}) async {
    if (account.profile == null) return;
    final user = account.userId;
    final key = '$user:$subjectId';
    final active = _entryRefreshes[key];
    if (active != null) {
      await active;
      return;
    }
    final refreshedAt = _entryRefreshedAt[key];
    if (useCache &&
        refreshedAt != null &&
        DateTime.now().difference(refreshedAt) < const Duration(minutes: 1)) {
      return;
    }
    final request = Future.wait([
      _refreshEpisodes(subjectId, user),
      _refreshCollected(subjectId, user),
    ]);
    _entryRefreshes[key] = request;
    try {
      await request;
      if (!_closed && user == account.userId) {
        _entryRefreshedAt.remove(key);
        if (_entryRefreshedAt.length >= 256) {
          _entryRefreshedAt.remove(_entryRefreshedAt.keys.first);
        }
        _entryRefreshedAt[key] = DateTime.now();
      }
    } finally {
      unawaited(_entryRefreshes.remove(key));
    }
  }

  /// Pulls the progress of those [subjectIds] in the collection.
  Future<void> refreshProgress(Iterable<int> subjectIds) async {
    final user = account.userId;
    await Future.wait([
      for (final id in subjectIds)
        () async {
          if (await store.get(_collection(user), '$id') != null) {
            await refreshEntry(id, useCache: true);
          }
        }(),
    ]);
  }

  /// How [subjectId] is collected as saved here; null outside the collection.
  Future<CollectionStatus?> collectionStatus(int subjectId) async {
    final row = await store.get(_collection(account.userId), '$subjectId');
    return row == null ? null : CollectionStatus.tryParse(row['status']);
  }

  /// Whether the recorded progress still leaves [episodeId] of [subject] to
  /// watch: the subject is collected, neither completed nor dropped, and
  /// neither the episode, a special too, nor a main episode broadcast after
  /// it is watched ([Subject.watchedIds]).
  Future<bool> leavesUnwatched(Subject subject, int episodeId) async {
    final user = account.userId;
    final row = await store.get(_collection(user), '${subject.id}');
    if (row == null) return false;
    final status = CollectionStatus.tryParse(row['status']);
    if (status == CollectionStatus.completed ||
        status == CollectionStatus.dropped) {
      return false;
    }
    final index = subject.episodes.indexWhere((e) => e.id == episodeId);
    if (index < 0) return false;
    final watched = subject
        .copyWith(episodes: await _recorded(subject.episodes, user, subject.id))
        .watchedIds(number(row['watchedEpisodes']).toInt());
    return !subject.episodes
        .skip(index)
        .any((e) => (e.main || e.id == episodeId) && watched.contains(e.id));
  }

  /// Pulls whether and how [subjectId] is collected; an unchanged entry
  /// writes nothing.
  Future<void> _refreshCollected(int subjectId, String user) async {
    final requestedAt = DateTime.now().millisecondsSinceEpoch;
    final username = Uri.encodeComponent('${account.profile!.username}');
    Json? row;
    try {
      row = object(
        await account.request('/v0/users/$username/collections/$subjectId'),
      );
    } on ApiException catch (e) {
      if (e.status != 404) rethrow;
    }
    if (user != account.userId || _closed) return;
    final local = await store.get(_collection(user), '$subjectId');
    if (row == null || number(row['type']) == 0) {
      if (local == null) return;
      await store.removeUnchanged(
        _collection(user),
        '$subjectId',
        account: user,
        entity: 'subject:$subjectId',
        requestedAt: requestedAt,
      );
    } else {
      final remote = _remoteRow(row);
      if (local != null &&
          remote.entries.every(
            (e) => jsonEncode(e.value) == jsonEncode(local[e.key]),
          )) {
        return;
      }
      await store.mergeRemoteSubjects(
        _collection(user),
        {'$subjectId': remote},
        (account: user, requestedAt: requestedAt),
      );
    }
    _changed();
  }

  Future<void> _refreshEpisodes(int subjectId, String user) async {
    final requestedAt = DateTime.now().millisecondsSinceEpoch;
    final preserveEntities = await _pendingEpisodeEntities(user, subjectId);
    const pageSize = 100;
    Future<Json> fetchPage(int offset) async => object(
      await account.request(
        '/v0/users/-/collections/$subjectId/episodes?limit=$pageSize&offset=$offset',
      ),
    );
    final first = await fetchPage(0);
    if (user != account.userId || _closed) return;
    final total = first['total'];
    if (total is! int || total < 0) {
      throw const FormatException('章节列表未完整接收，请稍后再试');
    }
    final pages = [first, ...await _laterPages(total, pageSize, fetchPage)];
    if (user != account.userId || _closed) return;
    final remote = _parseEpisodePages(subjectId, pages, total);
    await store.mergeRemoteEpisodes(
      _episodes(user),
      remote,
      (account: user, requestedAt: requestedAt),
      collectionScope: _collection(user),
      subjectId: subjectId,
      preserveEntities: preserveEntities,
    );
    _changed();
  }

  Future<Set<String>> _pendingEpisodeEntities(
    String user,
    int subjectId,
  ) async {
    final preserveEntities = <String>{};
    for (final row in await store.pending(user)) {
      final body = object(row['body']);
      if (body['subjectId'] != subjectId) continue;
      if (body['kind'] == 'episode') {
        preserveEntities.add('episode:${body['episodeId']}');
      } else if (body['kind'] == 'episodes') {
        for (final id in body['episodeIds'] as List? ?? []) {
          preserveEntities.add('episode:$id');
        }
      }
    }
    return preserveEntities;
  }

  static Map<String, Json> _parseEpisodePages(
    int subjectId,
    List<Json> pages,
    int total,
  ) {
    final remote = <String, Json>{};
    var received = 0;
    for (final response in pages) {
      if (response['total'] != total) {
        throw const FormatException('章节列表未完整接收，请稍后再试');
      }
      final rows = objects(response['data']);
      for (final row in rows) {
        final id = object(row['episode'])['id'];
        final value = number(row['type']).toInt();
        final status =
            EpisodeStatus.values
                .where((s) => s.remoteValue == value)
                .firstOrNull ??
            EpisodeStatus.unwatched;
        remote['$id'] = {
          'subjectId': subjectId,
          'episodeId': id,
          'status': status.key,
        };
      }
      received += rows.length;
    }
    if (received != total || remote.length != total) {
      throw const FormatException('章节列表未完整接收，请稍后再试');
    }
    return remote;
  }

  /// The pages after the first, in order, a few at a time: Bangumi limits
  /// how fast an account may ask.
  static Future<List<Json>> _laterPages(
    int total,
    int pageSize,
    Future<Json> Function(int offset) fetch,
  ) async {
    final offsets = [
      for (var offset = pageSize; offset < total; offset += pageSize) offset,
    ];
    final pages = List<Json?>.filled(offsets.length, null);
    var next = 0;
    // One page failing fails the whole list: the others ask for no more.
    var failed = false;
    Future<void> worker() async {
      while (!failed && next < offsets.length) {
        final index = next++;
        try {
          pages[index] = await fetch(offsets[index]);
        } on Object {
          failed = true;
          rethrow;
        }
      }
    }

    await Future.wait([
      for (var i = 0; i < min(4, offsets.length); i++) worker(),
    ]);
    return [for (final page in pages) page!];
  }

  void _changed() {
    if (!_closed) changes.add(null);
  }

  Future<void> close() async {
    _closed = true;
    await Future.wait(
      [
        ..._subjectQueues.values,
        ..._collectionRefreshes.values,
        ..._entryRefreshes.values,
      ].map((request) async {
        try {
          await request;
        } on Object catch (_) {
          // The caller owns error reporting.
        }
      }),
    );
    await changes.close();
  }
}
