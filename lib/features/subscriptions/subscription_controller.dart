import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/app_log.dart';
import '../../core/json.dart';
import '../../core/network.dart';
import '../../core/store.dart';
import '../../domain/catalog.dart';
import '../../domain/episode_release.dart';
import '../../domain/release_traits.dart';
import '../../domain/sources.dart';
import '../../domain/transfer.dart';
import '../acquisition/online_candidates.dart';
import '../acquisition/release_search.dart';
import '../acquisition/resource_metadata.dart';
import '../acquisition/title_matching.dart';
import '../downloads/download_repository.dart';
import '../playback/playback_library.dart';
import '../tracking/tracking_repository.dart';
import 'subscription.dart';
import 'subscription_matcher.dart';
import 'subscription_preferences.dart';

export 'subscription.dart';
export 'subscription_preferences.dart';

/// What a subscription asks as it checks, each of which can fail it.
enum SubscriptionNeed {
  /// The show's episodes.
  bangumi,

  /// The sites its releases are searched on.
  sites,

  /// The drive its releases are cached through.
  pikpak,
}

/// Main [episodes] in a few words: `第 1–4 话`, `第 1、3 话` or `7 话`.
String episodeRange(List<Episode> episodes) {
  final numbers = [for (final episode in episodes) episode.number];
  final sorts = [for (final episode in episodes) episode.sort];
  final runs = [
    for (var i = 1; i < sorts.length; i++) sorts[i] - sorts[i - 1] == 1,
  ];
  return switch (numbers) {
    [] => '',
    [final only] => '第 $only 话',
    [final first, ..., final last] when runs.every((run) => run) =>
      '第 $first–$last 话',
    _ when numbers.length <= 4 => '第 ${numbers.join('、')} 话',
    _ => '${numbers.length} 话',
  };
}

/// Something about a subscription the user has to act on.
class SubscriptionIssue {
  const SubscriptionIssue(this.text, {this.episode, this.late});

  /// The whole story, such as why checking failed.
  final String text;

  /// The episode no matching release came out for.
  final Episode? episode;

  /// How long [episode] has waited, as 等字幕组 26 小时.
  final String? late;
}

/// The shows followed as they air: checks the release sites for new
/// episodes, caches the first release of each that meets a subscription's
/// filter and keeps its book. Checks come often right after an episode
/// airs and seldom later; nothing is checked before an episode airs.
class SubscriptionController extends ChangeNotifier {
  SubscriptionController({
    required this.store,
    required this.catalog,
    required this.releases,
    required this.downloads,
    required this.tracking,
    required this.library,
    required this.preferences,
    required this.preferredGroups,
  });
  final AppStore store;
  final Catalog catalog;
  final ReleaseSearch releases;
  final DownloadRepository downloads;
  final TrackingRepository tracking;
  final PlaybackLibrary library;
  final SubscriptionPreferences preferences;

  /// The preferred groups of the settings, as they stand.
  final List<String> Function() preferredGroups;

  /// Announces an episode once its cache finishes.
  void Function(Subscription subscription, Episode? episode)? onCached;

  /// Announces a subscription ending by itself, and why.
  void Function(Subscription subscription, String reason)? onEnded;

  /// Announces what a check of every subscription the user asked for
  /// found, by subscription.
  void Function(Map<Subscription, String> found)? onCheckedAll;

  static const _scope = 'subscriptions';

  /// By subject id.
  final subscriptions = <int, Subscription>{};

  final _checking = <int>{};

  /// Subjects whose next check the user asked for; it notes what it found.
  final _asked = <int>{};

  /// A check of every subscription the user asked for: those still to be
  /// checked, and what the others found.
  Set<int>? _roundLeft;
  final _roundFound = <Subscription, String>{};

  /// Each show's broadcasts in the coming week's schedule.
  Map<int, List<DateTime>> airings = {};
  final _expandedAirings = <int, List<DateTime>>{};
  final _details = <int, Subject>{};

  /// Subscriptions to check at once, before their turn.
  final _soon = <int>{};

  /// What the last check of each subscription that failed was asking.
  final _failedAt = <int, SubscriptionNeed>{};
  DateTime? _scheduledAt;
  DateTime? _scheduleTriedAt;
  DateTime? _ticked;
  DateTime? _watchedAt;
  Timer? _timer;
  Timer? _startupTimer;
  StreamSubscription<TransferSnapshot>? _downloadChanges;
  bool _pumping = false;
  bool _closed = false;
  bool _started = false;

  /// Whether any subscription still waits for episodes.
  bool get active => subscriptions.values.any(
    (subscription) => subscription.finishedAt == null && !subscription.paused,
  );

  Future<void> start() async {
    for (final row in await store.list(_scope)) {
      final subscription = Subscription.fromJson(row);
      subscriptions[subscription.subjectId] = subscription;
    }
    _started = true;
    notifyListeners();
    _downloadChanges = downloads.changes.stream.listen(_downloadsChanged);
    _timer = Timer.periodic(const Duration(minutes: 1), (_) => _tick());
    // The schedule decides which shows can be subscribed before they list
    // episodes, so it loads at once (the calendar is cached).
    _scheduleTriedAt = DateTime.now();
    unawaited(
      _refreshSchedule().whenComplete(() {
        if (!_closed) notifyListeners();
      }),
    );
    // Launching counts as waking, but the checks wait for the home page and
    // its covers to load first, and skip what was checked minutes ago.
    _startupTimer = Timer(const Duration(seconds: 15), () {
      final now = DateTime.now();
      for (final subscription in subscriptions.values) {
        final checked = subscription.checkedAt;
        if (checked == null ||
            now.difference(checked) >= const Duration(minutes: 10)) {
          _soon.add(subscription.subjectId);
        }
      }
      _tick();
    });
  }

