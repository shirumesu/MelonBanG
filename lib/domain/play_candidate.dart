import 'sources.dart';
import 'torrent_identity.dart';
import 'transfer.dart';

enum PlayKind {
  local('本地'),
  online('在线'),
  bt('BT'),
  pikpak('PikPak');

  const PlayKind(this.label);
  final String label;
}

sealed class PlayTarget {
  const PlayTarget();
}

/// A file of an existing BT or PikPak cache task.
final class DownloadTarget extends PlayTarget {
  const DownloadTarget(this.downloadId, this.fileId, this.task);
  final String downloadId;
  final String? fileId;
  final DownloadTask task;
}

/// An online entry, or an upload whose part still has to be chosen.
final class OnlineTarget extends PlayTarget {
  const OnlineTarget({
    required this.candidateId,
    this.ref,
    this.chooseFrom,
    this.description,
  });
  final String candidateId;
  final StreamRef? ref;
  final SourceSubject? chooseFrom;
  final String? description;
}

/// A torrent that is enqueued before playback starts.
final class ReleaseTarget extends PlayTarget {
  const ReleaseTarget(this.candidate);
  final ReleaseCandidate candidate;
}

class PlayCandidate {
  PlayCandidate({
    required this.kind,
    required this.provider,
    required this.title,
    required this.target,
    required this.instant,
    this.line = '',
    this.providerLabel,
    this.quality,
    this.languages = const {},
    this.possibleMatch = false,
    this.health = 0,
    this.order = 0,
  });

  final PlayKind kind;
  final String provider;
  final String title;
  final String line;
  final String? quality;
  final String? providerLabel;
  final Set<String> languages;
  final PlayTarget target;
  final bool instant;
  final bool possibleMatch;
  final int order;
  int health;

  /// The same however a torrent's groups are enriched. Worked out once, since
  /// ranking reads it often and a torrent's identity parses its whole locator.
  late final String id = switch (target) {
    DownloadTarget(:final downloadId, :final fileId) =>
      '${kind.name}:$provider:$line:$downloadId:${fileId ?? ''}',
    OnlineTarget(:final candidateId) =>
      '${kind.name}:$provider:$line:$candidateId',
    ReleaseTarget(:final candidate) =>
      '${kind.name}:$provider:${torrentIdentity(candidate.release.locator)}',
  };

  /// One torrent may come from several index sites, and a PikPak copy from the
  /// sites listing its torrent.
  List<String> get providers => switch (target) {
    ReleaseTarget(:final candidate) => [
      candidate.sourceId,
      ...candidate.otherSources,
    ],
    DownloadTarget() || OnlineTarget() => [provider],
  };

  /// Where the source comes from; [continuityKey] starts with it.
  String get family => kind == PlayKind.online
      ? 'online'
      : switch (target) {
          DownloadTarget(:final task) => task.method.name,
          OnlineTarget() || ReleaseTarget() => kind.name,
        };

  String get continuityKey => kind == PlayKind.online
      ? 'online:$provider:$line'
      : '$family:$line:${quality ?? ''}';

  String get site => providerLabel ?? provider;

  String get sourceName => [
    if (line.isNotEmpty)
      if (int.tryParse(line) == null) line else '线路 $line',
    ?quality,
  ].join('  ');

  String get sourceLabel =>
      [if (sourceName.isNotEmpty) sourceName, site].join('  ');
}
