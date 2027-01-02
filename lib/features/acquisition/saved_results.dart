import '../../domain/play_candidate.dart';
import '../../domain/torrent_identity.dart';
import '../../domain/transfer.dart';

typedef SavedContent = (CacheMethod method, String fingerprint);

/// [snapshot]'s tasks by what they save. A torrent some files of which were
/// deleted is left out: adding it again fetches them.
Map<SavedContent, DownloadTask> tasksByContent(TransferSnapshot snapshot) => {
  for (final task in snapshot.tasks)
    if (task.fingerprint case final fingerprint? when !task.trimmed)
      (task.method, fingerprint): task,
};

/// Null for a cached file, and for an upload whose part is yet to be chosen.
SavedContent? savedContent(PlayCandidate candidate) =>
    switch (candidate.target) {
      ReleaseTarget(candidate: final found) => (
        releaseMethod(candidate),
        torrentIdentity(found.release.locator),
      ),
      OnlineTarget(:final ref?) => (CacheMethod.online, ref.key),
      OnlineTarget() || DownloadTarget() => null,
    };

CacheMethod releaseMethod(PlayCandidate candidate) =>
    candidate.kind == PlayKind.pikpak ? CacheMethod.pikpak : CacheMethod.bt;
