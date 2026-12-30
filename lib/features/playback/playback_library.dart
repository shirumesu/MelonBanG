import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/json.dart';
import '../../core/store.dart';
import '../../domain/catalog.dart';
import '../../domain/playback_session.dart';
import '../../domain/sources.dart';
import '../../domain/transfer.dart';
import '../acquisition/title_matching.dart';
import '../downloads/download_repository.dart';

/// Saved position of an episode.
typedef EpisodeProgress = ({double position, double duration, bool completed});

/// A recently watched, unfinished episode, here or on a device whose places
/// synced here. It need not have a cache: playing it picks a source as any
/// episode does, and the place is kept by episode, whatever played it.
class PlaybackResume {
  const PlaybackResume({
    required this.subject,
    required this.episodeId,
    required this.position,
    required this.duration,
    this.episodeSort,
  });
  final Subject subject;
  final int episodeId;
  final double position;
  final double duration;
  final String? episodeSort;

  /// Whether it played long enough to be watching, not a look: such a
  /// place is resumed even away from the episode the watched marks lead to.
  bool get engaged =>
      position >= 180 || (duration > 0 && position >= duration * .15);
}

class PlaybackLibrary {
  PlaybackLibrary(this.store, this.downloads, this.catalog);
  final AppStore store;

  static const progressScope = 'playback_progress';

  /// Fires as an episode's place is saved here, every few seconds while it
  /// plays.
  final progressChanges = StreamController<void>.broadcast(sync: true);
  final DownloadRepository downloads;
  final Catalog catalog;
  Future<PlaybackSession> fromDownload(
    String id, {
    String? fileId,
    int? subjectId,
    int? episodeId,
  }) async {
    final media = await downloads.openMedia(id, fileId: fileId);
    final resolvedSubjectId = subjectId ?? media.subjectId;
    var resolvedEpisodeId = episodeId ?? media.episodeId;
    // A video of a batch plays as the episode its name gives.
    if (resolvedEpisodeId == null && resolvedSubjectId != null) {
      if ((
            await catalog.cached(resolvedSubjectId),
            downloads.snapshot().task(id),
          )
          case (final subject?, final task?)) {
        resolvedEpisodeId = episodeFiles(subject, task).entries
            .where((entry) => entry.value.id == media.file.id)
            .firstOrNull
            ?.key;
      }
    }
    if (media.online case final stream?) {
      return online(
        stream,
        subjectId: resolvedSubjectId,
        episodeId: resolvedEpisodeId,
        title: downloads.snapshot().task(id)?.title,
      );
    }
    final path = media.file.path;
    final streamUrl = media.streamUrl;
    if (streamUrl == null && !File(path).existsSync()) {
      throw StateError(
        await downloads.forgetDeleted(id) ? '视频文件已被删除，已从缓存中移除' : '视频文件不存在',
      );
    }
    return PlaybackSession(
      id: newId(),
      title: p.basename(path),
      path: path,
      url: streamUrl ?? Uri.file(path).toString(),
      audioUrl: switch (media.audioPath) {
        final audio? => Uri.file(audio).toString(),
        null => null,
      },
      danmaku: media.danmaku,
      headers: media.headers ?? const {},
      resumeKey: 'download:$id:${media.file.id}',
      streamId: media.streamId,
      subjectId: resolvedSubjectId,
      episodeId: resolvedEpisodeId,
      downloadId: id,
      fileId: media.file.id,
      fileSize: media.file.size,
      remote: streamUrl != null,
    );
  }

  PlaybackSession online(
    ResolvedStream stream, {
    int? subjectId,
    int? episodeId,
    String? title,
  }) => PlaybackSession(
    id: newId(),
    title: title ?? '在线视频',
    url: stream.url,
    headers: stream.headers,
    playlist: stream.playlist,
    audioUrl: stream.audioUrl,
    danmaku: stream.danmakuProvider == null
        ? null
        : (stream.danmakuProvider!, '${stream.danmakuLocator}'),
    resumeKey: subjectId != null && episodeId != null
        ? 'online:$subjectId:$episodeId'
        : null,
    subjectId: subjectId,
    episodeId: episodeId,
    remote: true,
    standalone: subjectId == null || episodeId == null,
  );

  /// Binds a cached file that opened as an episode to it, so the episode
  /// plays that file first.
  Future<void> activate(PlaybackSession session) async {
    final subjectId = session.subjectId;
    final episodeId = session.episodeId;
    if (subjectId == null || episodeId == null) return;
    if (session.downloadId case final downloadId?) {
      await store.put('episode_files', '$subjectId:$episodeId', {
        'downloadId': downloadId,
        'fileId': session.fileId,
      });
    }
  }

  Future<EpisodeProgress?> progress(int subjectId, int episodeId) async {
    final saved = await store.get(progressScope, '$subjectId:$episodeId');
    return saved == null ? null : _progress(saved);
  }

  /// Forgets where every episode was left, or those last played before
  /// [before].
  Future<void> clearProgress({DateTime? before}) async {
    await store.clear(const [progressScope], before: before);
    progressChanges.add(null);
  }

  static EpisodeProgress _progress(Json row) => (
    position: number(row['positionSeconds']),
    duration: number(row['durationSeconds']),
    completed: row['completed'] == true,
  );

