import 'dart:convert';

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

/// The app's SQLite database: JSON documents by scope and id, the queue of
/// collection edits waiting to sync, and the image cache.
class AppStore {
  AppStore._(this.database);
  final Database database;
  static Future<AppStore> open(String path) async {
    sqfliteFfiInit();
    // Dart binds each native SQLite call on its first use by opening the
    // library file again. A bundle replaced while the app runs (a rebuild,
    // an upgrade in place) then loads a second, uninitialized SQLite, and
    // closing the database through it at quit crashes; close once now.
    await (await databaseFactoryFfi.openDatabase(inMemoryDatabasePath)).close();
    return AppStore._(
      await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          // Every released version created the schema at 5; a later change
          // adds its upgrade from there.
          version: 5,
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
        ),
      ),
    );
  }

  static Future<void> _createImageCache(Database db) async {
    await db.execute(
      'CREATE TABLE cached_images (url TEXT PRIMARY KEY, bytes BLOB NOT NULL, saved INTEGER NOT NULL, accessed INTEGER NOT NULL)',
    );
    await db.execute(
      'CREATE INDEX cached_images_saved ON cached_images(saved)',
    );
    await _createImageAccessIndex(db);
  }

  static Future<void> _createImageAccessIndex(Database db) => db.execute(
    'CREATE INDEX cached_images_accessed ON cached_images(accessed DESC, url)',
  );

  static Future<void> _createIndexes(Database db) async {
    await db.execute(
      'CREATE INDEX documents_recent ON documents(scope, updated DESC, id ASC)',
    );
    await db.execute(
      r"CREATE INDEX documents_subject ON documents(scope, json_extract(body, '$.subjectId'))",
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
  }) async => (await entries(
    scope,
    subjectId: subjectId,
    idPrefix: idPrefix,
    limit: limit,
    offset: offset,
  )).values.toList();

  Future<Map<String, Json>> entries(
    String scope, {
    int? subjectId,
    String? idPrefix,
    int? limit,
    int offset = 0,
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
        orderBy: 'updated DESC, id ASC',
        limit: limit,
        offset: offset,
      ))
        row['id']! as String: object(jsonDecode(row['body']! as String)),
    };
  }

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
  Future<void> mergeRemoteSubjects(
    String scope,
    Map<String, Json> values,
    RemotePull pull, {
    bool replace = false,
    Set<String> preserveEpisodeCounts = const {},
    Map<String, Set<String>> preserveFields = const {},
  }) async {
    await database.transaction((tx) async {
      final queued = await _queuedMutations(tx, pull.account);
      final local = await tx.query(
        'documents',
        where: 'scope=?',
        whereArgs: [scope],
      );
      final merged = Map<String, Json>.from(values);
      // Preserve edits made while the request was in flight, even if their
      // queued writes were already acknowledged before the response arrived.
      for (final row in local) {
        final id = row['id']! as String;
        final body = object(jsonDecode(row['body']! as String));
        final fields = {...?preserveFields[id]};
        for (final mutation in queued) {
          if (mutation.entity == 'subject:$id') {
            fields.addAll(collectionMutationFields(mutation.body).keys);
          }
        }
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
                queued.any(
                  (mutation) =>
                      mutation.body['kind'] != 'subject' &&
                      '${mutation.body['subjectId']}' == id,
                ) ||
                number(body['_episodeCountUpdated']) >= pull.requestedAt,
          ),
        );
      }
      if (replace) {
        await tx.delete('documents', where: 'scope=?', whereArgs: [scope]);
      }
      await _insertMerged(tx, scope, merged, (_) => pull.requestedAt);
    });
  }

  /// Saves the episode rows of [pull] for [subjectId] into [scope] and
  /// recounts the subject's watched episodes in [collectionScope]. An
  /// episode changed locally since the pull, queued, or in
  /// [preserveEntities] keeps its local row.
  Future<void> mergeRemoteEpisodes(
    String scope,
    Map<String, Json> values,
    RemotePull pull, {
    required String collectionScope,
    required int subjectId,
    Set<String> preserveEntities = const {},
  }) async {
    await database.transaction((tx) async {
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
      final updated = <String, int>{};
      // Preserve edits made while the request was in flight, even if their
      // queued writes were already acknowledged before the response arrived.
      for (final row in local) {
        final id = row['id']! as String;
        final body = object(jsonDecode(row['body']! as String));
        if (queued.contains('episode:$id') ||
            preserveEntities.contains('episode:$id') ||
            (row['updated']! as int) >= pull.requestedAt) {
          merged[id] = body;
          updated[id] = row['updated']! as int;
        }
      }
      await _insertMerged(
        tx,
        scope,
        merged,
        (id) => updated[id] ?? pull.requestedAt,
      );
      await _updateWatchedCount(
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
      );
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

  static Future<void> _insertMerged(
    Transaction tx,
    String scope,
    Map<String, Json> merged,
    int Function(String id) updated,
  ) async {
    for (final entry in merged.entries) {
      await tx.insert('documents', {
        'scope': scope,
        'id': entry.key,
        'body': jsonEncode(entry.value),
        'updated': updated(entry.key),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  /// Sets the collection row of [subjectId] to [count] watched episodes,
  /// given its current body, when the subject is collected.
  static Future<void> _updateWatchedCount(
    Transaction tx,
    String collectionScope,
    Object? subjectId,
    Future<int> Function(Json body) count,
  ) async {
    const where = 'scope=? AND id=?';
    final args = [collectionScope, '$subjectId'];
    final collection = await tx.query(
      'documents',
      where: where,
      whereArgs: args,
    );
    if (collection.isEmpty) return;
    final body = object(jsonDecode(collection.single['body']! as String));
    body['watchedEpisodes'] = await count(body);
    final now = DateTime.now().millisecondsSinceEpoch;
    body['_episodeCountUpdated'] = now;
    await tx.update(
      'documents',
      {'body': jsonEncode(body), 'updated': now},
      where: where,
      whereArgs: args,
    );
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
    for (final id in episodeIds) {
      await tx.insert('documents', {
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
  Future<DocumentSnapshot> snapshot(List<(String, String)> ids) async => {
    for (final (scope, id) in ids)
      (scope, id): (await database.query(
        'documents',
        columns: ['body', 'updated'],
        where: 'scope=? AND id=?',
        whereArgs: [scope, id],
      )).firstOrNull,
  };

  /// Puts back the rows of [snapshot] as they were and drops the queued
  /// [sequences] that changed them.
  Future<void> restore(DocumentSnapshot snapshot, Iterable<int> sequences) =>
      database.transaction((tx) async {
        for (final MapEntry(key: (scope, id), value: row) in snapshot.entries) {
          if (row == null) {
            await tx.delete(
              'documents',
              where: 'scope=? AND id=?',
              whereArgs: [scope, id],
            );
          } else {
            await tx.insert('documents', {
              'scope': scope,
              'id': id,
              ...row,
            }, conflictAlgorithm: ConflictAlgorithm.replace);
          }
        }
        for (final sequence in sequences) {
          await tx.delete(
            'mutations',
            where: 'sequence=?',
            whereArgs: [sequence],
          );
        }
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

  Future<void> close() => database.close();
}
