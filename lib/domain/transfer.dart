import 'dart:typed_data';

import '../core/labeled.dart';
import 'sources.dart';

enum CacheMethod implements Labeled {
  bt('BT'),
  pikpak('PikPak'),
  online('在线');

  const CacheMethod(this.label);
  @override
  final String label;
}

enum DownloadStatus {
  metadata,
  checking,
  queued,
  downloading,
  seeding,
  completed,
  paused,
  failed,
}

/// [trimmed] once some files were deleted, which leaves the rest as plain
/// cached files.
enum SeedStop { manual, ratio, time, disabled, trimmed }

enum TaskToggle { pause, resume, stopSeeding, resumeSeeding }

class DownloadFile {
  const DownloadFile({
    required this.id,
    required this.name,
    required this.path,
    required this.size,
    required this.progress,
    required this.video,
  });
  final String id;
  final String name;
  final String path;
  final int size;
  final double progress;
  final bool video;
}

/// Null fields are not known yet.
class SwarmStats {
  const SwarmStats({
    this.peers = 0,
    this.knownPeers,
    this.trackers,
    this.workingTrackers,
    this.failedTrackers,
    this.dhtNodes,
  });
  final int peers;
  final int? knownPeers;
  final int? trackers;
  final int? workingTrackers;
  final int? failedTrackers;
  final int? dhtNodes;
}

class DownloadTask {
  const DownloadTask({
    required this.id,
    required this.method,
    required this.title,
    required this.status,
    required this.progress,
    required this.createdAt,
    this.subjectId,
    this.episodeId,
    this.coverUrl,
    this.releaseGroups = const [],
    this.downloadSpeed = 0,
    this.uploadSpeed = 0,
    this.totalBytes = 0,
    this.uploadedBytes = 0,
    this.seedSeconds = 0,
    this.errorMessage,
    this.persistenceError,
    this.seedingStopped = false,
    this.seedStop,
    this.trimmed = false,
    this.swarm = const SwarmStats(),
    this.files = const [],
    this.cloudProgress,
    this.source,
    this.fingerprint,
    this.cutOffFrom,
  });
  final String id;
  final String title;
  final CacheMethod method;
  final DownloadStatus status;
  final double progress;

  final DateTime createdAt;
  final double seedSeconds;
  final int? subjectId;
  final int? episodeId;
  final String? coverUrl;
  final String? errorMessage;
  final String? persistenceError;
  final List<String> releaseGroups;
  final int downloadSpeed;
  final int uploadSpeed;
  final int totalBytes;
  final int uploadedBytes;
  final bool seedingStopped;
  final SeedStop? seedStop;

  /// Finished, with some files deleted since; adding the resource again fetches
  /// them.
  final bool trimmed;
  final SwarmStats swarm;
  final List<DownloadFile> files;

  /// PikPak's own download into the drive, while it still runs.
  final double? cloudProgress;

  /// The online source and line an online download saves.
  final String? source;

  /// The info hash for BT and PikPak, the source and entry for online tasks.
  final String? fingerprint;

  /// The source, or `pikpak`, that the network kept a failed task from; null
  /// when it failed otherwise.
  final String? cutOffFrom;

  bool get complete => progress >= 1;
  bool get cloud => method == CacheMethod.pikpak;

  bool get seeds => method == CacheMethod.bt;

  /// Null while verifying and when nothing is left to do. A PikPak or online
  /// task with every byte that failed putting its file in place resumes, which
  /// tries that again.
  TaskToggle? get toggle {
    final resumable =
        status == DownloadStatus.paused ||
        status == DownloadStatus.failed ||
        (status == DownloadStatus.completed && seedingStopped);
    if (status == DownloadStatus.checking) return null;
    if (!complete || (!seeds && status == DownloadStatus.failed)) {
      return resumable ? TaskToggle.resume : TaskToggle.pause;
    }
    if (!seeds) return null;
    if (resumable) return TaskToggle.resumeSeeding;
    return status == DownloadStatus.seeding || status == DownloadStatus.queued
        ? TaskToggle.stopSeeding
        : null;
  }

  bool get playable =>
      status != DownloadStatus.checking && status != DownloadStatus.failed;
  List<DownloadFile> get videos => [
    for (final file in files)
      if (file.video) file,
  ];
}

