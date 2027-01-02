import 'dart:math' as math;

import '../../domain/catalog.dart';
import '../../domain/release_traits.dart';
import '../../domain/resource_title.dart';
import '../../domain/sources.dart';
import '../../domain/torrent_identity.dart';
import '../acquisition/online_candidates.dart';
import '../acquisition/title_matching.dart';
import 'subscription.dart';

enum Verdict {
  download,
  otherGroup,
  known,
  batch,
  rebroadcast,
  unknownEpisode,
  filtered,
  revision,
  held,
  early,
  duplicate,
  unclear,
}

class ReleaseJudgement {
  const ReleaseJudgement(
    this.candidate,
    this.info, {
    required this.verdict,
    required this.reason,
    this.episode,
    this.replaces = false,
  });
  final Verdict verdict;
  final ReleaseCandidate candidate;
  final ResourceTitleInfo info;
  final Episode? episode;

  /// As the subscription's events show it.
  final String reason;
  bool get download => verdict == Verdict.download;

  /// A corrected release replacing the episode's unwatched cache.
  final bool replaces;

  /// Whether it is by a subscribed group; others go unmentioned.
  bool get ours => verdict != Verdict.otherGroup;

  String get identity => torrentIdentity(candidate.release.locator);
}

/// How often a show is checked while most groups release a new episode. An
/// episode's releases out within this of its first one count as found together.
const airingCheckInterval = Duration(minutes: 30);

/// What a check still caches: only episodes [wanted] and not [held] (cached
/// by the subscription or by hand), and no file [known] already.
/// [replaceable] episodes, by the title of their cached file, take that
/// group's corrected release when [revisions] allows.
class CachingNeeds {
  const CachingNeeds({
    required this.wanted,
    this.revisions = RevisionPolicy.skip,
    this.held = const {},
    this.replaceable = const {},
    this.known = const {},
  });
  final bool Function(Episode) wanted;
  final RevisionPolicy revisions;
  final Set<int> held;
  final Map<int, String> replaceable;
  final Set<String> known;
}

/// At most one release per episode is cached. An episode's files out within
/// [airingCheckInterval] of its first are chosen among together, so the choice
/// is the same whether a check finds each as it comes out or, after the
/// computer slept, all at once.
///
/// A release stating nothing for a selection counts only while the filter names
/// one group, whose releases word it their own way.
List<ReleaseJudgement> judgeReleases({
  required Subject subject,
  required SubscriptionFilter filter,
  required Iterable<ReleaseCandidate> candidates,
  required CachingNeeds needs,
  List<String> preferredGroups = const [],
  DateTime? Function(Episode)? aired,
}) {
  final described = _describe(candidates);
  final names = filter.smart
      ? [
          for (final record in smartGroups(
            _recordsOf(
              described,
              subject: subject,
              filter: filter,
              aired: aired ?? (_) => null,
              stated: true,
            ).values,
            preferredGroups,
          ))
            record.name,
        ]
      : filter.groupNames(preferredGroups);
  final judge = _ReleaseJudge(
    subject,
    filter,
    needs,
    names: names,
    preferredGroups: preferredGroups,
    subtitlesOf: described.subtitlesOf,
  );
  final dated =
      [
        for (final (candidate, info) in described.releases)
          (candidate, info, releasePublished(candidate.release.publishedAt)),
      ]..sort((a, b) {
        final x = a.$3;
        final y = b.$3;
        // Undated releases go last, keeping the order consistent.
        if (x == null || y == null) {
          return (x == null ? 1 : 0) - (y == null ? 1 : 0);
        }
        return x.compareTo(y);
      });
  for (final (candidate, info, _) in dated) {
    judge.judge(candidate, info);
  }
  <int>{...judge.exact.keys, ...judge.loose.keys}.forEach(judge.choose);
  return judge.judged;
}

typedef _Described = ({
  List<(ReleaseCandidate, ResourceTitleInfo)> releases,
  ResourceTitleInfo Function(ResourceTitleInfo) subtitlesOf,
});

_Described _describe(Iterable<ReleaseCandidate> candidates) {
  final releases = [
    for (final candidate in candidates)
      (
        candidate,
        describeResource(
          candidate.release.title,
          releaseGroups: candidate.release.releaseGroups,
        ),
      ),
  ];
  return (
    releases: releases,
    subtitlesOf: seriesSubtitles([for (final (_, info) in releases) info]),
  );
}

