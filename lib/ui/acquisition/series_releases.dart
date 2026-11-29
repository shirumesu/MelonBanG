import '../../domain/catalog.dart';
import '../../domain/play_candidate.dart';
import '../../domain/resource_title.dart';
import '../../domain/sources.dart';
import '../../features/acquisition/resource_results.dart';
import '../../features/playback/play_ranking.dart';
import 'resource_labels.dart';

/// How the releases of one version of a result series line up with the
/// subject's episodes.
extension SeriesReleases on ResourceResults {
  /// Releases in episode order, a batch of episodes released only in it
  /// where its range starts (1、2、合集 03–05、6); a batch holding any
  /// episode released singly too follows them all, as another way to get
  /// them.
  List<ResourceMember> inEpisodeOrder(List<ResourceMember> members) {
    final single = {
      for (final member in members)
        if (!member.$2.batch) ...episodesOf(member).map((e) => e.id),
    };
    bool alternative(ResourceMember member) {
      final held = episodesOf(member);
      return member.$2.batch && held.any((e) => single.contains(e.id));
    }

    double startOf(ResourceMember member) =>
        episodesOf(member).firstOrNull?.sort ??
        member.$2.episode ??
        double.tryParse(
          RegExp(r'^\d+').stringMatch(member.$2.episodeLabel ?? '') ?? '',
        ) ??
        0;
    return [...members]..sort((a, b) {
      for (final order in [
        (alternative(a) ? 1 : 0).compareTo(alternative(b) ? 1 : 0),
        startOf(a).compareTo(startOf(b)),
        (a.$2.batch ? 1 : 0).compareTo(b.$2.batch ? 1 : 0),
      ]) {
        if (order != 0) return order;
      }
      return 0;
    });
  }

  /// Each episode number with the best-ranked single release holding it
  /// and the subject's episode, else the best-ranked batch holding it: a
  /// group's batches fill in what it released no single episode of.
  Map<double, (PlayCandidate, Episode?)> releasesByEpisode(
    List<ResourceMember> members,
  ) {
    final found = <double, (PlayCandidate, Episode?)>{};
    for (final batch in [false, true]) {
      for (final member in members) {
        if (member.$2.batch != batch) continue;
        final held = episodesOf(member);
        if (member.$2.episode case final number? when held.isEmpty) {
          found.putIfAbsent(number, () => (member.$1, null));
        }
        for (final episode in held) {
          found.putIfAbsent(episode.sort, () => (member.$1, episode));
        }
      }
    }
    return found;
  }

  /// The release to download for each of the subject's episode ids.
  Map<int, PlayCandidate> downloadOptions(List<ResourceMember> members) => {
    for (final (candidate, episode) in releasesByEpisode(members).values)
      if (episode != null) episode.id: candidate,
  };
}

/// The total size of the distinct releases among [candidates] that state
/// one; null when none does.
int? totalReleaseBytes(Iterable<PlayCandidate> candidates) {
  final bytes = [
    for (final candidate in candidates.toSet())
      if (candidate.target case ReleaseTarget(
        candidate: ReleaseCandidate(:final release),
      ))
        releaseBytes(release),
  ].nonNulls;
  return bytes.isEmpty ? null : bytes.reduce((a, b) => a + b);
}

/// The latest publish date among the releases of [members] that state one.
String? latestReleaseDate(List<ResourceMember> members) => ([
  for (final (candidate, _, _) in members)
    if (candidate.target case ReleaseTarget(
      candidate: ReleaseCandidate(:final release),
    ))
      resourceDateLabel(release),
].where((date) => date != '—').toList()..sort()).lastOrNull;

/// The labels of a series shown in several versions: its best release's,
/// less what the version names already say, such as the quality of
/// `CR 1080p` against `CR AI 4K`, then the version names.
List<String> seriesVersionLabels(
  ResourceTitleInfo info,
  Iterable<String> versions,
) {
  final stated = info.subtitles.split('|').toSet();
  final named = {for (final name in versions) ...name.split(' ')};
  return [
    ...info.labels.where(
      (label) =>
          !stated.contains(label) &&
          !named.contains(label == 'AI 超分' ? 'AI' : label),
    ),
    ...versions,
  ];
}
