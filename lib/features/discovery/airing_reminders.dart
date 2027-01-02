import 'dart:async';

import '../../core/notices.dart';
import '../../domain/catalog.dart';
import '../../domain/episode_release.dart';

/// Tells when a new episode of a show being watched airs, for the shows no
/// running subscription caches: those tell once the episode is cached instead.
/// An airing from before the app started is not told.
class AiringReminders {
  AiringReminders({
    required this.calendar,
    required this.watching,
    required this.subscribed,
    required this.episodes,
    required this.enabled,
    required this.reloadCalendar,
    required this.notices,
    required this.onOpen,
  });

  final List<ScheduleDay> Function() calendar;

  final List<Subject> Function() watching;

  /// Whether a running subscription caches the show.
  final bool Function(int subjectId) subscribed;

  /// Null until the show's detail is known.
  final List<Episode>? Function(int subjectId) episodes;
  final bool Function() enabled;

  /// The schedule covers only seven days from the one it was loaded on.
  final Future<void> Function() reloadCalendar;
  final Notices notices;

  final void Function(Subject subject) onOpen;

  /// How late a reminder may still come, as after the computer slept
  /// through the airing.
  static const _late = Duration(hours: 6);

  static const _reload = Duration(hours: 6);

  Timer? _timer;
  late DateTime _since;
  late DateTime _loaded;
  final _told = <String>{};

  void start() {
    _since = _loaded = DateTime.now();
    // A timer per airing would stop while the computer sleeps; the clock does
    // not.
    _timer = Timer.periodic(const Duration(minutes: 1), (_) => check());
  }

  void check() {
    final now = DateTime.now();
    final since = _since;
    _since = now;
    if (now.difference(_loaded) >= _reload) {
      _loaded = now;
      unawaited(reloadCalendar());
    }
    if (!enabled()) return;
    final watched = {for (final item in watching()) item.id: item};
    for (final day in calendar()) {
      for (final item in day.items) {
        final at = item.airingAt;
        if (at == null ||
            !at.isAfter(since) ||
            at.isAfter(now) ||
            now.difference(at) > _late) {
          continue;
        }
        final show = watched[item.id];
        if (show == null || subscribed(item.id)) continue;
        if (!_told.add('${item.id}@${at.toIso8601String()}')) continue;
        final episode = _episodeAt(item.id, at);
        notices.show(
          Notice(
            '${episode?.label ?? '新一话'}已更新',
            detail: show.title,
            key: 'airing:${item.id}',
            onOpen: () => onOpen(show),
            actions: [NoticeAction('番剧详情', () => onOpen(show))],
          ),
        );
      }
    }
  }

  /// The main episode dated nearest the day of [at], within a day.
  Episode? _episodeAt(int subjectId, DateTime at) {
    final day = shanghaiDay(at);
    Episode? nearest;
    var gap = 2;
    for (final episode in episodes(subjectId) ?? const <Episode>[]) {
      final date = episode.aired;
      if (!episode.main || date == null) continue;
      final days = DateTime.utc(
        date.year,
        date.month,
        date.day,
      ).difference(day).inDays.abs();
      if (days < gap) {
        gap = days;
        nearest = episode;
      }
    }
    return nearest;
  }

  void dispose() => _timer?.cancel();
}