  /// Checks every subscription now, one after another; each notes what it
  /// found, and [onCheckedAll] tells once all are done.
  void checkNow() {
    final ids = [
      for (final subscription in subscriptions.values)
        if (subscription.finishedAt == null && !subscription.paused)
          subscription.subjectId,
    ];
    if (ids.isEmpty) return;
    (_roundLeft ??= {}).addAll(ids);
    _asked.addAll(ids);
    _soon.addAll(ids);
    notifyListeners();
    unawaited(_pump());
  }

  /// Checks the subscription of [id] now, ahead of the others, noting what
  /// it found.
  Future<void> checkOne(int id) async {
    if (subscriptions[id]?.paused ?? true) return;
    _asked.add(id);
    _soon.remove(id);
    await check(id);
  }

  bool checking(int id) => _checking.contains(id);

  /// Checks at once those that failed for want of [need], which answers
  /// again, rather than after their wait. One whose failure an earlier run
  /// noted may have wanted any of them.
  void recheckFailed(SubscriptionNeed need) {
    for (final subscription in subscriptions.values) {
      final id = subscription.subjectId;
      if (subscription.finishedAt == null &&
          !subscription.paused &&
          (subscription.failures > 0 || subscription.issue != null) &&
          (_failedAt[id] ?? need) == need &&
          !_checking.contains(id)) {
        _soon.add(id);
      }
    }
    unawaited(_pump());
  }

  /// Whether a check of every subscription the user asked for runs.
  bool get checkingAll => _roundLeft != null;

  /// Counts [subscription] done in the check of every one, with what it
  /// [found]; the last announces them all.
  void _settleRound(Subscription subscription, String? found) {
    final left = _roundLeft;
    if (left == null || !left.remove(subscription.subjectId)) return;
    if (found != null) _roundFound[subscription] = found;
    if (left.isNotEmpty) return;
    final all = Map.of(_roundFound);
    _roundLeft = null;
    _roundFound.clear();
    onCheckedAll?.call(all);
  }

  /// The detail with episodes of [id], loaded once an hour, with which
  /// episodes are marked watched.
  Future<Subject> detail(int id) async {
    var subject = await catalog.subject(id, forPlayback: true);
    try {
      subject = await tracking.withProgress(subject);
    } on Object catch (e) {
      if (e is! StateError) rethrow;
      // The account switched during the read: nothing counts as watched.
    }
    _details[id] = subject;
    return subject;
  }

  List<DateTime> airingsOf(int id) => airings[id] ?? const [];

  List<DateTime> _expandedAiringsOf(int id) => _expandedAirings[id] ??= [
    for (final at in airingsOf(id))
      for (var week = -13; week <= 4; week++) at.add(Duration(days: 7 * week)),
  ];

  /// When [episode] airs. The schedule covers one week and a show keeps
  /// its weekly slot, so the slot is carried to the weeks around it, back
  /// over a season for the episodes aired; a skipped week then still finds
  /// its hour.
  Release? releaseOf(Episode episode) =>
      episodeRelease(episode, _expandedAiringsOf(episode.subjectId));

  /// When [episode] aired, where the schedule gives the hour.
  DateTime? airedAt(Episode episode) => switch (releaseOf(episode)) {
    (:final at, timed: true) => at,
    _ => null,
  };

  Future<void> _refreshSchedule() async {
    try {
      final calendar = await catalog.calendar();
      airings = {};
      _expandedAirings.clear();
      for (final day in calendar) {
        for (final item in day.items) {
          if (item.airingAt case final at?) {
            (airings[item.id] ??= []).add(at);
          }
        }
      }
      _scheduledAt = DateTime.now();
    } on Object catch (error) {
      // Without the schedule, episodes are timed by their air dates alone.
      appLog.ignored('读取放送时间', error);
    }
  }

  void _tick() {
    if (_closed) return;
    final now = DateTime.now();
    final last = _ticked;
    _ticked = now;
    // A minute timer that fired much later means the computer slept.
    if (last != null && now.difference(last) > const Duration(minutes: 3)) {
      _soon.addAll(subscriptions.keys);
    }
    if (_watchedAt == null ||
        now.difference(_watchedAt!) > const Duration(hours: 1)) {
      _watchedAt = now;
      unawaited(_endUnwatched());
    }
    // Offline, the schedule is asked for every ten minutes, not every tick.
    if ((_scheduledAt == null ||
            now.difference(_scheduledAt!) > const Duration(hours: 1)) &&
        (_scheduleTriedAt == null ||
            now.difference(_scheduleTriedAt!) > const Duration(minutes: 10))) {
      _scheduleTriedAt = now;
      unawaited(_refreshSchedule());
    }
    unawaited(_pump());
  }

  /// Checks the subscriptions that are due one after another, a few seconds
  /// apart so the sites are not asked for every show at once.
  Future<void> _pump() async {
    if (_pumping || _closed || !_started) return;
    _pumping = true;
    try {
      while (!_closed) {
        final now = DateTime.now();
        final due = <(Subscription, DateTime)>[
          for (final subscription in subscriptions.values)
            // One checked by hand now is left to that check, which wakes
            // this once done: checking it here would return at once, and
            // with nothing else due the loop would spin on microtasks and
            // starve the very check it waits for.
            if (subscription.finishedAt == null &&
                !subscription.paused &&
                !_checking.contains(subscription.subjectId))
              if (_soon.contains(subscription.subjectId))
                (subscription, DateTime(0))
              else if (_nextCheck(subscription) case final at?
                  when !at.isAfter(now))
                (subscription, at),
        ]..sort((a, b) => a.$2.compareTo(b.$2));
        if (due.isEmpty) break;
        final subscription = due.first.$1;
        _soon.remove(subscription.subjectId);
        await check(subscription.subjectId);
        if (due.length > 1) {
          final manual = _roundLeft != null || _asked.isNotEmpty;
          await Future<void>.delayed(
            manual
                ? const Duration(milliseconds: 500)
                : const Duration(seconds: 3),
          );
        }
      }
    } finally {
      _pumping = false;
    }
  }