class _ReleaseJudge {
  _ReleaseJudge(
    this.subject,
    this.filter,
    this.needs, {
    required this.names,
    required this.preferredGroups,
    required this.subtitlesOf,
  });

  final Subject subject;
  final SubscriptionFilter filter;
  final CachingNeeds needs;
  final List<String> names;
  final List<String> preferredGroups;
  final ResourceTitleInfo Function(ResourceTitleInfo) subtitlesOf;

  // Preferred groups while none are set leave every group in.
  bool get anyGroup => filter.anyGroup || (!filter.smart && names.isEmpty);
  bool get loosely => !anyGroup && names.length == 1;
  final judged = <ReleaseJudgement>[];

  // By episode: releases meeting the filter, and those stating nothing for part
  // of it.
  final exact = <int, List<ReleaseJudgement>>{};
  final loose = <int, List<ReleaseJudgement>>{};

  void judge(ReleaseCandidate candidate, ResourceTitleInfo info) {
    final release = candidate.release;
    ReleaseJudgement skip(Verdict verdict, String reason, {Episode? episode}) =>
        ReleaseJudgement(
          candidate,
          info,
          verdict: verdict,
          reason: reason,
          episode: episode,
        );
    if (_unusable(release, info) case (final verdict, final reason)) {
      judged.add(skip(verdict, reason));
      return;
    }
    final episode = releaseEpisode(subject, info);
    if (episode == null) {
      judged.add(
        skip(
          Verdict.unknownEpisode,
          info.episode == null ? '认不出集数' : '对不上 Bangumi 的剧集',
        ),
      );
      return;
    }
    final gaps = filter.gaps(info, subtitlesOf);
    if (gaps == null || (gaps.isNotEmpty && !loosely)) {
      judged.add(
        skip(
          Verdict.filtered,
          gaps == null
              ? '${filter.failing(info, subtitlesOf)}不符合筛选'
              : '没写明${gaps.join('、')}',
          episode: episode,
        ),
      );
      return;
    }
    if (_unneeded(release, info, episode) case (final verdict, final reason)) {
      judged.add(skip(verdict, reason, episode: episode));
      return;
    }
    (gaps.isEmpty ? exact : loose)
        .putIfAbsent(episode.id, () => [])
        .add(skip(Verdict.download, '', episode: episode));
  }

  (Verdict, String)? _unusable(TorrentRelease release, ResourceTitleInfo info) {
    if (!anyGroup && !groupsMatch(creditedGroups(info), names)) {
      return (Verdict.otherGroup, '不是订阅的字幕组');
    }
    if (needs.known.contains(torrentIdentity(release.locator))) {
      return (Verdict.known, '已经缓存过这个文件');
    }
    if (info.batch) return (Verdict.batch, '合集');
    if (releaseRebroadcast(release.title)) {
      return (Verdict.rebroadcast, '重映，对应的是往期集');
    }
    return null;
  }

  (Verdict, String)? _unneeded(
    TorrentRelease release,
    ResourceTitleInfo info,
    Episode episode,
  ) {
    final label = episode.label;
    if (releaseRevision(release.title) && needs.held.contains(episode.id)) {
      if (needs.revisions == RevisionPolicy.skip) {
        return (Verdict.revision, '$label的修正版');
      }
      final cached = needs.replaceable[episode.id];
      if (cached == null) {
        return (Verdict.revision, '$label的修正版；这一集已经看过或不是订阅缓存的');
      }
      // Another group's v2 corrects that group's file, not the one cached.
      final cachedGroups = creditedGroups(describeResource(cached));
      if (cachedGroups.isNotEmpty &&
          !groupsMatch(creditedGroups(info), cachedGroups)) {
        return (Verdict.revision, '$label的修正版，但缓存的是别的字幕组的文件');
      }
    } else if (needs.held.contains(episode.id)) {
      return (Verdict.held, '$label已经有缓存');
    }
    if (!needs.wanted(episode)) return (Verdict.early, '$label在订阅之前播出');
    return null;
  }

