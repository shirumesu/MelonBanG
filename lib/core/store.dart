import 'dart:convert';
import 'dart:math';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../domain/collection_edit.dart';
import 'json.dart';

/// Stored rows keyed by scope and id, null where a row was absent.
typedef DocumentSnapshot = Map<(String, String), Map<String, Object?>?>;

/// A pull of `account`'s rows sent at `requestedAt` (milliseconds since the
/// epoch): rows changed locally since then keep their local values.
typedef RemotePull = ({String account, int requestedAt});

/// An edit of `account`'s `entity` queued to sync as `body`.
typedef QueuedEdit = ({String account, String entity, Json body});

/// [values] in runs short enough for one `IN (…)`, each after its
/// placeholders.
Iterable<(String, List<String>)> inSlices(Iterable<String> values) sync* {
  const length = 400;
  final all = values.toList();
  for (var start = 0; start < all.length; start += length) {
    final slice = all.sublist(start, min(start + length, all.length));
    yield (List.filled(slice.length, '?').join(','), slice);
  }
}

/// The app's SQLite database: JSON documents by scope and id, the queue of
/// collection edits waiting to sync, and the image cache.
class AppStore {
  AppStore._(this.database);

  /// The database's name in the data folder.
  static const fileName = 'melonbang.sqlite';
  final Database database;
  static bool _closeBound = false;
  static Future<AppStore> open(String path) async {
    sqfliteFfiInit();
    // Dart binds each native SQLite call on its first use by opening the
    // library file again. A bundle replaced while the app runs (a rebuild,
    // an upgrade in place) then loads a second, uninitialized SQLite, and
    // closing the database through it at quit crashes; bind close once.
    if (!_closeBound) {
      _closeBound = true;
      await (await databaseFactoryFfi.openDatabase(inMemoryDatabasePath))
          .close();
    }
    return AppStore._(
      await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 6,
          onConfigure: _configure,
          onCreate: (db, _) async {
            await db.execute(
              'CREATE TABLE documents (scope TEXT NOT NULL, id TEXT NOT NULL, body TEXT NOT NULL, updated INTEGER NOT NULL, PRIMARY KEY(scope,id))',
            );
            await db.execute(
              'CREATE TABLE mutations (sequence INTEGER PRIMARY KEY AUTOINCREMENT, account TEXT NOT NULL, entity TEXT NOT NULL, body TEXT NOT NULL)',
            );
            await _createIndexes(db);
            await _createImageCache(db);
          },
          onUpgrade: _upgrade,
        ),
      ),
    );
  }

  static Future<void> _configure(Database db) async {
    await db.rawQuery('PRAGMA journal_mode = WAL');
    await db.execute('PRAGMA synchronous = NORMAL');
    await db.execute('PRAGMA temp_store = MEMORY');
    await db.execute('PRAGMA cache_size = -8000');
    await db.execute('PRAGMA busy_timeout = 5000');
  }

  static Future<void> _upgrade(Database db, int oldVersion, int _) async {
    if (oldVersion < 6) {
      await _createImageAccessTable(db);
      await db.execute(
        'INSERT OR REPLACE INTO cached_image_access (url, accessed, size, verified) '
        'SELECT url, accessed, length(bytes), 0 FROM cached_images',
      );
      await db.execute('DROP INDEX IF EXISTS cached_images_accessed');
      await db.execute(
        r"CREATE INDEX IF NOT EXISTS documents_watched ON documents(scope, json_extract(body, '$.subjectId')) WHERE json_extract(body, '$.status') = 'watched'",
      );
    }
  }

  static Future<void> _createImageCache(Database db) async {
    await db.execute(
      'CREATE TABLE cached_images (url TEXT PRIMARY KEY, bytes BLOB NOT NULL, saved INTEGER NOT NULL, accessed INTEGER NOT NULL DEFAULT 0)',
    );
    await db.execute(
      'CREATE INDEX cached_images_saved ON cached_images(saved)',
    );
    await _createImageAccessTable(db);
  }

  static Future<void> _createImageAccessTable(Database db) async {
    await db.execute(
      'CREATE TABLE IF NOT EXISTS cached_image_access (url TEXT PRIMARY KEY, accessed INTEGER NOT NULL, size INTEGER NOT NULL DEFAULT 0, verified INTEGER NOT NULL DEFAULT 0)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS cached_image_access_recent ON cached_image_access(accessed DESC, url, size)',
    );
  }

  static Future<void> _createIndexes(Database db) async {
    await db.execute(
      'CREATE INDEX documents_recent ON documents(scope, updated DESC, id ASC)',
    );
    await db.execute(
      r"CREATE INDEX documents_subject ON documents(scope, json_extract(body, '$.subjectId'))",
    );
    await db.execute(
      r"CREATE INDEX documents_watched ON documents(scope, json_extract(body, '$.subjectId')) WHERE json_extract(body, '$.status') = 'watched'",
    );
    await db.execute(
      'CREATE INDEX mutations_account ON mutations(account, sequence)',
    );
    await db.execute(
      'CREATE INDEX mutations_entity ON mutations(account, entity, sequence)',
    );
  }

  Future<Json?> get(String scope, String id) async {
    final rows = await database.query(
      'documents',
      columns: ['body'],
      where: 'scope=? AND id=?',
      whereArgs: [scope, id],
    );
    return rows.isEmpty
        ? null
        : object(jsonDecode(rows.first['body']! as String));
  }

  Future<List<Json>> list(
    String scope, {
    int? subjectId,
    String? idPrefix,
    int? limit,
    int offset = 0,
    bool ordered = true,
  }) async => (await entries(
    scope,
    subjectId: subjectId,
    idPrefix: idPrefix,
    limit: limit,
    offset: offset,
    ordered: ordered,
  )).values.toList();

  Future<Map<String, Json>> entries(
    String scope, {
    int? subjectId,
    String? idPrefix,
    int? limit,
    int offset = 0,
    bool ordered = true,
  }) async {
    final clauses = ['scope=?'];
    final arguments = <Object?>[scope];
    if (subjectId != null) {
      clauses.add(r"json_extract(body, '$.subjectId')=?");
      arguments.add(subjectId);
    }
    if (idPrefix != null) {
      clauses.add('id>=? AND id<?');
      arguments.addAll([idPrefix, '$idPrefix\uffff']);
    }
    return {
      for (final row in await database.query(
        'documents',
        columns: ['id', 'body'],
        where: clauses.join(' AND '),
        whereArgs: arguments,
        orderBy: ordered ? 'updated DESC, id ASC' : null,
        limit: limit,
        offset: offset,
      ))
        row['id']! as String: object(jsonDecode(row['body']! as String)),
    };
  }

  /// Documents of [scope] paired with when each last changed, in one query.
  Future<Map<String, ({Json body, DateTime updated})>> entriesWithUpdated(
    String scope,
  ) async => {
    for (final row in await database.query(
      'documents',
      columns: ['id', 'body', 'updated'],
      where: 'scope=?',
      whereArgs: [scope],
    ))
      row['id']! as String: (
        body: object(jsonDecode(row['body']! as String)),
        updated: DateTime.fromMillisecondsSinceEpoch(row['updated']! as int),
      ),
  };

  /// When each document of [scope] last changed, most recent first.
  Future<Map<String, DateTime>> updatedAt(String scope) async => {
    for (final row in await database.query(
      'documents',
      columns: ['id', 'updated'],
      where: 'scope=?',
      whereArgs: [scope],
      orderBy: 'updated DESC, id ASC',
    ))
      row['id']! as String: DateTime.fromMillisecondsSinceEpoch(
        row['updated']! as int,
      ),
  };

  Future<Map<int, int>> watchedEpisodeCounts(String scope) async => {
    for (final row in await database.rawQuery(
      r"SELECT json_extract(body, '$.subjectId') AS subject, COUNT(*) AS count "
      r"FROM documents WHERE scope=? AND json_extract(body, '$.status')='watched' "
      r"GROUP BY json_extract(body, '$.subjectId')",
      [scope],
    ))
      if (row['subject'] is int) row['subject']! as int: row['count']! as int,
  };

  Future<void> putAll(String scope, Map<String, Json> values) async {
    if (values.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await database.transaction((tx) async {
      final batch = tx.batch();
      for (final entry in values.entries) {
        batch.insert('documents', {
          'scope': scope,
          'id': entry.key,
          'body': jsonEncode(entry.value),
          'updated': now,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await batch.commit(noResult: true);
    });
  }

  /// Saves [body]; [updated] keeps a change's own time, such as one made
  /// on another device, where order by time matters.
  Future<void> put(
    String scope,
    String id,
    Json body, {
    DateTime? updated,
  }) async {
    await database.insert('documents', {
      'scope': scope,
      'id': id,
      'body': jsonEncode(body),
      'updated': (updated ?? DateTime.now()).millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> remove(String scope, String id) async {
    await database.delete(
      'documents',
      where: 'scope=? AND id=?',
      whereArgs: [scope, id],
    );
  }

  /// How many documents [scopes] hold and what they take, a scope ending in
  /// `*` standing for all that start with it; only those last changed before
  /// [before], when given.
  Future<({int count, int bytes})> usage(
    Iterable<String> scopes, {
    DateTime? before,
  }) async {
    final (where, arguments) = _within(scopes, before);
    final row = (await database.rawQuery(
      'SELECT COUNT(*) AS count, '
      'COALESCE(SUM(length(CAST(body AS BLOB))),0) AS bytes '
      'FROM documents WHERE $where',
      arguments,
    )).single;
    return (count: row['count']! as int, bytes: row['bytes']! as int);
  }

  /// Removes what [usage] counts.
  Future<void> clear(Iterable<String> scopes, {DateTime? before}) async {
    final (where, arguments) = _within(scopes, before);
    await database.delete('documents', where: where, whereArgs: arguments);
  }

  static (String, List<Object?>) _within(
    Iterable<String> scopes,
    DateTime? before,
  ) => (
    '(${scopes.map((_) => 'scope GLOB ?').join(' OR ')})'
        '${before == null ? '' : ' AND updated<?'}',
    [...scopes, ?before?.millisecondsSinceEpoch],
  );

  /// Removes every edit queued to sync, of all accounts.
  Future<void> clearQueue() => database.delete('mutations');

  /// Gives the space of what was removed back to the disk; it rewrites the
  /// whole file.
  Future<void> compact() => database.execute('VACUUM');

  Future<void> enqueue(String account, String entity, Json body) async {
    await database.insert('mutations', {
      'account': account,
      'entity': entity,
      'body': jsonEncode(body),
    });
  }

  /// Saves the collection rows of [pull] into [scope], all of them with
  /// [replace]. A field edited locally since the pull, queued, or named in
  /// [preserveFields] keeps its local value, and so does the watched count
  /// of a subject in [preserveEpisodeCounts] or with queued episode edits.
  /// Returns whether anything saved changed; unchanged rows are not written.
  Future<bool> mergeRemoteSubjects(
    String scope,
    Map<String, Json> values,
    RemotePull pull, {
    bool replace = false,
    Set<String> preserveEpisodeCounts = const {},
    Map<String, Set<String>> preserveFields = const {},
  }) {
    return database.transaction((tx) async {
      final queued = await _queuedMutations(tx, pull.account);
      final subjectFields = <String, Set<String>>{};
      final episodeSubjects = <String>{};
      for (final mutation in queued) {
        if (mutation.entity case final String entity
            when entity.startsWith('subject:')) {
          (subjectFields[entity.substring(8)] ??= {}).addAll(
            collectionMutationFields(mutation.body).keys,
          );
        }
        if (mutation.body['kind'] != 'subject') {
          episodeSubjects.add('${mutation.body['subjectId']}');
        }
      }
      final local = replace
          ? await tx.query(
              'documents',
              columns: ['id', 'body'],
              where: 'scope=?',
              whereArgs: [scope],
            )
          : await _queryIds(tx, scope, values.keys, columns: ['id', 'body']);
      final merged = Map<String, Json>.from(values);
      final saved = _bodies(local);
      // Preserve edits made while the request was in flight, even if their
      // queued writes were already acknowledged before the response arrived.
      for (final MapEntry(key: id, value: body) in saved.entries) {
        final fields = {...?preserveFields[id], ...?subjectFields[id]};
        final fieldTimes = object(body['_collectionFieldUpdated']);
        fields.addAll(
          fieldTimes.keys.where(
            (field) => number(fieldTimes[field]) >= pull.requestedAt,
          ),
        );
        _keepLocalFields(merged, id, body, fields);
        merged[id]?.addAll(
          _localSubjectCounts(
            body,
            fieldTimes,
            keepWatched:
                preserveEpisodeCounts.contains(id) ||
                episodeSubjects.contains(id) ||
                number(body['_episodeCountUpdated']) >= pull.requestedAt,
          ),
        );
      }
      final gone = [
        if (replace)
          for (final id in saved.keys)
            if (!merged.containsKey(id)) id,
      ];
      for (final id in gone) {
        await tx.delete(
          'documents',
          where: 'scope=? AND id=?',
          whereArgs: [scope, id],
        );
      }
      final written = await _writeMerged(
        tx,
        scope,
        merged,
        saved,
        (_) => pull.requestedAt,
      );
      return written || gone.isNotEmpty;
    });
  }

  static Map<String, Json> _bodies(List<Map<String, Object?>> rows) => {
    for (final row in rows)
      row['id']! as String: object(jsonDecode(row['body']! as String)),
  };

  static Future<List<Map<String, Object?>>> _queryIds(
    DatabaseExecutor db,
    String scope,
    Iterable<String> ids, {
    required List<String> columns,
  }) async {
    final rows = <Map<String, Object?>>[];
    for (final (placeholders, slice) in inSlices(ids)) {
      rows.addAll(
        await db.query(
          'documents',
          columns: columns,
          where: 'scope=? AND id IN ($placeholders)',
          whereArgs: [scope, ...slice],
        ),
      );
    }
    return rows;
  }

  /// Saves the episode rows of [pull] for [subjectId] into [scope] and
  /// recounts the subject's watched episodes in [collectionScope]. An
  /// episode changed locally since the pull, queued, or in
  /// [preserveEntities] keeps its local row. Returns whether an episode or
  /// the count changed; unchanged episodes are not written.
  Future<bool> mergeRemoteEpisodes(
    String scope,
    Map<String, Json> values,
    RemotePull pull, {
    required String collectionScope,
    required int subjectId,
    Set<String> preserveEntities = const {},
  }) {
    return database.transaction((tx) async {
      final queued = {
        for (final mutation in await _queuedMutations(tx, pull.account))
          mutation.entity,
      };
      final local = await tx.query(
        'documents',
        where: r"scope=? AND json_extract(body, '$.subjectId')=?",
        whereArgs: [scope, subjectId],
      );
      final merged = Map<String, Json>.from(values);
      final saved = _bodies(local);
      final updated = <String, int>{};
      // Preserve edits made while the request was in flight, even if their
      // queued writes were already acknowledged before the response arrived.
      for (final row in local) {
        final id = row['id']! as String;
        final rowUpdated = row['updated']! as int;
        if (queued.contains('episode:$id') ||
            preserveEntities.contains('episode:$id') ||
            rowUpdated >= pull.requestedAt) {
          merged[id] = saved[id]!;
          updated[id] = rowUpdated;
        }
      }
      final written = await _writeMerged(
        tx,
        scope,
        merged,
        saved,
        (id) => updated[id] ?? pull.requestedAt,
      );
      final recounted = await _updateWatchedCount(
        tx,
        collectionScope,
        subjectId,
        (_) async => merged.values
            .where(
              (episode) =>
                  episode['subjectId'] == subjectId &&
                  episode['status'] == 'watched',
            )
            .length,
        edited: false,
      );
      return written || recounted;
    });
  }

  static Future<List<({Object? entity, Json body})>> _queuedMutations(
    Transaction tx,
    String account,
  ) async => [
    for (final row in await tx.query(
      'mutations',
      where: 'account=?',
      whereArgs: [account],
    ))
      (entity: row['entity'], body: object(jsonDecode(row['body']! as String))),
  ];

  /// Puts the local value of each of [fields] of subject [id] over the
  /// pulled one in [merged], adding the local row when the pull lacks it.
  static void _keepLocalFields(
    Map<String, Json> merged,
    String id,
    Json body,
    Set<String> fields,
  ) {
    if (fields.isEmpty) return;
    final subject = merged[id] ??= {...body};
    for (final field in fields) {
      final localField = collectionFieldNames[field];
      if (localField != null) subject[localField] = body[localField];
    }
  }

  /// The bookkeeping a merged subject keeps from its local [body], with the
  /// local watched count when [keepWatched].
  static Json _localSubjectCounts(
    Json body,
    Json fieldTimes, {
    required bool keepWatched,
  }) => {
    '_collectionFieldUpdated': fieldTimes,
    if (keepWatched) 'watchedEpisodes': body['watchedEpisodes'],
    '_episodeCountUpdated': body['_episodeCountUpdated'],
  };

  /// Writes the rows of [merged] that differ from [saved]; returns whether
  /// any did.
  static Future<bool> _writeMerged(
    Transaction tx,
    String scope,
    Map<String, Json> merged,
    Map<String, Json> saved,
    int Function(String id) updated,
  ) async {
    final changed = merged.entries.where((entry) {
      final body = saved[entry.key];
      return body == null || !_sameValues(body, entry.value);
    }).toList();
    if (changed.isEmpty) return false;
    final batch = tx.batch();
    for (final entry in changed) {
      batch.insert('documents', {
        'scope': scope,
        'id': entry.key,
        'body': jsonEncode(entry.value),
        'updated': updated(entry.key),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
    return true;
  }

  /// Whether two bodies hold the same values, whatever the order of their
  /// fields.
  static bool _sameValues(Json a, Json b) =>
      a.length == b.length &&
      a.entries.every(
        (e) =>
            b.containsKey(e.key) && jsonEncode(e.value) == jsonEncode(b[e.key]),
      );

  /// Sets the collection row of [subjectId] to [count] watched episodes,
  /// given its current body, when the subject is collected; returns whether
  /// that changed it. Only a count [edited] here keeps the row from
  /// [removeUnchanged].
  static Future<bool> _updateWatchedCount(
    Transaction tx,
    String collectionScope,
    Object? subjectId,
    Future<int> Function(Json body) count, {
    bool edited = true,
  }) async {
    const where = 'scope=? AND id=?';
    final args = [collectionScope, '$subjectId'];
    final collection = await tx.query(
      'documents',
      where: where,
      whereArgs: args,
    );
    if (collection.isEmpty) return false;
    final body = object(jsonDecode(collection.single['body']! as String));
    final before = body['watchedEpisodes'];
    body['watchedEpisodes'] = await count(body);
    final now = DateTime.now().millisecondsSinceEpoch;
    body['_episodeCountUpdated'] = now;
    await tx.update(
      'documents',
      {'body': jsonEncode(body), if (edited) 'updated': now},
      where: where,
      whereArgs: args,
    );
    return body['watchedEpisodes'] != before;
  }

  /// The episodes of [subjectId] in [scope] marked watched.
  static Future<int> _watchedCount(
    Transaction tx,
    String scope,
    Object? subjectId,
  ) async =>
      (await tx.rawQuery(
            'SELECT COUNT(*) AS count FROM documents '
            r"WHERE scope=? AND json_extract(body, '$.subjectId')=? "
            r"AND json_extract(body, '$.status')='watched'",
            [scope, subjectId],
          )).single['count']!
          as int;

  /// Writes [value] as [document] and, for a signed-in account, queues
  /// [edit]; returns the queued sequence.
  Future<int?> mutate(
    (String, String) document,
    Json value,
    QueuedEdit edit, {
    Json? defaults,
    Json? initialMutation,
    String? episodeCollectionScope,
  }) => database.transaction((tx) async {
    final (scope, id) = document;
    final (:account, :entity, body: mutation) = edit;
    final rows = defaults != null || episodeCollectionScope != null
        ? await tx.query(
            'documents',
            where: 'scope=? AND id=?',
            whereArgs: [scope, id],
          )
        : <Map<String, Object?>>[];
    var effectiveMutation = mutation;
    var nextValue = value;
    if (defaults != null) {
      if (rows.isEmpty && initialMutation != null) {
        effectiveMutation = {
          ...effectiveMutation,
          'fields': {
            ...collectionMutationFields(initialMutation),
            ...collectionMutationFields(effectiveMutation),
          },
        };
      }
      nextValue = {
        ...defaults,
        if (rows.isNotEmpty)
          ...object(jsonDecode(rows.single['body']! as String)),
        ...nextValue,
      };
    }
    if (effectiveMutation['kind'] == 'subject') {
      nextValue['_collectionFieldUpdated'] = {
        ...object(nextValue['_collectionFieldUpdated']),
        for (final field in collectionMutationFields(effectiveMutation).keys)
          field: DateTime.now().millisecondsSinceEpoch,
      };
    }
    await tx.insert('documents', {
      'scope': scope,
      'id': id,
      'body': jsonEncode(nextValue),
      'updated': DateTime.now().millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    if (episodeCollectionScope != null) {
      final previous = rows.isEmpty
          ? null
          : object(jsonDecode(rows.single['body']! as String));
      await _updateWatchedCount(
        tx,
        episodeCollectionScope,
        nextValue['subjectId'],
        (body) async {
          // Retain the remote total when only some episode records are
          // cached.
          if (body['watchedEpisodes'] == null) {
            return await _watchedCount(tx, scope, nextValue['subjectId']);
          }
          final watched =
              number(body['watchedEpisodes']).toInt() +
              (nextValue['status'] == 'watched' ? 1 : 0) -
              (previous?['status'] == 'watched' ? 1 : 0);
          return watched < 0 ? 0 : watched;
        },
      );
    }
    if (account == 'local') return null;
    return await tx.insert('mutations', {
      'account': account,
      'entity': entity,
      'body': jsonEncode(effectiveMutation),
    });
  });

  /// Marks [episodeIds] with [status] and, for a signed-in [account], queues
  /// the batch; returns the queued sequence.
  Future<int?> markEpisodes(
    String scope,
    String collectionScope,
    String account,
    int subjectId,
    List<int> episodeIds, {
    String status = 'watched',
  }) => database.transaction((tx) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final batch = tx.batch();
    for (final id in episodeIds) {
      batch.insert('documents', {
        'scope': scope,
        'id': '$id',
        'body': jsonEncode({
          'subjectId': subjectId,
          'episodeId': id,
          'status': status,
        }),
        'updated': now,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
    await _updateWatchedCount(
      tx,
      collectionScope,
      subjectId,
      (_) => _watchedCount(tx, scope, subjectId),
    );
    if (account == 'local') return null;
    return await tx.insert('mutations', {
      'account': account,
      'entity': 'episodes:$subjectId',
      'body': jsonEncode({
        'kind': 'episodes',
        'subjectId': subjectId,
        'episodeIds': episodeIds,
        'status': status,
      }),
    });
  });

  Future<List<Json>> pending(String account) async =>
      (await database.query(
            'mutations',
            where: 'account=?',
            whereArgs: [account],
            orderBy: 'sequence',
          ))
          .map((r) => {...r, 'body': object(jsonDecode(r['body']! as String))})
          .toList();
  Future<void> acknowledge(int sequence) async {
    await database.delete(
      'mutations',
      where: 'sequence=?',
      whereArgs: [sequence],
    );
  }

  /// The stored rows of [ids], each `scope` and `id`, null where absent.
  Future<DocumentSnapshot> snapshot(List<(String, String)> ids) async {
    final result = <(String, String), Map<String, Object?>?>{
      for (final key in ids) key: null,
    };
    final byScope = <String, List<String>>{};
    for (final (scope, id) in ids) {
      (byScope[scope] ??= []).add(id);
    }
    for (final MapEntry(key: scope, value: scopeIds) in byScope.entries) {
      for (final row in await _queryIds(
        database,
        scope,
        scopeIds,
        columns: ['id', 'body', 'updated'],
      )) {
        result[(scope, row['id']! as String)] = {
          'body': row['body'],
          'updated': row['updated'],
        };
      }
    }
    return result;
  }

  /// Puts back the rows of [snapshot] as they were and drops the queued
  /// [sequences] that changed them.
  Future<void> restore(DocumentSnapshot snapshot, Iterable<int> sequences) =>
      database.transaction((tx) async {
        final batch = tx.batch();
        for (final MapEntry(key: (scope, id), value: row) in snapshot.entries) {
          if (row == null) {
            batch.delete(
              'documents',
              where: 'scope=? AND id=?',
              whereArgs: [scope, id],
            );
          } else {
            batch.insert('documents', {
              'scope': scope,
              'id': id,
              ...row,
            }, conflictAlgorithm: ConflictAlgorithm.replace);
          }
        }
        for (final sequence in sequences) {
          batch.delete('mutations', where: 'sequence=?', whereArgs: [sequence]);
        }
        await batch.commit(noResult: true);
      });

  /// Removes [id] from [scope] unless it changed since [requestedAt] or
  /// [entity] has queued edits.
  Future<void> removeUnchanged(
    String scope,
    String id, {
    required String account,
    required String entity,
    required int requestedAt,
  }) => database.transaction((tx) async {
    final queued = await tx.query(
      'mutations',
      columns: ['sequence'],
      where: 'account=? AND entity=?',
      whereArgs: [account, entity],
      limit: 1,
    );
    if (queued.isNotEmpty) return;
    await tx.delete(
      'documents',
      where: 'scope=? AND id=? AND updated<?',
      whereArgs: [scope, id, requestedAt],
    );
  });

  /// Refreshes the query planner's statistics, then closes; the last
  /// connection closing checkpoints the write-ahead log by itself.
  Future<void> close() async {
    try {
      await database.execute('PRAGMA optimize');
    } finally {
      await database.close();
    }
  }
}