  /// When [subscription] is checked next: at an episode's broadcast, every
  /// 10 minutes for 6 hours after it, every 30 minutes until 3 days after
  /// it, then every 6 hours; hourly when the schedule gives no hour. Failed
  /// checks wait 5 minutes, 15 minutes, then an hour.
  DateTime? _nextCheck(Subscription subscription) {
    if (subscription.finishedAt != null) return null;
    final checked = subscription.checkedAt;
    final backoff = switch (subscription.failures) {
      0 => Duration.zero,
      1 => const Duration(minutes: 5),
      2 => const Duration(minutes: 15),
      _ => const Duration(hours: 1),
    };
    final subject = _details[subscription.subjectId];
    if (subject == null) {
      return checked?.add(
        backoff > const Duration(minutes: 10)
            ? backoff
            : const Duration(minutes: 10),
      );
    }
    final now = DateTime.now();
    final waiting = _pendingEpisodes(subscription, subject);
    if (waiting.isEmpty) {
      // Bangumi has yet to list the next episode; look again now and then.
      return (checked ?? DateTime(0)).add(const Duration(hours: 6));
    }
    final aired = [
      for (final episode in waiting)
        if (releaseOf(episode) case final release?
            when !release.at.isAfter(now))
          release,
    ]..sort((a, b) => a.at.compareTo(b.at));
    if (aired.isEmpty) {
      final next = waiting
          .map((episode) => releaseOf(episode)?.at)
          .nonNulls
          .fold<DateTime?>(
            null,
            (soonest, at) =>
                soonest == null || at.isBefore(soonest) ? at : soonest,
          );
      return next ?? (checked ?? DateTime(0)).add(const Duration(hours: 1));
    }
    final latest = aired.last;
    final age = now.difference(latest.at);
    var interval = !latest.timed
        ? const Duration(hours: 1)
        : age < const Duration(hours: 6)
        ? const Duration(minutes: 10)
        : age < const Duration(hours: 72)
        ? airingCheckInterval
        : const Duration(hours: 6);
    if (backoff > interval) interval = backoff;
    if (checked == null || checked.isBefore(latest.at)) return latest.at;
    return checked.add(interval);
  }

  /// Whether [subscription] caches [episode]: a main episode airing from
  /// the day before it was made and not marked watched (seen online, or on
  /// another device), or chosen among its [Subscription.earlier] ones.
  bool _wanted(Subscription subscription, Subject subject, Episode episode) =>
      episode.main &&
      (subscription.earlier.contains(episode.id) ||
          (!episode.watched &&
              _since(subscription.createdAt, subject, episode)));

  /// Whether [episode] airs from the day before [at], or without an air
  /// date is listed after those before.
  bool _since(DateTime at, Subject subject, Episode episode) {
    final start = at.subtract(const Duration(days: 1));
    final day = DateTime(start.year, start.month, start.day);
    bool before(Release release) => release.timed
        ? release.at.isBefore(start)
        : DateTime(
            release.at.year,
            release.at.month,
            release.at.day,
          ).isBefore(day);
    if (releaseOf(episode) case final release?) return !before(release);
    final index = subject.episodes.indexOf(episode);
    final last = subject.episodes.lastIndexWhere((other) {
      final release = releaseOf(other);
      return release != null && before(release);
    });
    return index > last;
  }

  /// Episodes of [subject] with a cache: by a subscription or by hand,
  /// finished or not.
  Set<int> _held(Subscription? subscription, Subject subject) => {
    ...?subscription?.ledger.keys,
    ..._cachesOf(subject).keys,
  };

  /// The cache task of each episode of [subject], a finished one first;
  /// kept for each subject until the tasks change.
  Map<int, DownloadTask> _cachesOf(Subject subject) {
    final tasks = _snapshot();
    // The subject as loaded says which files are which episodes.
    if (_caches[subject.id] case (final known, final found)
        when identical(known, subject)) {
      return found;
    }
    final found = <int, DownloadTask>{};
    for (final task in tasks.forSubject(subject.id)) {
      for (final id in taskEpisodeIds(subject, task)) {
        if (found[id] == null || (!found[id]!.complete && task.complete)) {
          found[id] = task;
        }
      }
    }
    _caches[subject.id] = (subject, found);
    return found;
  }

  /// The download tasks, taken again once task structure or status changes.
  TransferSnapshot _snapshot() {
    if (_cachesRevision != downloads.availabilityRevision) {
      _cachesRevision = downloads.availabilityRevision;
      _caches.clear();
      _tasks = null;
    }
    return _tasks ??= downloads.snapshot();
  }

  int? _cachesRevision;
  TransferSnapshot? _tasks;
  final _caches = <int, (Subject, Map<int, DownloadTask>)>{};

  /// Wanted episodes without a cache, in broadcast order.
  List<Episode> _pendingEpisodes(Subscription subscription, Subject subject) {
    final have = _held(subscription, subject);
    return [
      for (final episode in subject.episodes)
        if (!have.contains(episode.id) &&
            _wanted(subscription, subject, episode))
          episode,
    ];
  }

  /// The next episode [subscription] waits for, and when it airs, while the
  /// show's episodes are known; earlier episodes it also caches are left.
  (Episode, Release?)? nextOf(Subscription subscription) {
    final subject = _details[subscription.subjectId];
    if (subject == null || subscription.finishedAt != null) return null;
    final next = _pendingEpisodes(subscription, subject)
        .where((episode) => !subscription.earlier.contains(episode.id))
        .firstOrNull;
    return next == null ? null : (next, releaseOf(next));
  }

  /// Main episodes of [subject] that aired before its subscription, or
  /// before one made now, and that it could cache too: without a cache,
  /// not watched and not chosen already.
  List<Episode> earlierEpisodes(Subject subject) {
    final subscription = subscriptions[subject.id];
    final held = _held(subscription, subject);
    final now = DateTime.now();
    return [
      for (final episode in subject.episodes)
        if (episode.main &&
            !episode.watched &&
            !held.contains(episode.id) &&
            !(subscription?.earlier.contains(episode.id) ?? false) &&
            !_since(subscription?.createdAt ?? now, subject, episode) &&
            !(releaseOf(episode)?.at.isAfter(now) ?? true))
          episode,
    ];
  }