  void choose(int episode) {
    final all = [...?exact[episode], ...?loose[episode]];
    final first = all
        .map(_checkedAt)
        .nonNulls
        .fold<DateTime?>(
          null,
          (first, at) => first == null || at.isBefore(first) ? at : first,
        );
    bool together(ReleaseJudgement option) => switch ((
      first,
      _checkedAt(option),
    )) {
      (final first?, final at?) => at.difference(first) <= airingCheckInterval,
      _ => true,
    };
    final later = all.where((option) => !together(option)).toList();
    final sure = [...?exact[episode]?.where(together)];
    final unsure = [...?loose[episode]?.where(together)];
    final options = sure.isNotEmpty ? sure : unsure;
    final label = options.first.episode!.label;
    if (sure.isEmpty && options.length > 1) {
      for (final option in [...options, ...later]) {
        judged.add(
          ReleaseJudgement(
            option.candidate,
            option.info,
            episode: option.episode,
            verdict: Verdict.unclear,
            reason: '$label有 ${options.length} 个没写清字幕或画质的文件，不知道该选哪个',
          ),
        );
      }
      return;
    }
    final chosen = _best(options);
    for (final option in [...options, ...later]) {
      final replaces = needs.held.contains(episode);
      judged.add(
        identical(option, chosen)
            ? ReleaseJudgement(
                option.candidate,
                option.info,
                episode: option.episode,
                verdict: Verdict.download,
                replaces: replaces,
                reason: replaces ? '$label的修正版，替换还没看的旧文件' : '符合筛选',
              )
            : ReleaseJudgement(
                option.candidate,
                option.info,
                episode: option.episode,
                verdict: Verdict.duplicate,
                reason: '$label已选定另一个文件',
              ),
      );
    }
  }

  // The first out, or the first group in order when following the preferred
  // ones. Of that group's files, the latest correction goes before the rest,
  // then the earliest with subtitles in a track of their own, else the
  // earliest. Files crediting no group count as one group's, as nothing tells
  // them apart.
  ReleaseJudgement _best(List<ReleaseJudgement> options) {
    final order = filter.preferred ? preferredGroups : const <String>[];
    int rank(ReleaseJudgement option) =>
        preferredGroupIndex(creditedGroups(option.info), order) ?? order.length;
    final best = options.map(rank).reduce(math.min);
    final ranked = options.where((option) => rank(option) == best);
    final group = creditedGroups(ranked.first.info);
    final versions = ranked.where((option) {
      final credited = creditedGroups(option.info);
      return group.isEmpty ? credited.isEmpty : groupsMatch(credited, group);
    }).toList();
    final corrected = versions
        .where((option) => releaseRevision(option.candidate.release.title))
        .toList()
        .reversed
        .toList();
    final pool = corrected.isEmpty ? versions : corrected;
    return pool
            .where(
              (option) => resourceSubtitleForms.any(
                subtitlesOf(option.info).subtitleForms.contains,
              ),
            )
            .firstOrNull ??
        pool.first;
  }
}

// When a check can tell apart what came out. A bare date says nothing of the
// hour, so such a release counts as out with the first.
DateTime? _checkedAt(ReleaseJudgement option) =>
    switch (option.candidate.release.publishedAt) {
      final raw? when raw.trim().length > 10 => releasePublished(raw),
      _ => null,
    };

/// What an online entry needs when a filter chooses no quality: a site's 720p
/// re-encode is no stand-in for a group's file.
const onlineQualities = {'4K', '1080p'};

/// The online entry cached for each episode [wanted], not [held] and without a
/// group's release [chosen]: the first of [releases] at a quality the filter
/// takes, or of [onlineQualities]. Entries state no group or subtitles, so
/// those choices leave them be.
Map<int, OnlineRelease> pickOnline({
  required SubscriptionFilter filter,
  required Iterable<OnlineRelease> releases,
  required bool Function(Episode) wanted,
  Set<int> held = const {},
  Set<int> chosen = const {},
}) {
  if (!filter.online) return const {};
  final picks = <int, OnlineRelease>{};
  for (final release in releases) {
    final id = release.episode.id;
    if (picks.containsKey(id) ||
        held.contains(id) ||
        chosen.contains(id) ||
        !wanted(release.episode)) {
      continue;
    }
    final takes = filter.qualities.isEmpty ? onlineQualities : filter.qualities;
    if (!takes.contains(release.quality)) continue;
    picks[id] = release;
  }
  return picks;
}

