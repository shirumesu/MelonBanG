import 'catalog.dart';

/// The day in UTC+8, the schedule's time zone.
DateTime shanghaiDay(DateTime instant) {
  final time = _shanghai(instant);
  return DateTime.utc(time.year, time.month, time.day);
}

/// UTC+8, as 09:05.
String shanghaiClock(DateTime instant) {
  final time = _shanghai(instant);
  return '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
}

/// A UTC value whose fields read UTC+8.
DateTime _shanghai(DateTime instant) =>
    instant.toUtc().add(const Duration(hours: 8));

/// `timed` when the schedule gives the hour, otherwise `at` is the start of
/// the air date.
typedef Release = ({DateTime at, bool timed});

/// Bangumi's air date decides the day, so a skipped week stays right; the
/// weekly [airings] only add the time when one falls within a day of it.
Release? episodeRelease(Episode episode, List<DateTime> airings) {
  final date = episode.aired;
  if (date == null) return null;
  final day = DateTime.utc(date.year, date.month, date.day);
  DateTime? timed;
  var nearest = 2;
  for (final at in airings) {
    final gap = shanghaiDay(at).difference(day).inDays.abs();
    if (gap < nearest) {
      nearest = gap;
      timed = at;
    }
  }
  return timed == null ? (at: date, timed: false) : (at: timed, timed: true);
}

bool episodeAired(Episode episode, List<DateTime> airings) =>
    !(episodeRelease(episode, airings)?.at.isAfter(DateTime.now()) ?? false);

DateTime seasonStart(DateTime at) =>
    DateTime(at.year, (at.month - 1) ~/ 3 * 3 + 1);
