import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'app_log.dart';
import 'error_message.dart';
import 'files.dart';
import 'json.dart';
import 'store.dart';

/// How far the background copy of a pending move has got.
class MoveCopy {
  const MoveCopy({
    this.done = 0,
    this.total = 0,
    this.file = '',
    this.error,
    this.left,
  });

  /// Bytes copied so far of [total].
  final int done;
  final int total;
  final String file;
  final String? error;

  /// Files in use that the next start copies, once the copy has finished.
  final int? left;
}

/// Where the data and media folders are and their pending move, recorded in
/// a small bootstrap file that stays in application support, outside them.
class StorageLocations {
  StorageLocations._(this.bootstrap, this.defaultData);

  /// Reads where the folders are.
  static Future<StorageLocations> open() async {
    final support = (await getApplicationSupportDirectory()).path;
    final locations = StorageLocations._(
      File(p.join(support, 'storage.json')),
      p.join(support, 'native'),
    );
    final bootstrap = locations.bootstrap;
    if (bootstrap.existsSync()) {
      locations._state = await readObject(bootstrap, damaged: '记录数据位置的文件已损坏');
    }
    return locations;
  }

  final File bootstrap;
  final String defaultData;
  Json _state = {};
  void Function(String)? onProgress;

  /// What a move done this start left in the old folders.
  final undeleted = <String>[];

  /// The background copy of the pending move.
  final copy = ValueNotifier<MoveCopy?>(null);
  Future<void>? _copying;
  String get data => _state['data'] as String? ?? defaultData;
  String get media =>
      _state['media'] as String? ?? p.join(defaultData, 'downloads');
  String get credentialIdentity =>
      _state['credentialIdentity'] as String? ??
      p.join(defaultData, 'credentials');
  Json? get pending =>
      _state['pending'] == null ? null : object(_state['pending']);

  /// No service has run yet, so the first locations can be chosen freely;
  /// settings may already be saved, such as the window's place.
  bool get fresh =>
      !bootstrap.existsSync() &&
      !File(p.join(defaultData, AppStore.fileName)).existsSync();

  /// Where a fresh installation keeps its media, before anything is stored.
  Future<void> choose(String mediaPath, {bool allowNonEmpty = false}) async {
    final (_, media) = await check(
      mediaPath: mediaPath,
      allowNonEmptyMedia: allowNonEmpty,
    );
    await _save(() => {'media': media});
  }

  Future<void> _saving = Future.value();

  /// Records the state [next] gives once the save before it is done, so that
  /// it sees what that one left; null keeps the state as it is.
  Future<void> _save(Json? Function() next) {
    final saving = _saving.then((_) async {
      final value = next();
      if (value == null) return;
      await replaceFile(bootstrap.path, jsonEncode(value));
      _state = value;
    });
    _saving = saving.catchError((Object _) {
      // [saving] tells the caller.
      return;
    });
    return saving;
  }