class GroupRecord {
  GroupRecord(this.name);

  /// As the first of its releases names it.
  final String name;

  /// Every group its releases credit, the title's leading bracket too.
  final credits = <String>{};

  /// Bangumi episode ids it released.
  final episodes = <int>{};

  /// How soon after airing each episode's first release came out, where the
  /// airing hour and publishing time are known.
  final delays = <int, Duration>{};

  Duration? get lag => _median(delays.values);
}

/// The groups releasing [subject] that meet [filter]'s quality and subtitles,
/// by [groupKey]. Batches and rebroadcasts say nothing of how a group follows
/// the show. With [stated], releases leaving part of the quality or subtitles
/// unstated count for nothing: raws stating no subtitles would otherwise win
/// the smart choice on speed alone.
Map<String, GroupRecord> groupRecords({
  required Subject subject,
  required SubscriptionFilter filter,
  required Iterable<ReleaseCandidate> candidates,
  required DateTime? Function(Episode) aired,
  bool stated = false,
}) => _recordsOf(
  _describe(candidates),
  subject: subject,
  filter: filter,
  aired: aired,
  stated: stated,
);

Map<String, GroupRecord> _recordsOf(
  _Described described, {
  required Subject subject,
  required SubscriptionFilter filter,
  required DateTime? Function(Episode) aired,
  required bool stated,
}) {
  final records = <String, GroupRecord>{};
  for (final (ReleaseCandidate(:release), info) in described.releases) {
    if (info.batch || releaseRebroadcast(release.title)) continue;
    final episode = releaseEpisode(subject, info);
    if (episode == null) continue;
    final gaps = filter.gaps(info, described.subtitlesOf);
    if (gaps == null || (stated && gaps.isNotEmpty)) continue;
    final raw = release.publishedAt ?? '';
    final published = raw.length > 10 ? releasePublished(raw) : null;
    final at = aired(episode);
    final delay = published == null || at == null
        ? null
        : published.difference(at);
    for (final name in info.groups) {
      final record =
          records.putIfAbsent(groupKey(name), () => GroupRecord(name))
            ..credits.addAll(creditedGroups(info))
            ..episodes.add(episode.id);
      if (delay != null && !delay.isNegative) {
        final earlier = record.delays[episode.id];
        if (earlier == null || delay < earlier) {
          record.delays[episode.id] = delay;
        }
      }
    }
  }
  return records;
}

typedef ReleaseFile = ({
  ReleaseCandidate candidate,
  ResourceTitleInfo info,
  Episode episode,
});

typedef ReleaseSurvey = ({
  Map<String, int> groups,
  Map<String, int> qualities,
  Map<String, int> subtitles,
  List<ReleaseFile> files,
  ResourceTitleInfo Function(ResourceTitleInfo) subtitlesOf,
});

/// What [candidates] offer a filter: how many releases each choice has, a group
/// under its most common spelling with its traditional and simplified ones
/// counted together, and the single-episode `files`, the earliest published
/// first.
ReleaseSurvey surveyReleases(
  Subject subject,
  Iterable<ReleaseCandidate> candidates,
) {
  final spellings = <String, int>{};
  final qualities = <String, int>{};
  final subtitles = <String, int>{};
  void add(Map<String, int> counts, Iterable<String> values) {
    for (final value in values) {
      counts[value] = (counts[value] ?? 0) + 1;
    }
  }

  final found = <(ReleaseFile, DateTime?)>[];
  final described = _describe(candidates);
  for (final (candidate, info) in described.releases) {
    add(spellings, info.groups);
    add(qualities, [?info.quality]);
    add(subtitles, info.subtitleChoices);
    if (info.batch || releaseRebroadcast(candidate.release.title)) continue;
    if (releaseEpisode(subject, info) case final episode?) {
      found.add((
        (candidate: candidate, info: info, episode: episode),
        releasePublished(candidate.release.publishedAt),
      ));
    }
  }
  final byKey = <String, List<MapEntry<String, int>>>{};
  for (final entry in spellings.entries) {
    (byKey[groupKey(entry.key)] ??= []).add(entry);
  }
  final groups = <String, int>{};
  for (final names in byKey.values) {
    names.sort((a, b) => b.value.compareTo(a.value));
    groups[names.first.key] = names.fold(0, (sum, entry) => sum + entry.value);
  }
  found.sort((a, b) => (a.$2 ?? DateTime(0)).compareTo(b.$2 ?? DateTime(0)));
  return (
    groups: groups,
    qualities: qualities,
    subtitles: subtitles,
    files: [for (final (file, _) in found) file],
    subtitlesOf: described.subtitlesOf,
  );
}