  /// Main episodes of [subject] aired before its subscription, or before
  /// one made now, that have a cache already, by a subscription or by hand,
  /// which [earlierEpisodes] leaves out.
  List<Episode> cachedEarlier(Subject subject) {
    final subscription = subscriptions[subject.id];
    final held = _held(subscription, subject);
    final since = subscription?.createdAt ?? DateTime.now();
    return [
      for (final episode in subject.episodes)
        if (episode.main &&
            held.contains(episode.id) &&
            !_since(since, subject, episode))
          episode,
    ];
  }

  /// What [subscription] needs from the user: a failure, a cache that
  /// failed, or an episode no matching release came out for a day after it
  /// aired (two days when the schedule gives no hour).
  SubscriptionIssue? issueOf(Subscription subscription) {
    if (subscription.finishedAt != null || subscription.paused) return null;
    if (subscription.issue case final issue?) return SubscriptionIssue(issue);
    final subject = _details[subscription.subjectId];
    // A failed cache still holds its episode, so no other release is chosen
    // for it: another would mostly fail alike (PikPak signed out, a full
    // disk), and [retry] goes on with this one.
    final tasks = _snapshot();
    for (final MapEntry(key: id, value: entry) in subscription.ledger.entries) {
      if (entry.taskId case final taskId?) {
        if (tasks.task(taskId) case final task?
            when task.status == DownloadStatus.failed) {
          final label = subject?.episode(id)?.label ?? '一集';
          return SubscriptionIssue(
            '$label缓存失败'
            '${task.errorMessage == null ? '' : '：${task.errorMessage}'}',
          );
        }
      }
    }
    if (subject == null) return null;
    final now = DateTime.now();
    final since = subscription.createdAt.subtract(const Duration(days: 1));
    for (final episode in _pendingEpisodes(subscription, subject)) {
      final release = releaseOf(episode);
      if (release == null || release.at.isBefore(since)) continue;
      final late = release.at.add(Duration(hours: release.timed ? 24 : 48));
      if (now.isBefore(late)) continue;
      if (subscription.waiting[episode.id]?.isAfter(now) ?? false) continue;
      final hours = now.difference(release.at).inHours;
      return SubscriptionIssue(
        '${episode.label}播出 $hours 小时了，还没有符合筛选的文件',
        episode: episode,
        late: '等字幕组 $hours 小时',
      );
    }
    return null;
  }

  /// Subscriptions needing the user.
  int get attention => subscriptions.values
      .where((subscription) => issueOf(subscription) != null)
      .length;

  /// Whether a subscription needs the user for a failure, not only for an
  /// episode out late.
  bool get failing => subscriptions.values.any(
    (subscription) => switch (issueOf(subscription)) {
      SubscriptionIssue(episode: null) => true,
      _ => false,
    },
  );

  /// Checks the show of subscription [id] once, caching what it judges new.
  Future<void> check(int id) async {
    final subscription = subscriptions[id];
    if (subscription == null || !_checking.add(id)) return;
    notifyListeners();
    String? found;
    var asking = SubscriptionNeed.bangumi;
    try {
      // Restored tasks tell which episodes are cached already.
      await downloads.ready;
      final subject = await detail(id);
      asking = SubscriptionNeed.sites;
      final searches = await Future.wait<Object?>([
        _search(subject),
        if (subscription.filter.online) _searchOnline(subject),
      ]);
      final result = searches.first! as ReleaseSearchResult;
      final online = searches.length > 1
          ? searches[1]! as OnlineReleaseResult
          : null;
      // Online sources answering are enough: with every BT site down, they
      // fill in the episodes as they would before any group's release.
      final sites = [...result.sources, ...?online?.sources];
      if (sites.isEmpty) {
        throw StateError('没有可用的资源站，请在「数据源」中启用');
      }
      if (sites.every((source) => source.status == SearchStatus.error)) {
        throw StateError('资源站都没有响应，稍后会再试');
      }
      // Ended, or stopped caching here, while the sites answered: nothing
      // more is cached for it.
      if (!_caching(subscription)) return;
      subscription.failures = 0;
      subscription.issue = null;
      final (:judged, :started) = await _apply(
        subscription,
        subject,
        result.candidates,
        online?.releases ?? const [],
      );
      if (_asked.remove(id)) {
        found = _found(subscription, subject, judged, started);
        subscription.note(found);
      }
    } on Object catch (e) {
      // Closing cuts its requests off, which says nothing of the sites.
      if (_closed) return;
      final reason = appLog.failed('检查「${subscription.title}」的更新', e);
      subscription.failures++;
      _failedAt[id] = asking;
      // A site down for a while is common; three failures in a row show.
      if (subscription.failures >= 3) {
        subscription.issue = '检查更新失败：$reason';
      }
      if (_asked.remove(id)) {
        found = '检查失败：$reason';
        subscription.note(found, kind: SubscriptionEventKind.failed);
      }
    } finally {
      subscription.checkedAt = DateTime.now();
      _checking.remove(id);
      if (subscriptions[id] == subscription) await _save(subscription);
      _settleRound(subscription, found);
      notifyListeners();
      // The queue leaves a subscription to a check by hand; one asked for
      // again meanwhile is checked now.
      unawaited(_pump());
    }
  }

  /// Whether [subscription] still caches here: neither ended nor paused
  /// since a check of it began, nor this closed.
  bool _caching(Subscription subscription) =>
      !_closed &&
      identical(subscriptions[subscription.subjectId], subscription) &&
      !subscription.paused;

