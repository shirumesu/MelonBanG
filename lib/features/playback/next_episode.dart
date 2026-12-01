import '../../domain/catalog.dart';
import 'playback_library.dart';

/// Whether [resume] continues [episode] from a saved position.
bool resumesAt(PlaybackResume? resume, Episode episode) =>
    resume?.episodeId == episode.id && (resume?.position ?? 0) > 0;

/// Which of [episodes] a play button leads to: the main episodes and the
/// specials aired after the run. Specials within the run are left to
/// autoplay.
List<bool> offeredNext(List<Episode> episodes) {
  final last = episodes.lastIndexWhere((e) => e.main);
  return [for (final (i, e) in episodes.indexed) e.main || i > last];
}

/// The episode a subject's play button opens, given the [watched] ones:
/// the first unwatched one [offeredNext] past the furthest watched one,
/// since a gap before it is more often watched elsewhere than skipped; else
/// the first unwatched, else the last main episode. The episode to [resume]
/// wins when it is that one or was played for a while, a special too.
Episode? nextEpisode(
  List<Episode> episodes, {
  required Set<int> watched,
  required PlaybackResume? resume,
}) {
  final last = episodes.lastIndexWhere((e) => e.main);
  final offered = offeredNext(episodes);
  final furthest = episodes.lastIndexWhere((e) => watched.contains(e.id));
  final unwatched = episodes.indexed.where(
    (e) => offered[e.$1] && !watched.contains(e.$2.id),
  );
  final next =
      (unwatched.where((e) => e.$1 > furthest).firstOrNull ??
              unwatched.firstOrNull)
          ?.$2 ??
      (last < 0 ? episodes.firstOrNull : episodes[last]);
  final resumed = episodes.where((e) => resumesAt(resume, e)).firstOrNull;
  return resumed != null && (resumed == next || resume!.engaged)
      ? resumed
      : next;
}