  /// The data and media folders after moving to [dataPath] or [mediaPath],
  /// once each new one is known to be separate, writable and (unless
  /// [allowNonEmptyMedia] for media) empty. Folders created only to check
  /// are removed again.
  Future<(String, String)> check({
    String? dataPath,
    String? mediaPath,
    bool allowNonEmptyMedia = false,
  }) async {
    final nextData = p.normalize(p.absolute(dataPath ?? data));
    final nextMedia = p.normalize(p.absolute(mediaPath ?? media));
    final targets = <(String, bool)>[
      if (nextData != data) (nextData, false),
      if (nextMedia != media) (nextMedia, allowNonEmptyMedia),
    ];
    for (final (target, allowNonEmpty) in targets) {
      for (final current in [data, media, bootstrap.parent.path]) {
        if (p.equals(target, current) ||
            p.isWithin(current, target) ||
            p.isWithin(target, current)) {
          throw StateError('新位置不能在现有的数据文件夹里，也不能包含它们');
        }
      }
      final folder = Directory(target);
      final created = !folder.existsSync();
      try {
        await folder.create(recursive: true);
        if (!allowNonEmpty && !await isEmptyFolder(target)) {
          throw StateError('目标文件夹必须为空，避免覆盖现有文件');
        }
        final probe = File(p.join(target, '.melonbang-write-check'));
        await probe.writeAsString('');
        await probe.delete();
        if (created) await folder.delete();
      } on FileSystemException catch (error, stackTrace) {
        Error.throwWithStackTrace(
          StateError('不能使用这个文件夹（${errorMessage(error)}），请选择其他位置'),
          stackTrace,
        );
      }
    }
    if (p.equals(nextData, nextMedia) ||
        p.isWithin(nextData, nextMedia) ||
        p.isWithin(nextMedia, nextData)) {
      // Existing installations may still keep downloads inside application data.
      if (nextData != data && nextMedia != media) {
        throw StateError('应用数据与媒体缓存需要使用独立目录');
      }
    }
    return (nextData, nextMedia);
  }

  /// Plans a move. Folders on another volume start copying in the
  /// background; those on the same one move by renaming at the switch.
  Future<void> schedule({
    String? dataPath,
    String? mediaPath,
    bool allowNonEmptyMedia = false,
  }) async {
    final (nextData, nextMedia) = await check(
      dataPath: dataPath,
      mediaPath: mediaPath,
      allowNonEmptyMedia: allowNonEmptyMedia,
    );
    if (nextData == data && nextMedia == media) return;
    await Directory(media).create(recursive: true);
    final rename = [
      if (nextData != data && await _sameVolume(data, nextData)) 'data',
      if (nextMedia != media && await _sameVolume(media, nextMedia)) 'media',
    ];
    await _save(
      () => {
        ..._state,
        'data': data,
        'media': media,
        'credentialIdentity': credentialIdentity,
        'pending': {
          'data': nextData,
          'media': nextMedia,
          'id': newId(),
          if (allowNonEmptyMedia) 'allowNonEmptyMedia': true,
          'rename': rename,
        },
      },
    );
    unawaited(prepare());
  }

  /// Whether [target] is on [source]'s volume, where a folder moves by
  /// renaming; across volumes the rename fails.
  static Future<bool> _sameVolume(String source, String target) async {
    final probe = await Directory(p.join(target, '.melonbang-volume-check'))
        .create(recursive: true);
    try {
      await (await probe.rename(p.join(source, '.melonbang-volume-check')))
          .delete();
      return true;
    } on FileSystemException {
      await probe.delete();
      return false;
    }
  }

  /// Copies the pending move while the app keeps using the current folders,
  /// so the next start only copies what has changed since.
  Future<void> prepare() =>
      _copying ??= _prepare().whenComplete(() => _copying = null);

  Future<void> _prepare() async {
    final plan = pending;
    if (plan == null || plan['copied'] == true) return;
    bool current() => pending?['id'] == plan['id'];
    copy.value = const MoveCopy();
    try {
      final left = await _pass(
        plan,
        strict: false,
        (done, total, file) =>
            copy.value = MoveCopy(done: done, total: total, file: file),
      );
      await _save(
        () => current()
            ? {
                ..._state,
                'pending': {...plan, 'copied': true},
              }
            : null,
      );
      if (!current()) return;
      copy.value = MoveCopy(
        done: copy.value!.total,
        total: copy.value!.total,
        left: left,
      );
    } on Object catch (e, stack) {
      if (!current()) return;
      copy.value = MoveCopy(error: appLog.failed('复制要迁移的文件', e, stack));
    }
  }

