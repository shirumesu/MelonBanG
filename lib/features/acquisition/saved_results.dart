import '../../domain/play_candidate.dart';
import '../../domain/torrent_identity.dart';
import '../../domain/transfer.dart';

/// What a download saves: its method and [DownloadTask.fingerprint].
typedef SavedContent = (CacheMethod method, String fingerprint);

/// The tasks of [snapshot] by what they save, for a list of results to look
/// its own up in. A torrent some files of which were deleted is left out:
/// adding it again fetches them.
Map<SavedContent, DownloadTask> tasksByContent(TransferSnapshot snapshot) => {
  for (final task in snapshot.tasks)
    if (task.fingerprint case final fingerprint?
        when task.seedStop != SeedStop.trimmed)
      (task.method, fingerprint): task,
};

/// What downloading [candidate] saves; null for a cached file, and for an
/// upload whose part is yet to be chosen.
SavedContent? savedContent(PlayCandidate candidate) =>
    switch (candidate.target) {
      ReleaseTarget(candidate: final found) => (
        releaseMethod(candidate),
        torrentIdentity(found.release.locator),
      ),
      OnlineTarget(:final ref?) => (CacheMethod.online, ref.key),
      OnlineTarget() || DownloadTarget() => null,
    };

/// How a torrent result is downloaded: one PikPak holds through PikPak.
CacheMethod releaseMethod(PlayCandidate candidate) =>
    candidate.kind == PlayKind.pikpak ? CacheMethod.pikpak : CacheMethod.bt;
