import '../../domain/catalog.dart';
import '../../domain/play_candidate.dart';
import '../../domain/resource_title.dart';
import 'title_matching.dart';

/// The kind segment, like the Sources page groups: online entries, torrents
/// over BT and torrents PikPak's index holds.
enum ResourceFamily {
  all('全部'),
  online('在线'),
  torrent('BT'),
  pikpak('PikPak');

  const ResourceFamily(this.label);
  final String label;

  static ResourceFamily of(PlayCandidate candidate) => switch (candidate.kind) {
    PlayKind.online => online,
    PlayKind.pikpak => pikpak,
    _ => torrent,
  };
}

/// A result, with the episode a whole-subject search matched it to.
typedef ResourceMember = (
  PlayCandidate candidate,
  ResourceTitleInfo info,
  Episode? episode,
);

/// One row of the list: a result, or a series of single-episode releases
/// shown as one expandable entry.
class ResourceEntry {
  ResourceEntry(this.key, this.members);
  final String key;
  final List<ResourceMember> members;

  /// A series' releases by the subtitles they carry, as [subtitleName]
  /// words them, and the platform they were ripped from and their quality
  /// where those differ, the best-ranked first; one group often releases a
  /// series in several, such as 简日 and 简繁, rips of Baha and CR, or
  /// 1080p beside 4K.
  final versions = <String, List<ResourceMember>>{};
  bool get series => members.length > 1;
  String get id => series ? key : members.single.$1.id;
}

/// The results as the filters show them, the counts the filter menus offer
/// and the rows of the list.
class ResourceResults {
  /// [annotated] are the ranked results with their parsed titles. With
  /// [grouping], one group's single-episode releases of a series form an
  /// entry, in each subtitle version, platform rip and quality the group
  /// made. Results not stating a selection show, after the rest, only with
  /// [unstated]; releases holding none of [subject]'s episodes, such as an
  /// earlier season's, follow the rest.
  ResourceResults(
    List<(PlayCandidate, ResourceTitleInfo)> annotated, {
    required Set<String> excludedProviders,
    required Set<String> qualities,
    required Set<String> groups,
    required Set<String> languages,
    required Set<String> subtitleForms,
    required ResourceFamily kind,
    required Subject? subject,
    required this.grouping,
    bool unstated = false,
  }) {
    bool kindShown(PlayCandidate candidate) =>
        kind == ResourceFamily.all || ResourceFamily.of(candidate) == kind;
    final fromShownProviders = annotated
        .where((entry) => !entry.$1.providers.every(excludedProviders.contains))
        .toList();
    _gaps = _selectionGaps(
      fromShownProviders,
      qualities: qualities,
      groups: groups,
      languages: languages,
      subtitleForms: subtitleForms,
    );
    unstatedCount = fromShownProviders
        .where((e) => kindShown(e.$1) && _gaps[e.$1.id]?.isNotEmpty == true)
        .length;
    matching = [
      for (final confirmed in [true, if (unstated) false])
        for (final entry in fromShownProviders)
          if (_gaps[entry.$1.id]?.isEmpty == confirmed) entry,
    ];
    visible = matching.where((entry) => kindShown(entry.$1)).toList();
    // Option counts cover results of the shown sites and kind, before other
    // filters; kind counts cover every other filter.
    final shownKind = [
      for (final (candidate, info) in fromShownProviders)
        if (kindShown(candidate)) info,
    ];
    qualityCounts = _tally(
      shownKind,
      (info) => info.quality == null ? const [] : [info.quality!],
    );
    groupCounts = _tally(shownKind, (info) => info.groups);
    subtitleCounts = _tally(shownKind, (info) => info.subtitleChoices);
    groupNames = {...groupCounts.keys, ...groups}.toList()
      ..sort((a, b) {
        final byCount = (groupCounts[b] ?? 0).compareTo(groupCounts[a] ?? 0);
        return byCount != 0 ? byCount : a.compareTo(b);
      });
    kindCounts = {
      for (final value in ResourceFamily.values)
        value: value == ResourceFamily.all
            ? matching.length
            : matching.where((e) => ResourceFamily.of(e.$1) == value).length,
    };
    // Results are ranked, so the first shown confident match is the best of
    // what the filters leave.
    final recommended = visible.firstOrNull?.$1;
    recommendedId = recommended == null || recommended.possibleMatch
        ? null
        : recommended.id;
    entries.addAll(
      _EntryBuilder(
        visible,
        subject: subject,
        grouping: grouping,
        batches: _batches,
      ).build(),
    );
  }