  /// Drops the pending move and the files copied for it so far.
  Future<void> cancel() async {
    final plan = pending;
    if (plan == null) return;
    await _save(() => {..._state}..remove('pending'));
    copy.value = null;
    await _copying;
    for (final (_, target, _, _, _) in _trees(plan)) {
      try {
        await _discard(target, '${plan['id']}');
      } on Exception catch (error) {
        // The target drive may be unplugged, or the record of what was copied
        // damaged; the move itself is already cancelled.
        appLog.ignored('清理迁移的目标文件夹', error);
      }
    }
  }

  /// Each folder [plan] moves: (source, target, excluded, renamed, allowNonEmpty).
  List<(String, String, String?, bool, bool)> _trees(Json plan) {
    final renamed = plan['rename'] as List;
    final allowNonEmptyMedia = plan['allowNonEmptyMedia'] == true;
    return [
      if (plan['data'] != data)
        (data, '${plan['data']}', media, renamed.contains('data'), false),
      if (plan['media'] != media)
        (
          media,
          '${plan['media']}',
          null,
          renamed.contains('media'),
          allowNonEmptyMedia,
        ),
    ];
  }

  /// Copies the folders [plan] moves to another volume until it is
  /// cancelled, reporting progress, and returns how many files were left for
  /// a later pass.
  Future<int> _pass(
    Json plan,
    void Function(int done, int total, String file) report, {
    required bool strict,
  }) => _copyTrees(
    [
      for (final (source, target, excluded, renamed, allowNonEmpty) in _trees(
        plan,
      ))
        if (!renamed) (source, target, excluded, allowNonEmpty),
    ],
    '${plan['id']}',
    strict: strict,
    cancelled: () => pending?['id'] != plan['id'],
    report: report,
  );

  /// Runs before any database, credentials or torrent handles have been
  /// opened, once the background copy has finished: copies what has changed
  /// since, renames folders on the same volume, switches to the new folders
  /// and deletes what was copied from the old ones. Failing before the switch,
  /// it puts back what it renamed, so that the old folders are whole should
  /// the move be cancelled. Past the switch the move is done, whatever cannot
  /// be deleted, which goes into [undeleted].
  Future<void> migrate() async {
    final plan = pending;
    if (plan == null || plan['copied'] != true) return;
    // Media inside the data folder moves first, so the data folder is left
    // empty once its own files have moved.
    final trees = _trees(plan).reversed.toList();
    await _pass(
      plan,
      strict: true,
      (done, total, file) => onProgress?.call(_finishing(done, total, file)),
    );
    final undo = <Future<void> Function()>[];
    try {
      await _switch(plan, trees, undo);
    } on Object {
      for (final step in undo.reversed) {
        try {
          await step();
        } on Exception catch (error) {
          // The others still go back, and what stopped the switch is told.
          appLog.ignored('把迁移的文件移回原位置', error);
        }
      }
      rethrow;
    }
    for (final (source, target, excluded, renamed, _) in trees) {
      if (renamed) continue;
      onProgress?.call('正在删除原位置的文件…');
      await _removeMoved(source, excluded, undeleted);
      await _delete(File(p.join(target, _manifest)), undeleted);
      await _delete(File(p.join(target, _marker)), undeleted);
    }
  }

  /// Renames those of [trees] that move by it and records the new folders of
  /// [plan], adding to [undo] what reverses each step.
  Future<void> _switch(
    Json plan,
    List<(String, String, String?, bool, bool)> trees,
    List<Future<void> Function()> undo,
  ) async {
    final oldMedia = media;
    final nextData = '${plan['data']}';
    final nextMedia = '${plan['media']}';
    for (final (source, target, excluded, renamed, _) in trees) {
      if (!renamed) continue;
      onProgress?.call('正在移动：${p.basename(source)}');
      await _rename(source, target, excluded, undo);
    }
    if (nextMedia != oldMedia) {
      final database = File(p.join(nextData, AppStore.fileName));
      if (database.existsSync()) {
        await _moveMediaRecords(database.path, oldMedia, nextMedia);
        undo.add(() => _moveMediaRecords(database.path, nextMedia, oldMedia));
      }
    }
    await _save(
      () =>
          {..._state, 'data': nextData, 'media': nextMedia}..remove('pending'),
    );
  }

