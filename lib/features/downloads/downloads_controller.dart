import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../core/file_manager.dart';
import '../../domain/transfer.dart';
import 'download_repository.dart';

class DownloadsController {
  DownloadsController(this.downloads, {required this.stopSeeding}) {
    _accept(downloads.snapshot());
    _subscription = downloads.changes.stream.listen(_accept);
  }
  final DownloadRepository downloads;

  final Future<void> Function(String id) stopSeeding;
  late final StreamSubscription<TransferSnapshot> _subscription;

  final ValueNotifier<TransferSnapshot> snapshot = ValueNotifier(
    const TransferSnapshot(),
  );

  /// How many tasks still fetch data.
  final ValueNotifier<int> active = ValueNotifier(0);

  /// Bumped when the playable episodes may have changed.
  final ValueNotifier<int> availability = ValueNotifier(0);

  void _accept(TransferSnapshot value) {
    snapshot.value = value;
    active.value = value.tasks
        .where(
          (task) =>
              const {
                DownloadStatus.metadata,
                DownloadStatus.downloading,
                DownloadStatus.queued,
                DownloadStatus.checking,
              }.contains(task.status) &&
              !task.complete,
        )
        .length;
    availability.value = downloads.availabilityRevision;
  }

  Future<void> remove(String id) => downloads.remove(id);

  Future<void> removeFiles(String id, Set<String> fileIds) =>
      downloads.removeFiles(id, fileIds);

  Future<void> toggle(DownloadTask task) => switch (task.toggle) {
    TaskToggle.pause => downloads.pause(task.id),
    TaskToggle.resume || TaskToggle.resumeSeeding => downloads.resume(task.id),
    TaskToggle.stopSeeding => stopSeeding(task.id),
    null => Future.value(),
  };

  /// Selects the task's video, or its first file, in the system file manager;
  /// opens its folder while nothing is written yet. A finished task whose files
  /// were all deleted is removed instead.
  Future<void> reveal(DownloadTask task) async {
    if (await downloads.forgetDeleted(task.id)) {
      throw StateError('文件已被删除，已从缓存中移除');
    }
    final file = task.videos.firstOrNull ?? task.files.firstOrNull;
    if (file == null) throw StateError('还没有文件');
    for (final path in [file.path, '${file.path}.part']) {
      if (File(path).existsSync()) {
        await showInFileManager(p.normalize(path), select: true);
        return;
      }
    }
    final folder = p.dirname(file.path);
    if (Directory(folder).existsSync()) {
      await showInFileManager(p.normalize(folder));
      return;
    }
    throw StateError('文件尚未开始下载');
  }

  Future<void> close() => _subscription.cancel();
}