  static Map<String, List<String>> _selectionGaps(
    List<(PlayCandidate, ResourceTitleInfo)> results, {
    required Set<String> qualities,
    required Set<String> groups,
    required Set<String> languages,
    required Set<String> subtitleForms,
  }) {
    final subtitlesOf = seriesSubtitles([
      for (final (_, info) in results) info,
    ]);
    return {
      for (final (candidate, info) in results)
        if ((
              resourceSelectionGaps(info, qualities: qualities, groups: groups),
              resourceSelectionGaps(
                subtitlesOf(info),
                languages: languages,
                subtitleForms: subtitleForms,
              ),
            )
            case (final rest?, final subtitles?))
          candidate.id: [...rest, ...subtitles],
    };
  }

  static Map<String, int> _tally(
    List<ResourceTitleInfo> infos,
    Iterable<String> Function(ResourceTitleInfo) of,
  ) {
    final counts = <String, int>{};
    for (final info in infos) {
      for (final value in of(info)) {
        counts[value] = (counts[value] ?? 0) + 1;
      }
    }
    return counts;
  }

  /// Whether series entries are formed: a whole-subject search.
  final bool grouping;

  /// The filter selections each result does not state, by candidate id.
  late final Map<String, List<String>> _gaps;

  /// Results of the shown sites passing the filters, confirmed ones first;
  /// [visible] also passes the kind segment.
  late final List<(PlayCandidate, ResourceTitleInfo)> matching;
  late final List<(PlayCandidate, ResourceTitleInfo)> visible;
  late final Map<String, int> qualityCounts;
  late final Map<String, int> groupCounts;
  late final Map<String, int> subtitleCounts;
  late final Map<ResourceFamily, int> kindCounts;

  /// Results of the shown kind not stating a selection, shown or not.
  late final int unstatedCount;

  /// Release groups, the most common first.
  late final List<String> groupNames;
  late final String? recommendedId;
  final entries = <ResourceEntry>[];

  /// A note naming the selections [candidate] does not state.
  List<String> unstated(PlayCandidate candidate) => [
    if (_gaps[candidate.id]! case final missing when missing.isNotEmpty)
      '未标明${missing.join('、')}',
  ];

  /// The subject's episodes a batch holds, by candidate id.
  final _batches = <String, List<Episode>>{};

  /// The subject's episodes [member] holds: its own, or a batch's.
  List<Episode> episodesOf(ResourceMember member) =>
      _batches[member.$1.id] ?? [?member.$3];

  /// Whether [member] holds one of the subject's episodes.
  bool belongs(ResourceMember member) =>
      !grouping ||
      member.$3 != null ||
      (member.$2.episode == null && !member.$2.batch) ||
      (_batches[member.$1.id]?.isNotEmpty ?? false) ||
      member.$1.target is! ReleaseTarget;
}

/// A version of a series entry: the platform ripped from, the quality and
/// the subtitles.
typedef _Part = (String platform, String quality, String subtitles);

/// The rows of [ResourceResults.entries], formed from its visible results.
class _EntryBuilder {
  _EntryBuilder(
    this.visible, {
    required Subject? subject,
    required bool grouping,
    required this.batches,
  }) : targets = {
         for (final (candidate, info) in visible)
           if (grouping && candidate.target is ReleaseTarget)
             candidate.id: releaseEpisode(subject!, info),
       } {
    for (final (candidate, info) in visible) {
      if (info.batch && targets.containsKey(candidate.id)) {
        batches[candidate.id] = batchEpisodes(subject!, info);
      }
    }
    _stated = _statedSubtitles();
  }

  final List<(PlayCandidate, ResourceTitleInfo)> visible;

  /// The episode each release plays as, by candidate id; releases only.
  final Map<String, Episode?> targets;

  /// The subject's episodes a batch holds, by candidate id.
  final Map<String, List<Episode>> batches;
  late final Map<String, Set<String>> _stated;
  final _entries = <ResourceEntry>[];
  final _unmatched = <ResourceEntry>[];
  final _bySeries = <String, ResourceEntry>{};
  final _split = <ResourceEntry, Map<_Part, List<ResourceMember>>>{};
  final _batched = <(ResourceEntry, ResourceMember, _Part)>[];
  late final Map<String, int> _rank = {
    for (final (index, (candidate, _)) in visible.indexed) candidate.id: index,
  };

  List<ResourceEntry> build() {
    for (final (candidate, info) in visible) {
      _place(candidate, info);
    }
    _joinBatches();
    _nameVersions();
    return [..._entries, ..._unmatched];
  }

  static String _platformOf(ResourceTitleInfo info) => info.platforms.join(' ');