  static String _finishing(int done, int total, String file) =>
      file.isEmpty || total == 0
      ? '正在检查迁移的文件…'
      : '正在完成迁移 ${done * 100 ~/ total}%：$file';

  /// Points the stored downloads, PikPak downloads and danmaku matches in
  /// [databasePath] from [oldMedia] to [nextMedia].
  static Future<void> _moveMediaRecords(
    String databasePath,
    String oldMedia,
    String nextMedia,
  ) async {
    final store = await AppStore.open(databasePath);
    try {
      await store.database.transaction((tx) async {
        final rows = await tx.query(
          'documents',
          where: 'scope IN (?, ?, ?)',
          whereArgs: ['downloads', 'pikpak_downloads', 'danmaku_matches'],
        );
        final batch = tx.batch();
        var dirty = false;
        for (final row in rows) {
          final moved = _movedDocument(row, oldMedia, nextMedia);
          if (moved['id'] == row['id'] && moved['body'] == row['body']) {
            continue;
          }
          dirty = true;
          batch.update(
            'documents',
            moved,
            where: 'scope=? AND id=?',
            whereArgs: [row['scope'], row['id']],
          );
        }
        if (dirty) await batch.commit(noResult: true);
      });
    } finally {
      await store.close();
    }
  }

  /// The columns of document [row] that change once paths under [oldMedia]
  /// are under [nextMedia].
  static Map<String, Object?> _movedDocument(
    Map<String, Object?> row,
    String oldMedia,
    String nextMedia,
  ) {
    final body = object(jsonDecode(row['body']! as String));
    void remap(Json value, String key) {
      final path = value[key];
      if (path is String &&
          (p.equals(path, oldMedia) || p.isWithin(oldMedia, path))) {
        value[key] = p.join(nextMedia, p.relative(path, from: oldMedia));
      }
    }

    for (final key in ['path', 'savePath', 'metadataPath', 'input']) {
      remap(body, key);
    }
    if (body['files'] != null) {
      final files = objects(body['files']);
      for (final file in files) {
        remap(file, 'path');
      }
      body['files'] = files;
    }
    return {
      'body': jsonEncode(body),
      if (row['scope'] == 'danmaku_matches' &&
          p.isWithin(oldMedia, '${row['id']}'))
        'id': p.join(nextMedia, p.relative('${row['id']}', from: oldMedia)),
    };
  }
}

/// Files Finder and Explorer leave in folders they show.
const _systemFiles = {'.DS_Store', '.localized', 'desktop.ini', 'Thumbs.db'};

/// Whether [path] holds nothing but files Finder and Explorer leave in
/// folders they show, so a folder just made there still counts as empty.
Future<bool> isEmptyFolder(String path) =>
    Directory(path)
        .list()
        .every((entry) => _systemFiles.contains(p.basename(entry.path)));

/// Whether [path] is in a folder a cloud drive keeps in sync: OneDrive on
/// Windows; iCloud Drive and the drives of Dropbox, Google Drive and OneDrive
/// on macOS.
bool cloudSynced(String path) {
  final environment = Platform.environment;
  final roots = Platform.isWindows
      ? [
          environment['OneDrive'],
          environment['OneDriveConsumer'],
          environment['OneDriveCommercial'],
        ].nonNulls
      : Platform.isMacOS
      ? [
          p.join(environment['HOME']!, 'Library', 'Mobile Documents'),
          p.join(environment['HOME']!, 'Library', 'CloudStorage'),
        ]
      : const <String>[];
  return roots.any((root) => p.equals(root, path) || p.isWithin(root, path));
}

const _marker = '.melonbang-migration';

/// What each copied file was copied from: relative path → [size, modified],
/// or null while it has not copied whole.
const _manifest = '.melonbang-migration-files';
const _manifestTemporary = '$_manifest.tmp';