  /// What a check the user asked for found, in a few words: what it began
  /// caching of the [started] episodes and why one could not, or why the
  /// episode waited for has no file yet, as
  /// `第 7 话找到 4 个文件，都不符合筛选：不符合筛选 3 个、合集 1 个`.
  String _found(
    Subscription subscription,
    Subject subject,
    List<ReleaseJudgement> judged,
    List<Episode> started,
  ) {
    final ordered = [...started]..sort((a, b) => a.sort.compareTo(b.sort));
    // The check cleared the issue before caching, so one now tells why an
    // episode it chose did not start.
    final cached = [
      if (ordered.isNotEmpty) '开始缓存${episodeRange(ordered)}',
      ?subscription.issue,
    ];
    if (cached.isNotEmpty) return cached.join('，');
    final now = DateTime.now();
    final waiting = [
      for (final episode in _pendingEpisodes(subscription, subject))
        if (!(releaseOf(episode)?.at.isAfter(now) ?? true)) episode,
    ];
    if (waiting.isEmpty) {
      return switch (nextOf(subscription)) {
        (final episode, _) => '没有新的剧集，在等${episode.label}播出',
        _ => '没有新的剧集',
      };
    }
    final episode = waiting.first;
    final files = [
      for (final judgement in judged)
        if ((judgement.episode ?? releaseEpisode(subject, judgement.info))
                ?.id ==
            episode.id)
          judgement,
    ];
    // An online entry of a quality the filter takes would have been cached.
    final online = subscription.filter.online ? '，在线源也没有合适的' : '';
    if (files.isEmpty) return '${episode.label}还没有字幕组发布$online';
    final reasons = <String, int>{};
    for (final judgement in files) {
      final reason = switch (judgement.verdict) {
        Verdict.unclear => '没写清字幕或画质',
        _ => judgement.reason,
      };
      reasons[reason] = (reasons[reason] ?? 0) + 1;
    }
    final why = [
      for (final MapEntry(key: reason, value: count) in reasons.entries)
        if (files.length == 1) reason else '$reason $count 个',
    ].join('、');
    return '${episode.label}找到 ${files.length} 个文件，'
        '${files.length == 1 ? '' : '都'}没有选：$why$online';
  }

  /// Judges [candidates] for [subscription], caches the chosen releases, then
  /// the [online] entries for episodes still without one, and notes the rest;
  /// returns the judgements and the episodes whose cache started.
  Future<({List<ReleaseJudgement> judged, List<Episode> started})> _apply(
    Subscription subscription,
    Subject subject,
    List<ReleaseCandidate> candidates,
    List<OnlineRelease> online,
  ) async {
    final revisions = preferences.revisions;
    final groups = preferredGroups();
    final held = _held(subscription, subject);
    final replaceable = revisions == RevisionPolicy.replaceUnwatched
        ? await _replaceable(subscription, subject)
        : <int, String>{};
    final judged = judgeReleases(
      subject: subject,
      filter: subscription.filter,
      preferredGroups: groups,
      aired: airedAt,
      candidates: candidates,
      needs: CachingNeeds(
        wanted: (episode) => _wanted(subscription, subject, episode),
        revisions: revisions,
        held: held,
        replaceable: replaceable,
        known: {for (final entry in subscription.ledger.values) entry.identity},
      ),
    );
    // Skipped files are told once per episode, with their reasons.
    final skipped = <Episode?, List<String>>{};
    void noteSkipped() {
      for (final MapEntry(key: episode, value: reasons) in skipped.entries) {
        subscription.note(
          '${episode?.label ?? ''}跳过 ${reasons.length} 个文件：'
          '${reasons.toSet().join('、')}',
          kind: SubscriptionEventKind.skipped,
        );
      }
    }

    final started = <Episode>[];
    for (final judgement in judged) {
      if (!_caching(subscription)) {
        noteSkipped();
        return (judged: judged, started: started);
      }
      final episode = judgement.episode;
      if (judgement.download && episode != null) {
        await _startRelease(subscription, judgement, episode, started);
        continue;
      }
      if (_noteworthy(subscription, subject, judgement)) {
        (skipped[episode] ??= []).add(judgement.reason);
      }
    }
    noteSkipped();
    final filling = pickOnline(
      filter: subscription.filter,
      releases: online,
      wanted: (episode) => _wanted(subscription, subject, episode),
      held: held,
      // A group's release whose cache failed to start is tried again by
      // the next check, rather than taken from a site meanwhile.
      chosen: {
        for (final judgement in judged)
          if (judgement.download) ?judgement.episode?.id,
      },
    );
    for (final release in filling.values) {
      if (!_caching(subscription)) return (judged: judged, started: started);
      await _startOnline(subscription, subject, release, started);
    }
    if (_caching(subscription)) _checkFinished(subscription, subject);
    return (judged: judged, started: started);
  }

  /// The unwatched episodes [subscription] cached a group's first release
  /// of, by the title of that file.
  Future<Map<int, String>> _replaceable(
    Subscription subscription,
    Subject subject,
  ) async {
    try {
      final progress = await tracking.withProgress(subject);
      return {
        for (final episode in progress.episodes)
          if (!episode.watched)
            if (subscription.ledger[episode.id] case final entry?
                when !entry.revision && !entry.online && entry.taskId != null)
              episode.id: entry.title,
      };
    } on Object catch (e) {
      if (e is! StateError) rethrow;
      // The account switched during the read: nothing counts as unwatched.
      return {};
    }
  }

