import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/app_log.dart';
import '../../core/deleted_files.dart';
import '../../core/error_message.dart';
import '../../core/json.dart';
import '../../core/retry.dart';
import '../../core/store.dart';
import '../../domain/transfer.dart';
import '../catalog.dart';

/// Whether a file may be a video. Release names often lack or misstate the
/// extension, so only extensions known to be something else rule a file out
/// and the player recognises the rest by content; files under 1 MiB are not
/// episodes.
bool mayBeVideo(String name, int size) =>
    size >= 1 << 20 && !_notVideo.contains(p.extension(name).toLowerCase());

const _notVideo = {
  // Subtitles
  '.ass', '.ssa', '.srt', '.sub', '.idx', '.sup', '.vtt', '.lrc',
  // Audio
  '.mka', '.mp3', '.flac', '.aac', '.m4a', '.ogg', '.opus', '.wav', '.ape',
  '.wv', '.tta', '.dts', '.ac3', '.eac3', '.thd',
  // Images
  '.jpg', '.jpeg', '.png', '.gif', '.bmp', '.webp', '.tif', '.tiff', '.avif',
  // Fonts, archives and documents
  '.ttf', '.otf', '.ttc', '.woff', '.woff2', '.zip', '.rar', '.7z', '.tar',
  '.gz', '.bz2', '.xz', '.txt', '.nfo', '.md', '.pdf', '.htm', '.html',
  '.url', '.log', '.cue', '.xml', '.json', '.torrent', '.exe', '.iso',
  '.sfv', '.md5', '.sha1', '.sha256', '.db', '.lnk',
};

/// Decodes a stored task record; every transfer shares these field names.
DownloadTask downloadTask(Json task, CacheMethod method) {
  int? count(String key) =>
      task.containsKey(key) ? number(task[key]).toInt() : null;
  final stop = task['seedStopReason'];
  return DownloadTask(
    id: task['id'] as String,
    method: method,
    title: task['title'] as String,
    status: DownloadStatus.values.byName(task['status'] as String),
    progress: number(task['progress']),
    createdAt: DateTime.fromMillisecondsSinceEpoch(
      number(task['createdAt']).toInt(),
    ),
    subjectId: task['subjectId'] as int?,
    episodeId: task['episodeId'] as int?,
    coverUrl: task['coverUrl'] as String?,
    releaseGroups: (task['releaseGroups'] as List? ?? const [])
        .whereType<String>()
        .toList(),
    downloadSpeed: number(task['downloadSpeedBytesPerSecond']).toInt(),
    uploadSpeed: number(task['uploadSpeedBytesPerSecond']).toInt(),
    totalBytes: number(task['totalBytes']).toInt(),
    uploadedBytes: number(task['uploadedBytes']).toInt(),
    seedSeconds: number(task['seedSeconds']),
    errorMessage: task['errorMessage'] as String?,
    persistenceError: task['persistenceError'] as String?,
    seedingStopped: task['seedingStopped'] == true,
    seedStop: stop == null ? null : SeedStop.values.byName(stop as String),
    trimmed:
        task['complete'] == true &&
        // What BT and PikPak note on a task [TorrentTransfer.removeFiles] cut.
        (task['detached'] == true || task['trimmed'] == true),
    swarm: SwarmStats(
      peers: number(task['peerCount']).toInt(),
      knownPeers: count('knownPeerCount'),
      trackers: count('trackerCount'),
      workingTrackers: count('workingTrackers'),
      failedTrackers: count('failedTrackers'),
      dhtNodes: count('dhtNodes'),
    ),
    files: objects(task['files']).map(downloadFile).toList(),
    cloudProgress: (task['cloudProgress'] as num?)?.toDouble(),
    source: task['source'] as String?,
    fingerprint: task['fingerprint'] as String?,
    cutOffFrom: task['status'] == 'failed'
        ? task['cutOffFrom'] as String?
        : null,
  );
}

/// What to note as a task's `cutOffFrom` when [error] failed its reading from
/// [service].
String? cutOff(Object error, String service) =>
    networkFailed(error) || error is HttpException ? service : null;

/// Waits for [saving], how far a running task has come: one that fails is
/// made up by the next a few seconds on.
Future<void> savedInPassing(Future<void> saving) async {
  try {
    await saving;
  } on Object catch (error, stack) {
    appLog.ignored('保存缓存进度', error, stack);
  }
}

/// Waits for [operations] to end; whoever started one has its failure.
Future<void> settleAll(Iterable<Future<void>> operations) => Future.wait(
  operations.map((operation) async {
    try {
      await operation;
    } on Object catch (_) {
      // Not this caller's failure.
    }
  }),
);

/// The stored records of one transfer's tasks in [collection], each task
/// keeping its files in a folder named after it under [directory]. Writes
/// run one after another, each saving the task as it was when asked.
class TaskRecords {
  TaskRecords(this.store, this.collection, this.directory);
  final AppStore store;
  final String collection;
  final String directory;
  Future<void> _writes = Future.value();

  /// Whether [directory] is there. On an unplugged drive it is not, and what
  /// is missing from it was not deleted.
  bool get present => Directory(directory).existsSync();