/// Reads the [_manifest] at [file].
Future<Json> _readManifest(File file) =>
    readObject(file, damaged: '迁移记录已损坏，请取消迁移再换个位置');

/// Copies each (source, target, excluded) tree of move [id], skipping files
/// an earlier pass copied that have not changed since. With [strict], at the
/// switch, every file must copy and copies of files since removed from a
/// source are removed from its target; otherwise a file that cannot be
/// copied now, such as one being written, is left for later, and the pass
/// stops once [cancelled]. Returns how many files were left.
Future<int> _copyTrees(
  List<(String, String, String?, bool)> trees,
  String id, {
  required bool strict,
  required bool Function() cancelled,
  required void Function(int done, int total, String file) report,
}) async {
  final pass = _CopyPass(
    id,
    strict: strict,
    cancelled: cancelled,
    report: report,
  );
  for (final (source, target, excluded, allowNonEmpty) in trees) {
    await pass.scan(source, target, excluded, allowNonEmpty: allowNonEmpty);
  }
  return await pass.copy();
}

/// A file [_CopyPass] copies: (target, relative path, source file, its stat).
typedef _PendingFile = (String, String, File, FileStat);

class _CopyPass {
  _CopyPass(
    this.id, {
    required this.strict,
    required this.cancelled,
    required this.report,
  });

  final String id;
  final bool strict;
  final bool Function() cancelled;
  final void Function(int done, int total, String file) report;

  final _files = <_PendingFile>[];
  final _manifests = <String, Json>{};
  var _total = 0;
  var _done = 0;
  var _reported = 0;
  var _left = 0;
  var _saved = DateTime.now();

  /// Claims [target] for this move and lists what [source] holds for it,
  /// creating its folders and links in [target] right away.
  Future<void> scan(
    String source,
    String target,
    String? excluded, {
    required bool allowNonEmpty,
  }) async {
    await _claim(target, allowNonEmpty: allowNonEmpty);
    if (!Directory(source).existsSync()) {
      throw StateError('原目录不可用，请连接磁盘后重新启动以继续迁移：$source');
    }
    final manifest = File(p.join(target, _manifest));
    final copied = _manifests[target] = manifest.existsSync()
        ? await _readManifest(manifest)
        : {};
    final kept = {_marker, _manifest, _manifestTemporary};
    await for (final entity in Directory(
      source,
    ).list(recursive: true, followLinks: false)) {
      if (_isExcluded(excluded, entity.path)) continue;
      final relative = p.relative(entity.path, from: source);
      // Its own records can be left in [source] too, by an earlier move there
      // that failed to delete what it copied.
      if (!kept.add(relative)) continue;
      switch (entity) {
        case Directory():
          await Directory(p.join(target, relative)).create(recursive: true);
        case File():
          final stat = entity.statSync();
          // Deleted since it was listed.
          if (stat.type == FileSystemEntityType.notFound) continue;
          _files.add((target, relative, entity, stat));
          _total += stat.size;
        case Link():
          final linkTarget = await _copyLink(
            entity,
            Link(p.join(target, relative)),
          );
          copied[relative] = ['link', linkTarget];
      }
    }
    if (strict) await _pruneRemoved(target, copied, kept);
  }

  Future<void> _claim(String target, {required bool allowNonEmpty}) async {
    final marker = File(p.join(target, _marker));
    await Directory(target).create(recursive: true);
    if (marker.existsSync()) {
      if (await marker.readAsString() != id) throw StateError('目标目录属于另一项迁移');
    } else {
      if (!allowNonEmpty && !await isEmptyFolder(target)) {
        throw StateError('目标目录已包含其他文件，迁移已停止');
      }
      await marker.writeAsString(id, flush: true);
    }
  }