  bool _holds(PlayCandidate candidate) =>
      targets[candidate.id] != null ||
      (batches[candidate.id]?.isNotEmpty ?? false);

  // Not by site: a torrent DMHY and Mikan both list is one result, credited
  // to whichever answered first.
  String? _seriesOf(PlayCandidate candidate, ResourceTitleInfo info) =>
      switch (info.series) {
        final series? when targets.containsKey(candidate.id) =>
          'series:${candidate.kind.name}:${_holds(candidate)}:$series',
        _ => null,
      };

  // Groups word subtitles differently across episodes (`ASSx2` against
  // `[简繁内封字幕]`), so a release stating none joins the only version
  // stated for the series on its platform.
  Map<String, Set<String>> _statedSubtitles() {
    final stated = <String, Set<String>>{};
    for (final (candidate, info) in visible) {
      if (_seriesOf(candidate, info) case final series?
          when info.subtitles.isNotEmpty) {
        (stated['$series|${_platformOf(info)}'] ??= {}).add(subtitleName(info));
      }
    }
    return stated;
  }

  int _byRank(ResourceMember a, ResourceMember b) =>
      _rank[a.$1.id]!.compareTo(_rank[b.$1.id]!);

  void _place(PlayCandidate candidate, ResourceTitleInfo info) {
    final release = targets.containsKey(candidate.id);
    final target = targets[candidate.id];
    final member = (candidate, info, target);
    final rest =
        release && (info.episode != null || info.batch) && !_holds(candidate)
        ? _unmatched
        : _entries;
    final key = _seriesOf(candidate, info);
    final version = switch (_stated['$key|${_platformOf(info)}']) {
      final names? when info.subtitles.isEmpty && names.length == 1 =>
        names.single,
      _ => subtitleName(info),
    };
    final entry = _bySeries[key] ?? ResourceEntry(key ?? candidate.id, []);
    if (entry.members.isEmpty) {
      rest.add(entry);
      if (key != null) _bySeries[key] = entry;
    }
    entry.members.add(member);
    final quality = info.labels.contains('AI 超分')
        ? 'AI ${info.quality ?? ''}'.trim()
        : info.quality ?? '';
    final part = (_platformOf(info), quality, version);
    if (info.batch && key != null) {
      _batched.add((entry, member, part));
    } else {
      ((_split[entry] ??= {})[part] ??= []).add(member);
    }
  }

  // A batch joins the version of the group's single episodes carrying its
  // subtitles, from the same platform and in the same quality where both
  // state them, the closest match first; only one matching none makes a
  // version, which later batches like it share, so 5–8 and 10–13 of one
  // rip are not each a version.
  void _joinBatches() {
    for (final (entry, member, (platform, quality, name)) in _batched) {
      final parts = _split[entry] ??= {};
      bool fits(String a, String b) => a.isEmpty || b.isEmpty || a == b;
      int closeness(_Part part) =>
          (part.$1 == platform ? 2 : 0) + (part.$2 == quality ? 1 : 0);
      final fitting = [
        for (final part in parts.keys)
          if ((part.$3 == name || name == '未标明字幕') &&
              fits(part.$1, platform) &&
              fits(part.$2, quality))
            part,
      ];
      final joined = fitting.isEmpty
          ? (platform, quality, name)
          : fitting.reduce((a, b) => closeness(b) > closeness(a) ? b : a);
      ((parts[joined] ??= [])..add(member)).sort(_byRank);
    }
  }

  // Versions are named by what differs between them.
  void _nameVersions() {
    for (final MapEntry(key: entry, value: parts) in _split.entries) {
      final platforms = {for (final (platform, _, _) in parts.keys) platform};
      final qualities = {for (final (_, quality, _) in parts.keys) quality};
      final subtitles = {for (final (_, _, name) in parts.keys) name};
      for (final MapEntry(key: (platform, quality, name), value: members)
          in parts.entries) {
        final words = [
          if (platforms.length > 1 && platform.isNotEmpty) platform,
          if (qualities.length > 1 && quality.isNotEmpty) quality,
          if (subtitles.length > 1 && name != '未标明字幕') name,
        ];
        final named = words.isEmpty
            ? (subtitles.length > 1 ? name : subtitles.single)
            : words.join(' ');
        // Two parts can share a name, such as a rip naming no platform
        // beside another platform's in one subtitle; they keep rank order.
        if (entry.versions[named] case final shared?) {
          shared
            ..addAll(members)
            ..sort(_byRank);
        } else {
          entry.versions[named] = members;
        }
      }
    }
  }
}