  /// Starts caching [judgement]'s release as [episode], adding it to
  /// [started], or notes why it could not.
  Future<void> _startRelease(
    Subscription subscription,
    ReleaseJudgement judgement,
    Episode episode,
    List<Episode> started,
  ) async {
    final previous = subscription.ledger[episode.id];
    final method = preferences.method;
    try {
      final task = await releases.enqueue(
        judgement.candidate,
        method: method,
        episodeId: episode.id,
      );
      final title = judgement.candidate.release.title;
      subscription.ledger[episode.id] = LedgerEntry(
        identity: judgement.identity,
        title: title,
        at: DateTime.now(),
        taskId: task.id,
        replaces: judgement.replaces ? previous?.taskId : null,
        revision: releaseRevision(title),
      );
      started.add(episode);
      subscription.judged(judgement.identity);
      final info = judgement.info;
      final group = info.sourceGroups.isNotEmpty
          ? info.sourceGroups.join(' & ')
          : info.credit ?? '';
      subscription.note(
        '${judgement.replaces ? '换成修正版' : '开始缓存'}${episode.label}'
        '（${group.isEmpty ? title : group}）',
        kind: SubscriptionEventKind.started,
      );
    } on Object catch (e) {
      _failedAt[subscription.subjectId] = method == CacheMethod.pikpak
          ? SubscriptionNeed.pikpak
          : SubscriptionNeed.sites;
      subscription.issue =
          '${episode.label}没能开始缓存：'
          '${appLog.failed('缓存「${subscription.title}」${episode.label}', e)}';
      subscription.note(
        subscription.issue!,
        kind: SubscriptionEventKind.failed,
      );
    }
  }

  /// Whether a release [judgement] left is told among the skipped files.
  bool _noteworthy(
    Subscription subscription,
    Subject subject,
    ReleaseJudgement judgement,
  ) {
    if (!judgement.ours || !subscription.judged(judgement.identity)) {
      return false;
    }
    // Releases of episodes before the subscription go unmentioned, and so
    // do other groups' files when any group counts.
    if (subscription.filter.anyGroup &&
        const [
          Verdict.filtered,
          Verdict.duplicate,
        ].contains(judgement.verdict)) {
      return false;
    }
    final episode = judgement.episode;
    return episode == null
        ? (releasePublished(judgement.candidate.release.publishedAt)
                  ?.isAfter(subscription.createdAt) ??
              false)
        : _wanted(subscription, subject, episode);
  }

  /// Starts caching an online [release], adding its episode to [started],
  /// or notes why it could not.
  Future<void> _startOnline(
    Subscription subscription,
    Subject subject,
    OnlineRelease release,
    List<Episode> started,
  ) async {
    final episode = release.episode;
    try {
      final task = await downloads.addOnline(
        release.entry.ref,
        title: release.title,
        source: release.sourceLabel,
        subjectId: subject.id,
        episodeId: episode.id,
        coverUrl: subject.coverUrl,
      );
      subscription.ledger[episode.id] = LedgerEntry(
        identity: release.identity,
        title: release.title,
        at: DateTime.now(),
        taskId: task.id,
        online: true,
      );
      started.add(episode);
      subscription.note(
        '开始缓存${episode.label}（在线，${release.source.name}）',
        kind: SubscriptionEventKind.started,
      );
    } on Object catch (e) {
      _failedAt[subscription.subjectId] = SubscriptionNeed.sites;
      subscription.issue =
          '${episode.label}没能开始缓存：'
          '${appLog.failed('缓存「${subscription.title}」${episode.label}', e)}';
      subscription.note(
        subscription.issue!,
        kind: SubscriptionEventKind.failed,
      );
    }
  }

  /// Marks [subscription] finished once every episode has aired and none is
  /// left to cache, and ends it when the settings say so. A cache deleted
  /// since is not made again, so it holds nothing up. Shows without a known
  /// episode count never finish.
  void _checkFinished(Subscription subscription, Subject subject) {
    if (subscription.finishedAt != null) return;
    final total = subject.episodeTotal ?? 0;
    final main = subject.episodes.where((episode) => episode.main).toList();
    if (total == 0 || main.length < total) return;
    final now = DateTime.now();
    if (main.any((episode) => releaseOf(episode)?.at.isAfter(now) ?? true)) {
      return;
    }
    if (_pendingEpisodes(subscription, subject).isNotEmpty) return;
    final caches = _cachesOf(subject);
    for (final episode in main) {
      if (_wanted(subscription, subject, episode) &&
          caches[episode.id]?.complete == false) {
        return;
      }
    }
    subscription.finishedAt = now;
    subscription.note('已完结，不再检查更新');
    // Finished by a cache ending, it is checked no more, and a check of
    // every one waits for it no more; a check finishing it settles itself.
    if (!_checking.contains(subscription.subjectId)) {
      _settleRound(subscription, null);
    }
    if (preferences.autoUnsubscribe == AutoUnsubscribe.finished) {
      unawaited(_end(subscription, '已完结'));
    }
  }

  /// Ends the subscriptions of shows not played for three weeks, or those
  /// already finished, when the settings say so; a subscription younger
  /// than three weeks is left.
  Future<void> _endUnwatched() async {
    // Those finished while the settings kept them end once they no longer do.
    if (preferences.autoUnsubscribe == AutoUnsubscribe.finished) {
      for (final subscription in subscriptions.values.toList()) {
        if (subscription.finishedAt != null) {
          await _end(subscription, '已完结');
        }
      }
      return;
    }
    if (preferences.autoUnsubscribe != AutoUnsubscribe.unwatched) return;
    final played = await library.playedSubjects();
    final limit = DateTime.now().subtract(const Duration(days: 21));
    for (final subscription in subscriptions.values.toList()) {
      final last = played[subscription.subjectId];
      if (subscription.createdAt.isBefore(limit) &&
          (last == null || last.isBefore(limit))) {
        await _end(subscription, '超过三周没有观看');
      }
    }
  }

  Future<void> _end(Subscription subscription, String reason) async {
    // Ended by the user, or closed, while the ones before it ended.
    if (_closed ||
        !identical(subscriptions[subscription.subjectId], subscription)) {
      return;
    }
    await unsubscribe(subscription.subjectId);
    onEnded?.call(subscription, reason);
  }