  /// Makes [destination] point where [source] does and returns that.
  static Future<String> _copyLink(Link source, Link destination) async {
    final linkTarget = await source.target();
    if (destination.existsSync()) {
      if (await destination.target() != linkTarget) {
        await destination.update(linkTarget);
      }
    } else {
      await destination.parent.create(recursive: true);
      await destination.create(linkTarget);
    }
    return linkTarget;
  }

  /// Remove only files this move itself copied that have since left the
  /// source; pre-existing files in a shared folder stay untouched.
  static Future<void> _pruneRemoved(
    String target,
    Json copied,
    Set<String> kept,
  ) async {
    for (final relative in copied.keys.toList()) {
      if (kept.contains(relative)) continue;
      final path = p.join(target, relative);
      final type = FileSystemEntity.typeSync(path, followLinks: false);
      if (type == FileSystemEntityType.file) {
        await File(path).delete();
      } else if (type == FileSystemEntityType.link) {
        await Link(path).delete();
      }
      copied.remove(relative);
    }
  }

  Future<void> _save() async {
    for (final MapEntry(key: target, value: manifest) in _manifests.entries) {
      // Renamed into place, so a write cut short by quitting or a power cut
      // never leaves a record that the next pass cannot read.
      final temporary = File(p.join(target, _manifestTemporary));
      await temporary.writeAsString(jsonEncode(manifest), flush: true);
      await temporary.rename(p.join(target, _manifest));
    }
    _saved = DateTime.now();
  }

  void _progress(String file, {bool now = false}) {
    if (!now && _done - _reported < 32 << 20) return;
    _reported = _done;
    if (cancelled()) throw StateError('迁移已取消');
    report(_done, _total, file);
  }

  /// Copies every scanned file and returns how many were left.
  Future<int> copy() async {
    // Each file is recorded before it is first written, unverified until it
    // has copied whole, so a later pass removes only what a pass created even
    // when quitting cut that pass short.
    for (final (target, relative, _, _) in _files) {
      _manifests[target]!.putIfAbsent(relative, () => null);
    }
    await _save();

    _progress('', now: true);
    final buffers = (Uint8List(8 << 20), Uint8List(8 << 20));
    try {
      for (final file in _files) {
        await _copyOne(file, buffers);
      }
    } finally {
      await _save();
    }
    return _left;
  }

  Future<void> _copyOne(
    _PendingFile pending,
    (Uint8List, Uint8List) buffers,
  ) async {
    final (target, relative, file, stat) = pending;
    final manifest = _manifests[target]!;
    final output = File(p.join(target, relative));
    final record = [stat.size, stat.modified.microsecondsSinceEpoch];
    final start = _done;
    if (listEquals(manifest[relative] as List?, record) &&
        output.existsSync() &&
        await output.length() == stat.size) {
      _done += stat.size;
      return;
    }
    final name = p.basename(file.path);
    _progress(name, now: true);
    try {
      await _copyFile(file, output, buffers, (bytes) {
        _done += bytes;
        _progress(name);
      });
      await output.setLastModified(stat.modified);
      if (await output.length() != stat.size) {
        throw FileSystemException('文件迁移后大小不一致', file.path);
      }
      // Written to while copying; the next pass copies it again.
      final after = file.statSync();
      if (after.size == stat.size && after.modified == stat.modified) {
        manifest[relative] = record;
      } else if (strict) {
        throw FileSystemException('文件在迁移时被修改', file.path);
      } else {
        _left++;
      }
    } on FileSystemException {
      if (strict) rethrow;
      _left++;
    }
    _done = start + stat.size;
    if (DateTime.now().difference(_saved).inSeconds >= 2) await _save();
  }
}

/// Whether [path] is [excluded] or inside it.
bool _isExcluded(String? excluded, String path) =>
    excluded != null &&
    (p.equals(path, excluded) || p.isWithin(excluded, path));