  /// The episodes of [subjectId] a download or bound file plays now, worked
  /// out in one pass over the subject's downloads.
  Future<Set<int>> playableEpisodes(int subjectId) async {
    final subject = await catalog.cached(subjectId);
    final bindings = await store.entries(
      'episode_files',
      idPrefix: '$subjectId:',
      ordered: false,
    );
    // Each episode's videos: a batch's file named after it, else a task
    // cached for it.
    final candidates = <int, List<(String, String?)>>{};
    for (final task in downloads.snapshot().forSubject(subjectId)) {
      final files = subject == null
          ? const <int, DownloadFile>{}
          : episodeFiles(subject, task);
      for (final MapEntry(key: episodeId, value: file) in files.entries) {
        (candidates[episodeId] ??= []).add((task.id, file.id));
      }
      if (task.episodeId case final int episodeId
          when !files.containsKey(episodeId)) {
        (candidates[episodeId] ??= []).add((task.id, null));
      }
    }
    final ids = <int>{
      ...candidates.keys,
      for (final key in bindings.keys) int.parse(key.split(':').last),
    };
    final available = <int>{};
    for (final id in ids) {
      // A bound file that no longer plays, as after deleting it from a
      // batch, leaves the episode to its other downloads, such as one
      // cached later.
      final binding = bindings['$subjectId:$id'];
      if (binding?['downloadId'] case final String downloadId
          when downloads.contains(downloadId)) {
        final fileId = binding!['fileId'] as String?;
        if (_playable(() => downloads.media(downloadId, fileId: fileId))) {
          available.add(id);
          continue;
        }
      }
      for (final (taskId, fileId)
          in candidates[id] ?? const <(String, String?)>[]) {
        if (_playable(() => downloads.media(taskId, fileId: fileId))) {
          available.add(id);
          break;
        }
      }
    }
    return available;
  }

  /// Whether [media] names a video that plays now: one still downloading
  /// streams, a finished one needs its file. A download that cannot supply
  /// it, not yet knowing its files or checking them, says so with a
  /// [StateError].
  bool _playable(TransferMedia Function() media) {
    final TransferMedia found;
    try {
      found = media();
    } on Object catch (e) {
      if (e is! StateError) rethrow;
      return false;
    }
    return found.incomplete || File(found.file.path).existsSync();
  }

  /// The episode of [subjectId] that played last, with its saved progress.
  Future<({int episodeId, EpisodeProgress progress})?> lastPlayed(
    int subjectId,
  ) async {
    final page = await store.entries(
      progressScope,
      idPrefix: '$subjectId:',
      limit: 1,
    );
    return switch (page.entries.firstOrNull) {
      MapEntry(:final key, :final value) => (
        episodeId: int.parse(key.split(':').last),
        progress: _progress(value),
      ),
      null => null,
    };
  }

  /// When an episode of each subject last played, most recent first.
  Future<Map<int, DateTime>> playedSubjects() async {
    final played = <int, DateTime>{};
    for (final MapEntry(:key, :value) in (await store.updatedAt(
      progressScope,
    )).entries) {
      if (int.tryParse(key.split(':').first) case final id?) {
        played.putIfAbsent(id, () => value);
      }
    }
    return played;
  }

  /// The latest unfinished episode of each recently played subject; with
  /// [accept], a subject whose latest one it rejects is left out.
  Future<List<PlaybackResume>> recent({
    int limit = 8,
    int? forSubject,
    Future<bool> Function(Subject subject, int episodeId)? accept,
  }) async {
    final result = <PlaybackResume>[];
    final subjects = <int>{};
    if (limit <= 0) return result;
    const pageSize = 32;
    for (var offset = 0; ; offset += pageSize) {
      final page = await store.entries(
        progressScope,
        idPrefix: forSubject == null ? null : '$forSubject:',
        limit: pageSize,
        offset: offset,
      );
      for (final entry in page.entries) {
        final parts = entry.key.split(':');
        final subjectId = int.parse(parts.first);
        final episodeId = int.parse(parts.last);
        final (:position, :duration, :completed) = _progress(entry.value);
        if (subjects.contains(subjectId) ||
            completed ||
            position <= 0 ||
            duration <= position) {
          continue;
        }
        final detail =
            await catalog.cached(subjectId) ?? Subject(id: subjectId);
        subjects.add(subjectId);
        if (accept != null && !await accept(detail, episodeId)) continue;
        result.add(
          PlaybackResume(
            subject: detail,
            episodeId: episodeId,
            position: position,
            duration: duration,
            episodeSort: detail.episode(episodeId)?.number,
          ),
        );
        if (result.length >= limit) return result;
      }
      if (page.length < pageSize) break;
    }
    return result;
  }

  Future<void> save(
    PlaybackSession session,
    double position,
    double duration,
    bool ended,
  ) async {
    if (!position.isFinite ||
        position < 0 ||
        !duration.isFinite ||
        duration <= 0) {
      return;
    }
    if (session.subjectId == null || session.episodeId == null) return;
    await store.put(
      progressScope,
      '${session.subjectId}:${session.episodeId}',
      {
        'positionSeconds': ended ? 0 : position.clamp(0, duration),
        'durationSeconds': duration,
        'completed': ended,
      },
    );
    progressChanges.add(null);
  }
}