  /// The stored tasks with their paths placed under [directory] and their
  /// speed cleared. A task whose files were all deleted outside the app is
  /// discarded instead, and so is one whose [discard] did not finish.
  Future<List<Json>> restore() async {
    final restored = <Json>[];
    for (final task in await store.list(collection)) {
      final id = '${task['id']}';
      final savePath = task['savePath'] = p.join(directory, id);
      task['downloadSpeedBytesPerSecond'] = 0;
      task['files'] = [
        for (final file in objects(task['files']))
          file..['path'] = p.join(savePath, '${file['relativePath']}'),
      ];
      if (!_discarding(id).existsSync() &&
          !await taskDeletedOutside(task, directory)) {
        restored.add(task);
        continue;
      }
      try {
        await discard(id);
      } on Exception catch (error, stack) {
        // The next start tries again; the other tasks need not wait for it.
        appLog.ignored('删除缓存文件夹', error, stack);
      }
    }
    return restored;
  }

  Future<void> put(Json task) {
    final saved = <String, dynamic>{
      for (final MapEntry(:key, :value) in task.entries)
        // Lists a running task appends to are copied too.
        key: value is List ? List<dynamic>.of(value) : value,
    };
    saved['files'] = [
      for (final file in objects(task['files'])) {...file},
    ];
    final writing = _writes.then(
      (_) => store.put(collection, '${task['id']}', saved),
    );
    _writes = writing.catchError((Object _) {
      // Errors are surfaced to the caller awaiting [writing].
      return;
    });
    return writing;
  }

  /// What the folder of task [id] is called while it is being deleted.
  Directory _discarding(String id) =>
      Directory(p.join(directory, '$id.removed'));

  /// Deletes the folder and record of task [id] once earlier writes finish.
  /// The folder is renamed first, which on Windows fails while another
  /// program such as a player has a file in it open: the task then stays
  /// whole. The record goes last, so when the app stops in between, the next
  /// [restore] finds the renamed folder and deletes what is left of it.
  Future<void> discard(String id) async {
    await _writes;
    final folder = Directory(p.join(directory, id));
    final discarding = _discarding(id);
    if (folder.existsSync()) {
      try {
        await folder.rename(discarding.path);
      } on FileSystemException catch (error, stack) {
        // Access denied or a sharing violation.
        if (!Platform.isWindows ||
            !const {5, 32}.contains(error.osError?.errorCode)) {
          rethrow;
        }
        Error.throwWithStackTrace(TaskFilesInUse(error), stack);
      }
    }
    if (discarding.existsSync()) await discarding.delete(recursive: true);
    await store.remove(collection, id);
  }

  /// Completes once the writes asked for so far finish.
  Future<void> get settled => _writes;
}

/// A task's folder could not be deleted because another program has a file
/// in it open; nothing was deleted, and the task stays.
class TaskFilesInUse implements UserFacingError {
  const TaskFilesInUse(this.cause);
  final FileSystemException cause;

  @override
  String get userMessage => '缓存文件正被其他程序使用，关闭后再删除';

  @override
  String toString() => 'TaskFilesInUse: $cause';
}

/// A stored finished task whose files were all deleted outside the app; its
/// record goes with them, as [deletedOutside] decides.
Future<bool> taskDeletedOutside(Json task, String directory) async =>
    task['complete'] == true &&
    await deletedOutside([
      for (final file in objects(task['files'])) '${file['path']}',
    ], directory);

DownloadFile downloadFile(Json file) => DownloadFile(
  id: '${file['id']}',
  name: '${file['name']}',
  path: '${file['path']}',
  size: number(file['size']).toInt(),
  progress: number(file['progress']),
  video: file['mediaKind'] == 'video',
);

/// Where a release being added belongs: its subject, episode and cover, and
/// the groups it is credited to.
typedef ReleasePlace = ({
  int? subjectId,
  int? episodeId,
  String? coverUrl,
  List<String> releaseGroups,
});

/// Places an existing [task], added again with [subjectId] and [episodeId],
/// under them when it has none: a torrent first added by hand and later
/// chosen from a subject joins that subject. A subject or episode the task
/// already has is kept, and an episode is taken only from its own subject.
/// True when the task changed.
bool backfillPlace(
  Json task,
  int? subjectId,
  int? episodeId,
  String? coverUrl,
) {
  var changed = false;
  if (subjectId != null && task['subjectId'] == null) {
    task['subjectId'] = subjectId;
    if (task['coverUrl'] == null && coverUrl != null) {
      task['coverUrl'] = coverUrl;
    }
    changed = true;
  }
  if (episodeId != null &&
      task['episodeId'] == null &&
      task['subjectId'] == subjectId) {
    task['episodeId'] = episodeId;
    changed = true;
  }
  return changed;
}

/// Cover of a subject whose detail is cached locally, for tasks added
/// without one.
Future<String?> cachedCover(AppStore store, int? subjectId) async {
  if (subjectId == null) return null;
  final cover = (await cachedSubjectDetail(store, subjectId))?['coverUrl'];
  return cover is String && cover.isNotEmpty ? cover : null;
}