  /// Deletes the older version of [label] that a better one replaced once
  /// it cached, noting whether that worked: one in use by a player stays,
  /// and the downloads page can delete it later.
  Future<void> _removeReplaced(
    Subscription subscription,
    String old,
    String label,
  ) async {
    try {
      await downloads.remove(old);
      subscription.note('已删除$label的旧版本');
    } on Object catch (e) {
      subscription.note(
        '$label的旧版本没能删除：'
        '${appLog.failed('删除「${subscription.title}」$label的旧版本', e)}',
      );
    }
    if (_closed) return;
    if (subscriptions[subscription.subjectId] == subscription) {
      await _save(subscription);
    }
    notifyListeners();
  }

  void _downloadsChanged(TransferSnapshot snapshot) {
    var any = false;
    for (final subscription in subscriptions.values.toList()) {
      var changed = false;
      for (final MapEntry(key: id, value: entry)
          in subscription.ledger.entries) {
        if (entry.notified || entry.taskId == null) continue;
        final task = snapshot.task(entry.taskId!);
        if (task == null || !task.complete) continue;
        entry.notified = true;
        changed = true;
        final episode = _details[subscription.subjectId]?.episode(id);
        subscription.note(
          '${episode?.label ?? '一集'}已缓存',
          kind: SubscriptionEventKind.cached,
        );
        onCached?.call(subscription, episode);
        if (entry.replaces case final old? when snapshot.task(old) != null) {
          unawaited(
            _removeReplaced(subscription, old, episode?.label ?? '这一集'),
          );
        }
      }
      if (!changed) continue;
      any = true;
      if (_details[subscription.subjectId] case final subject?) {
        _checkFinished(subscription, subject);
      }
      // One finished and ended stays gone.
      if (subscriptions[subscription.subjectId] == subscription) {
        unawaited(_save(subscription));
      }
    }
    // A cache failing, or retried, changes what [issueOf] tells.
    final failed = {
      for (final subscription in subscriptions.values)
        for (final entry in subscription.ledger.values)
          if (entry.taskId case final id?
              when snapshot.task(id)?.status == DownloadStatus.failed)
            id,
    };
    if (!setEquals(failed, _failedCaches)) {
      _failedCaches = failed;
      any = true;
    }
    if (any) notifyListeners();
  }

  /// The subscriptions' cache tasks that failed, as last seen.
  var _failedCaches = <String>{};

  /// Subscribes to [subject] with [filter], or changes its subscription to it
  /// keeping what it cached; new subscriptions then start from [filter].
  /// [earlier] episodes, of [earlierEpisodes], are cached too (null when none
  /// were offered); [markWatching] also marks the show 在看 on Bangumi.
  Future<void> subscribe(
    Subject subject,
    SubscriptionFilter filter, {
    List<Episode>? earlier,
    bool markWatching = false,
  }) async {
    if (markWatching) {
      try {
        await tracking.setCollection(
          subject.id,
          const CollectionChange(status: CollectionStatus.watching),
        );
      } on SyncFailure catch (e, stackTrace) {
        Error.throwWithStackTrace(
          SyncFailure('标为在看失败：${e.userMessage}', e.cause),
          stackTrace,
        );
      }
    }
    final existing = subscriptions[subject.id];
    if (existing == null && earlier != null) {
      await preferences.setCacheEarlier(earlier.isNotEmpty);
    }
    if (existing != null && earlier != null && earlier.isNotEmpty) {
      existing
        ..earlier.addAll(earlier.map((episode) => episode.id))
        // A finished show is checked again until it has these too.
        ..finishedAt = null
        ..note('补缓存已播出的${episodeRange(earlier)}');
      if (existing.filter == filter) {
        await _save(existing);
        notifyListeners();
        _soon.add(subject.id);
        unawaited(_pump());
        return;
      }
    }
    if (existing != null && existing.filter == filter) return;
    final subscription =
        existing ??
        Subscription(
          subjectId: subject.id,
          title: subject.title,
          coverUrl: subject.coverUrl,
          filter: filter,
          createdAt: DateTime.now(),
        );
    subscription
      ..filter = filter
      ..issue = null
      ..failures = 0;
    // Releases judged by another filter are judged again.
    subscription.seen.clear();
    subscription.waiting.clear();
    subscription.note('${existing == null ? '订阅' : '改为'} ${filter.label}');
    if (existing == null && earlier != null && earlier.isNotEmpty) {
      subscription.earlier.addAll(earlier.map((episode) => episode.id));
      subscription.note('同时缓存已播出的${episodeRange(earlier)}');
    }
    subscriptions[subject.id] = subscription;
    _details[subject.id] = subject;
    await _save(subscription);
    await preferences.setDefaultFilter(filter);
    notifyListeners();
    edits.add(null);
    _soon.add(subject.id);
    unawaited(_pump());
  }

  /// Keeps waiting a day more for [episode] of [id].
  Future<void> keepWaiting(int id, Episode episode) async {
    final subscription = subscriptions[id];
    if (subscription == null) return;
    subscription.waiting[episode.id] = DateTime.now().add(
      const Duration(hours: 24),
    );
    subscription.note('继续等${episode.label}，明天再提醒');
    await _save(subscription);
    notifyListeners();
  }

  /// Clears a failure the user has seen and tries again: caches that failed
  /// go on, and a check looks for the rest, noting what it found.
  Future<void> retry(int id) async {
    final subscription = subscriptions[id];
    if (subscription == null) return;
    final tasks = _snapshot();
    for (final entry in subscription.ledger.values) {
      if (entry.taskId case final taskId?
          when tasks.task(taskId)?.status == DownloadStatus.failed) {
        await downloads.resume(taskId);
      }
    }
    subscription
      ..issue = null
      ..failures = 0;
    await _save(subscription);
    notifyListeners();
    _asked.add(id);
    // One already running, as after a filter just changed, answers this too.
    if (!_checking.contains(id)) _soon.add(id);
    unawaited(_pump());
  }

  /// Brings back [subscription] as [unsubscribe] left it, its book and
  /// events too.
  Future<void> restore(Subscription subscription) async {
    final id = subscription.subjectId;
    if (subscriptions.containsKey(id)) return;
    subscriptions[id] = subscription;
    await _save(subscription);
    notifyListeners();
    edits.add(null);
    _soon.add(id);
    unawaited(_pump());
  }