class TransferSnapshot {
  const TransferSnapshot([this.tasks = const []]);
  final List<DownloadTask> tasks;

  DownloadTask? task(String id) =>
      tasks.where((task) => task.id == id).firstOrNull;
  List<DownloadTask> forSubject(int? subjectId) => subjectId == null
      ? const []
      : [
          for (final task in tasks)
            if (task.subjectId == subjectId) task,
        ];
}

class TransferMedia {
  const TransferMedia({
    required this.file,
    required this.incomplete,
    this.subjectId,
    this.episodeId,
    this.streamUrl,
    this.headers,
    this.streamId,
    this.audioPath,
    this.danmaku,
    this.online,
  });
  final DownloadFile file;
  final bool incomplete;
  final int? subjectId;
  final int? episodeId;

  /// The separate audio track of a saved online stream.
  final String? audioPath;

  /// (provider, locator), as the saved online stream supplied it.
  final (String, String)? danmaku;

  /// Set by [Transfer.openMedia] while an online download is incomplete: what
  /// plays from the source meanwhile.
  final ResolvedStream? online;

  /// Set by [Transfer.openMedia] when an incomplete file has to be streamed.
  final String? streamUrl;
  final Map<String, String>? headers;
  final int? streamId;

  TransferMedia streaming(
    String url, {
    Map<String, String>? headers,
    int? id,
  }) => TransferMedia(
    file: file,
    incomplete: incomplete,
    subjectId: subjectId,
    episodeId: episodeId,
    streamUrl: url,
    headers: headers,
    streamId: id,
  );

  TransferMedia playingOnline(ResolvedStream stream) => TransferMedia(
    file: file,
    incomplete: incomplete,
    subjectId: subjectId,
    episodeId: episodeId,
    online: stream,
  );
}

/// Reported, not retried with another transfer the user did not choose.
class TransferUnavailable implements Exception {
  const TransferUnavailable(this.message);
  final String message;
  @override
  String toString() => message;
}

/// PikPak's index of the content it can deliver at once.
abstract interface class CloudIndex {
  bool get available;

  /// A torrent held downloads from PikPak's CDN without a cloud download first.
  Future<bool> holds(String infoHash);
}

abstract interface class Transfer {
  CacheMethod get method;

  String get directory;

  Stream<void> get changes;

  /// Finished tasks whose files were all deleted from disk are removed.
  Future<void> initialize();
  List<DownloadTask> tasks();
  bool contains(String id);
  Future<void> pause(String id);
  Future<void> resume(String id);
  Future<void> remove(String id);

  /// Throws [StateError] when no video can be played yet.
  TransferMedia media(String id, {String? fileId});
  Future<TransferMedia> openMedia(String id, {String? fileId});

  void releaseStreamsExcept(int? keep);

  /// Sorted `[start, end)` byte ranges on disk; null for a stream this transfer
  /// did not open.
  List<(int, int)>? streamedRanges(int streamId);
  Future<void> close();
}

abstract interface class TorrentTransfer implements Transfer {
  Future<DownloadTask> addMagnet(
    Uri magnet, {
    String? title,
    int? subjectId,
    int? episodeId,
    String? coverUrl,
    List<String> releaseGroups,
  });
  Future<DownloadTask> addTorrent(
    Uint8List bytes,
    String name, {
    int? subjectId,
    int? episodeId,
    String? coverUrl,
    List<String> releaseGroups,
  });

  /// Leaves a finished task [DownloadTask.trimmed].
  Future<void> removeFiles(String id, Set<String> fileIds);
}

/// A transfer slow to start, readied when a task is likely to follow.
abstract interface class PreparedTransfer {
  void prepare();
}

/// Entries are read again from the source whenever their links expire.
abstract interface class OnlineTransfer implements Transfer {
  Future<DownloadTask> addOnline(
    StreamRef ref, {
    required String title,
    required String source,
    int? subjectId,
    int? episodeId,
    String? coverUrl,
  });
}

/// The user picks one in the cache list rather than waiting for one.
class MultipleVideos extends StateError {
  MultipleVideos() : super('资源包含多个视频，请在缓存列表中选择具体文件');
}