/// How long after airing the first of [records]' releases of an episode usually
/// comes out: what subscribing to all of them waits.
Duration? fastestLag(Iterable<GroupRecord> records) {
  final firsts = <int, Duration>{};
  for (final record in records) {
    for (final MapEntry(key: episode, value: delay) in record.delays.entries) {
      final first = firsts[episode];
      if (first == null || delay < first) firsts[episode] = delay;
    }
  }
  return _median(firsts.values);
}

/// Groups usually later than this are not worth following.
const slowGroupLag = Duration(days: 7);

/// At most three, the best first: those scoring close to the best on speed, on
/// how many of the episodes they released and on being among [preferredGroups].
/// Speed weighs most, as a group days late misses the week's talk of an
/// episode.
List<GroupRecord> smartGroups(
  Iterable<GroupRecord> records,
  List<String> preferredGroups,
) {
  final released = {for (final record in records) ...record.episodes};
  if (released.isEmpty) return const [];
  double score(GroupRecord record) {
    final lag = record.lag;
    // Each day late halves the speed score; an unknown lag counts as a day.
    final speed = lag == null
        ? .5
        : math.pow(.5, lag.inMinutes / Duration.minutesPerDay).toDouble();
    final preferred = groupsMatch(record.credits, preferredGroups) ? 1 : 0;
    return .5 * speed +
        .35 * record.episodes.length / released.length +
        .15 * preferred;
  }

  final scored = [
    for (final record in records)
      if (!((record.lag ?? Duration.zero) > slowGroupLag))
        (record, score(record)),
  ]..sort((a, b) => b.$2.compareTo(a.$2));
  if (scored.isEmpty) return const [];
  final best = scored.first.$2;
  return [
    for (final (record, value) in scored.take(3))
      if (value >= best * .85) record,
  ];
}

Duration? _median(Iterable<Duration> values) {
  final sorted = values.toList()..sort();
  return sorted.isEmpty ? null : sorted[sorted.length ~/ 2];
}

/// From the site's ISO or RSS date. A date without a zone, as Mikan gives, is
/// China time.
DateTime? releasePublished(String? value) {
  if (value == null) return null;
  final text = value.trim();
  if (DateTime.tryParse(text) case final iso?) {
    return iso.isUtc
        ? iso
        : DateTime.utc(
            iso.year,
            iso.month,
            iso.day,
            iso.hour,
            iso.minute,
            iso.second,
          ).subtract(const Duration(hours: 8));
  }
  // RFC 822, as `Mon, 02 Nov 2026 16:00:34 +0800`.
  final match = _rfc822.firstMatch(text);
  final month = match == null ? -1 : _months.indexOf(match[2]!.toLowerCase());
  if (match == null || month < 0) return null;
  final offset = switch (match[7] ?? '') {
    final zone when zone.startsWith('+') || zone.startsWith('-') =>
      Duration(
            hours: int.parse(zone.substring(1, 3)),
            minutes: int.parse(zone.substring(3)),
          ) *
          (zone.startsWith('-') ? -1 : 1),
    _ => Duration.zero,
  };
  return DateTime.utc(
    int.parse(match[3]!),
    month + 1,
    int.parse(match[1]!),
    int.parse(match[4]!),
    int.parse(match[5]!),
    int.parse(match[6] ?? '0'),
  ).subtract(offset);
}

final _rfc822 = RegExp(
  r'(\d{1,2}) ([A-Za-z]{3}) (\d{4}) (\d\d):(\d\d)(?::(\d\d))? ?([+-]\d{4}|GMT|UTC|UT|Z)?',
);
const _months = [
  'jan',
  'feb',
  'mar',
  'apr',
  'may',
  'jun',
  'jul',
  'aug',
  'sep',
  'oct',
  'nov',
  'dec',
];