  /// Fires when the user subscribes, changes a filter or unsubscribes:
  /// what other devices learn of, unlike checks and caching.
  final edits = StreamController<void>.broadcast(sync: true);

  /// The subscriptions as other devices learn of them, by subject id.
  Map<int, Json> get synced => {
    for (final MapEntry(:key, :value) in subscriptions.entries)
      key: value.synced,
  };

  /// Takes a subscription made or changed on another device, by its
  /// [Subscription.synced] value; a new one caches here only with [cache].
  /// Null [value] ends it here too, keeping what it cached.
  Future<void> adopt(int id, Json? value, {required bool cache}) async {
    if (value == null) {
      await unsubscribe(id, edit: false);
      return;
    }
    final filter = SubscriptionFilter.fromJson(object(value['filter']));
    final existing = subscriptions[id];
    if (existing != null) {
      existing.title = '${value['title'] ?? existing.title}';
      existing.coverUrl = value['coverUrl'] as String? ?? existing.coverUrl;
      if (existing.filter != filter) {
        existing
          ..filter = filter
          ..issue = null
          ..failures = 0;
        existing.seen.clear();
        existing.waiting.clear();
        existing.note('在其他设备上改为 ${filter.label}');
      }
      await _save(existing);
      notifyListeners();
      return;
    }
    final subscription = Subscription(
      subjectId: id,
      title: '${value['title'] ?? ''}',
      coverUrl: value['coverUrl'] as String?,
      filter: filter,
      createdAt:
          DateTime.tryParse('${value['createdAt']}')?.toLocal() ??
          DateTime.now(),
      paused: !cache,
      adopted: true,
    );
    subscription.note('从其他设备同步：${filter.label}${cache ? '' : '，这台设备不缓存'}');
    subscriptions[id] = subscription;
    await _save(subscription);
    notifyListeners();
    if (cache) {
      _soon.add(id);
      unawaited(_pump());
    }
  }

  /// The subscriptions synced here from other devices.
  Iterable<int> get adoptedIds => [
    for (final subscription in subscriptions.values)
      if (subscription.adopted) subscription.subjectId,
  ];

  /// Ends here every subscription synced from another device, keeping what
  /// it cached; the other devices keep them.
  Future<void> dropAdopted() async {
    for (final id in adoptedIds.toList()) {
      await unsubscribe(id, edit: false);
    }
  }

  /// Lets this device cache the subscriptions of [ids] too, or stops it.
  Future<void> setPaused(Iterable<int> ids, bool paused) async {
    for (final id in ids) {
      final subscription = subscriptions[id];
      if (subscription == null || subscription.paused == paused) continue;
      subscription.paused = paused;
      subscription.note(paused ? '这台设备不缓存新一话' : '这台设备也开始缓存');
      if (paused) {
        // Checked no more, as if ended here: a check of it that began stops
        // before caching, and a check of every one waits for it no more.
        _soon.remove(id);
        _asked.remove(id);
        _settleRound(subscription, null);
      } else {
        _soon.add(id);
      }
      await _save(subscription);
    }
    notifyListeners();
    unawaited(_pump());
  }

  /// Ends the subscription of [id]; what it cached stays.
  Future<void> unsubscribe(int id, {bool edit = true}) async {
    final subscription = subscriptions.remove(id);
    if (subscription == null) return;
    _soon.remove(id);
    _asked.remove(id);
    _settleRound(subscription, null);
    await store.remove(_scope, '$id');
    notifyListeners();
    if (edit) edits.add(null);
  }

  /// What the subscriptions take in the database.
  Future<({int count, int bytes})> usage() => store.usage(const [_scope]);

  /// [unsubscribe] for all of them.
  Future<void> unsubscribeAll() async {
    for (final id in subscriptions.keys.toList()) {
      await unsubscribe(id);
    }
  }

  /// Every release the BT sites list for [subject], as a check would find
  /// them, for choosing a filter.
  Future<ReleaseSearchResult> browse(
    Subject subject, {
    void Function(ReleaseSearchResult)? onUpdate,
    RequestCancellation? cancel,
  }) => _search(subject, onUpdate: onUpdate, cancel: cancel);

  /// Every entry the online sources list for [subject], as a check would
  /// find them, for previewing what they fill in.
  Future<OnlineReleaseResult> browseOnline(
    Subject subject, {
    void Function(OnlineReleaseResult)? onUpdate,
    RequestCancellation? cancel,
  }) => _searchOnline(subject, onUpdate: onUpdate, cancel: cancel);

  /// The online sources a subscription caches from: enabled on the Sources
  /// page, and not ones whose uploads the user has to confirm.
  List<SourceInstance> get onlineSources => [
    for (final source in releases.registry.usableOf(SourceKind.online))
      if (!source.manualOnly) source,
  ];

  Future<OnlineReleaseResult> _searchOnline(
    Subject subject, {
    void Function(OnlineReleaseResult)? onUpdate,
    RequestCancellation? cancel,
  }) => onlineReleases(
    releases.registry,
    subject,
    names: ResourceTerms.of(subject, null).searchNames,
    onUpdate: onUpdate,
    cancel: cancel,
  );

  /// The BT sites' releases of [subject], searched by every catalogue name
  /// as 查找资源 searches the whole show.
  Future<ReleaseSearchResult> _search(
    Subject subject, {
    void Function(ReleaseSearchResult)? onUpdate,
    RequestCancellation? cancel,
  }) => releases.search(
    subject,
    ResourceTerms.of(subject, null),
    onUpdate: onUpdate,
    cancel: cancel,
  );

  Future<void> _save(Subscription subscription) =>
      store.put(_scope, '${subscription.subjectId}', subscription.toJson());

  Future<void> close() async {
    _closed = true;
    _startupTimer?.cancel();
    _timer?.cancel();
    await edits.close();
    await _downloadChanges?.cancel();
  }
}