/// Copies [source] to [target] in 8 MiB blocks using reused [buffers], reading
/// the next block while the last one is written; [copied] receives each
/// block's length.
Future<void> _copyFile(
  File source,
  File target,
  (Uint8List, Uint8List) buffers,
  void Function(int bytes) copied,
) async {
  final input = await source.open();
  final output = await target.open(mode: FileMode.write);
  try {
    var (writing, reading) = buffers;
    var length = await input.readInto(writing);
    while (length > 0) {
      final next = await Future.wait([
        output.writeFrom(writing, 0, length),
        input.readInto(reading),
      ]);
      copied(length);
      (writing, reading) = (reading, writing);
      length = next[1] as int;
    }
  } finally {
    await output.close();
    await input.close();
  }
}

/// Moves [source]'s entries into [target] on the same volume, leaving
/// [excluded] in place, then removes [source] once empty. What moves each entry
/// back is added to [undo].
Future<void> _rename(
  String source,
  String target,
  String? excluded,
  List<Future<void> Function()> undo,
) async {
  Future<void> move(String from, String to) async {
    await Directory(to).create(recursive: true);
    for (final entity in await Directory(
      from,
    ).list(followLinks: false).toList()) {
      final destination = p.join(to, p.basename(entity.path));
      if (excluded != null && p.equals(entity.path, excluded)) continue;
      if ((excluded != null && p.isWithin(entity.path, excluded)) ||
          (entity is Directory && Directory(destination).existsSync())) {
        await move(entity.path, destination);
        if (entity is Directory && await entity.list().isEmpty) {
          await entity.delete();
        }
      } else {
        final moved = await entity.rename(destination);
        undo.add(() async {
          await Directory(from).create(recursive: true);
          await moved.rename(entity.path);
        });
      }
    }
  }

  // A start interrupted after the rename finds nothing left to move.
  if (!Directory(source).existsSync()) return;
  await move(source, target);
  if (await Directory(source).list().isEmpty) await Directory(source).delete();
}

/// Deletes [entity], or adds its path to [undeleted] when it cannot be, such
/// as a video another program plays.
Future<void> _delete(FileSystemEntity entity, List<String> undeleted) async {
  try {
    await entity.delete();
  } on FileSystemException catch (error) {
    appLog.ignored('删除迁移前的文件', error);
    undeleted.add(entity.path);
  }
}

/// Deletes what was copied out of [source], leaving [excluded] in place,
/// and [source] itself once empty.
Future<void> _removeMoved(
  String source,
  String? excluded,
  List<String> undeleted,
) async {
  final folders = <Directory>[Directory(source)];
  await for (final entity in Directory(
    source,
  ).list(recursive: true, followLinks: false)) {
    if (_isExcluded(excluded, entity.path)) continue;
    if (entity is Directory) {
      folders.add(entity);
    } else {
      await _delete(entity, undeleted);
    }
  }
  // Listed parents first, so reversed each folder comes before its parent.
  for (final folder in folders.reversed) {
    if (await folder.list().isEmpty) await _delete(folder, undeleted);
  }
}

/// Removes only what move [id] itself copied into [target], leaving any
/// pre-existing files untouched.
Future<void> _discard(String target, String id) async {
  final marker = File(p.join(target, _marker));
  if (!marker.existsSync() || await marker.readAsString() != id) return;
  final manifestFile = File(p.join(target, _manifest));
  final tracked = manifestFile.existsSync()
      ? (await _readManifest(manifestFile)).keys.toSet()
      : <String>{};
  final folders = <Directory>[];
  await for (final entity in Directory(
    target,
  ).list(recursive: true, followLinks: false)) {
    final relative = p.relative(entity.path, from: target);
    if (entity is Directory) {
      folders.add(entity);
    } else if (relative == _marker ||
        relative == _manifest ||
        relative == _manifestTemporary ||
        tracked.contains(relative)) {
      await entity.delete();
    }
  }
  for (final folder in folders.reversed) {
    if (await folder.list().isEmpty) await folder.delete();
  }
}
