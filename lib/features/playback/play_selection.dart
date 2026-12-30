import 'dart:async';
import 'dart:collection';
import 'dart:io';

import '../../core/app_log.dart';
import '../../core/json.dart';
import '../../core/network.dart';
import '../../core/store.dart';
import '../../domain/catalog.dart';
import '../../domain/play_candidate.dart';
import '../../domain/playback_session.dart';
import '../../domain/resource_title.dart';
import '../../domain/sources.dart';
import '../../domain/torrent_identity.dart';
import '../../domain/transfer.dart';
import '../acquisition/online_candidates.dart';
import '../acquisition/release_search.dart';
import '../acquisition/resource_metadata.dart';
import '../acquisition/source_registry.dart';
import '../acquisition/title_matching.dart';
import '../downloads/download_repository.dart';
import 'play_ranking.dart';
import 'playback_library.dart';

class PlaySelectionRepository {
  PlaySelectionRepository(
    this.store,
    this.library,
    this.downloads,
    this.releases,
    this.registry,
    this.cloud,
  );
  final AppStore store;
  final PlaybackLibrary library;
  final DownloadRepository downloads;
  final ReleaseSearch releases;
  final SourceRegistry registry;
  final CloudIndex cloud;
  final continuity = <int, String>{};
  final _failures = <String, int>{};

  /// Whether played sources are remembered per subject; set by the app from
  /// the playback preference.
  bool Function() remember = () => true;

  /// The releases the user would pick for a subject; set by the app from
  /// its subscription, the filter new subscriptions start from and the
  /// preferred groups.
  ReleaseTaste Function(int subjectId) taste = (_) => const ReleaseTaste();
  final _remembered = <int, RememberedSource?>{};

  /// The source last played for [subjectId], while remembering is on.
  Future<RememberedSource?> remembered(int subjectId) async {
    if (!remember()) return null;
    if (_remembered.containsKey(subjectId)) return _remembered[subjectId];
    final saved = await store.get(rememberedScope, '$subjectId');
    return _remembered[subjectId] = saved == null
        ? null
        : RememberedSource.fromJson(saved);
  }

  Future<void> forget(int subjectId) async {
    _remembered[subjectId] = null;
    await store.remove(rememberedScope, '$subjectId');
    rememberedChanges.add(null);
  }

  /// [forget] for every subject, or those last played before [before].
  Future<void> forgetAll({DateTime? before}) async {
    _remembered.clear();
    await store.clear(const [rememberedScope], before: before);
    rememberedChanges.add(null);
  }

  static const rememberedScope = 'source_preferences';

  /// Fires when the source remembered for a show changes here.
  final rememberedChanges = StreamController<void>.broadcast(sync: true);

  /// Takes the source another device remembered for [subjectId], or
  /// forgets it for null; [updated] is when it was played there.
  Future<void> adoptRemembered(
    int subjectId,
    Json? value, {
    DateTime? updated,
  }) async {
    if (value == null) {
      _remembered[subjectId] = null;
      await store.remove(rememberedScope, '$subjectId');
      return;
    }
    _remembered[subjectId] = RememberedSource.fromJson(value);
    await store.put(rememberedScope, '$subjectId', value, updated: updated);
  }

  /// Cached files, online entries and torrents for [episode], or for the
  /// whole subject without one, ranked for playback by the [search].
  /// [onUpdate] gets the ranking of what is found so far, worked out when
  /// shown.
  Future<List<PlayCandidate>> candidates(
    Subject subject,
    Episode? episode, {
    CandidateSearch search = const CandidateSearch(),
    void Function(List<PlayCandidate> Function() ranked)? onUpdate,
    void Function(SourceProgress)? onProgress,
    RequestCancellation? cancel,
  }) async {
    cancel?.throwIfCancelled();
    // The subject's own last choice outranks the global priority.
    final preferred = await remembered(subject.id);
    cancel?.throwIfCancelled();
    return await _CandidateRun(
      this,
      subject,
      episode,
      search,
      preferred: preferred,
      onUpdate: onUpdate,
      onProgress: onProgress,
    ).run(cancel);
  }

  /// How long automatic playback still waits for slower sources once one
  /// has what it wants: long enough for most sites to answer, short of
  /// feeling stuck.
  static const settleGrace = Duration(seconds: 4);

  /// The grace once the remembered or continuing online line answers and
  /// has not failed before: a line names one source, which nothing slower
  /// outranks. Releases share their keys across versions and sites, so they
  /// keep the full grace.
  static const preferredSettleGrace = Duration(milliseconds: 300);

  /// What automatic playback opens for [episode] without a cache, by the
  /// subject's remembered source family, else the [order]: online first
  /// searches only online entries; BT first takes the best torrent by the
  /// subject's [taste] and plays online only when no torrent has the episode.
  /// A forced [family] (caching the next episode) searches that family alone.
  /// Only confident matches are chosen; `uncertain` says possible ones were
  /// left for the user, `online` that only online sources were searched.
  Future<({PlayCandidate? chosen, bool uncertain, bool online})> pick(
    Subject subject,
    Episode episode, {
    required PlayOrder order,
    String? family,
    void Function(SourceProgress)? onProgress,
    RequestCancellation? cancel,
  }) async {
    final preferred = family == null ? await remembered(subject.id) : null;
    final want =
        family ?? preferred?.family ?? (order.onlineFirst ? 'online' : 'bt');
    final online = want == 'online';
    bool allowed(PlayCandidate c) => family == null || c.family == family;
    final ranked = await candidates(
      subject,
      episode,
      search: CandidateSearch(
        includeDownloads: false,
        includeOnline: online || family == null,
        includeTorrents: !online,
        // PikPak's index is looked up only for a subject played through it.
        includeCloud: want == 'pikpak',
        order: PlayOrder(onlineFirst: online, language: order.language),
        automatic: true,
        useContinuity: true,
        settleOn: (c) =>
            c.family == want &&
            !c.possibleMatch &&
            !describeCandidate(c).batch &&
            switch (c.target) {
              OnlineTarget(:final ref) => ref != null,
              DownloadTarget() || ReleaseTarget() => true,
            },
      ),
      onProgress: onProgress,
      cancel: cancel,
    );
    final playable = ranked.where(
      (c) =>
          allowed(c) &&
          switch (c.target) {
            OnlineTarget(:final ref) => ref != null,
            DownloadTarget() || ReleaseTarget() => true,
          },
    );
    return (
      chosen: playable.where((c) => !c.possibleMatch).firstOrNull,
      uncertain: playable.any((c) => c.possibleMatch),
      online: online,
    );
  }

  /// Opens [candidate] as the episode; a torrent is added first and plays
  /// once its files are known, reporting its task through [onTask].
  Future<PlaybackSession> load(
    PlayCandidate candidate,
    int subjectId,
    int episodeId, {
    RequestCancellation? cancel,
    void Function(String downloadId)? onTask,
  }) async {
    cancel?.throwIfCancelled();
    final ReleaseCandidate release;
    switch (candidate.target) {
      case OnlineTarget(:final ref?):
        final resolved = await registry.resolve(ref, cancel: cancel);
        return library.online(
          resolved,
          subjectId: subjectId,
          episodeId: episodeId,
          title: candidate.title,
        );
      case OnlineTarget():
        throw StateError('请先选择分 P');
      case DownloadTarget(:final downloadId, :final fileId):
        return await library.fromDownload(
          downloadId,
          fileId: fileId,
          subjectId: subjectId,
          episodeId: episodeId,
        );
      case ReleaseTarget(candidate: final found):
        release = found;
    }
    final task = await releases.enqueue(
      release,
      method: candidate.kind == PlayKind.pikpak
          ? CacheMethod.pikpak
          : CacheMethod.bt,
      cancel: cancel,
    );
    onTask?.call(task.id);
    await _awaitFiles(task.id, cancel);
    // The torrent may already be a task added without this episode, or for
    // another one: transfers hand back the task they hold for it.
    return await library.fromDownload(
      task.id,
      subjectId: subjectId,
      episodeId: episodeId,
    );
  }

  /// Waits until the task [id] names a video to play. A magnet does once its
  /// metadata names the files; that takes as long as the swarm takes, so wait
  /// for it rather than for a fixed time. A swarm that never answers sends no
  /// change, so cancelling must end the wait by itself: playback queues
  /// behind it. A task paused before its files were known goes on, as playing
  /// a paused one does; paused again meanwhile, it stays so.
  Future<void> _awaitFiles(String id, RequestCancellation? cancel) async {
    final changes = StreamIterator(downloads.changes.stream);
    final cancelled = Completer<bool>();
    final unlink = cancel?.listen(() {
      if (!cancelled.isCompleted) cancelled.complete(true);
    });
    var resumed = false;
    try {
      while (true) {
        cancel?.throwIfCancelled();
        try {
          downloads.media(id);
          return;
        } on Object catch (e) {
          if (e is! StateError || e is MultipleVideos) rethrow;
          final task = downloads.snapshot().task(id);
          if (!_filesPending(task)) rethrow;
          if (!resumed && task!.status == DownloadStatus.paused) {
            resumed = true;
            await downloads.resume(id);
            continue;
          }
        }
        if (!await Future.any([changes.moveNext(), cancelled.future])) {
          throw StateError('下载已停止');
        }
      }
    } finally {
      unlink?.call();
      await changes.cancel();
    }
  }

  /// Whether [task] is still to learn or check its files. Once it downloads
  /// or is done they are known, and one without a video never gets one.
  static bool _filesPending(DownloadTask? task) => switch (task?.status) {
    DownloadStatus.metadata ||
    DownloadStatus.checking ||
    DownloadStatus.queued ||
    DownloadStatus.paused => true,
    DownloadStatus.downloading ||
    DownloadStatus.seeding ||
    DownloadStatus.completed ||
    DownloadStatus.failed ||
    null => false,
  };

  /// Records [candidate] as the subject's source for the next episodes, and
  /// for later runs while remembering is on. Cached files are not choices.
  Future<void> played(int subjectId, PlayCandidate candidate) async {
    continuity[subjectId] = candidate.continuityKey;
    if (!remember() || candidate.kind == PlayKind.local) return;
    final source = RememberedSource.of(candidate);
    final previous = _remembered[subjectId];
    _remembered[subjectId] = source;
    await store.put(rememberedScope, '$subjectId', source.toJson());
    if (previous?.key != source.key) rememberedChanges.add(null);
  }

  void failed(PlayCandidate candidate) {
    _failures[candidate.id] = (_failures[candidate.id] ?? 0) + 1;
    candidate.health = -_failures[candidate.id]!;
  }
}

final _infoHash = RegExp(r'^[0-9a-f]{40}$');

/// A torrent fetched over BT, or through PikPak when its index holds it; both
/// belong to the site that listed the torrent.
PlayCandidate _releaseCandidate(
  ReleaseCandidate candidate,
  int order, {
  PlayKind kind = PlayKind.bt,
  ResourceTitleInfo? described,
}) {
  final release = candidate.release;
  final info =
      described ??
      describeResource(release.title, releaseGroups: release.releaseGroups);
  final cloud = kind == PlayKind.pikpak;
  return PlayCandidate(
    kind: kind,
    provider: candidate.sourceId,
    providerLabel: cloud ? 'PikPak' : candidate.sourceName,
    title: info.title,
    line: info.groups.join(' & '),
    quality: info.quality,
    languages: info.languages,
    target: ReleaseTarget(candidate),
    instant: false,
    order: order,
  );
}

/// What [PlaySelectionRepository.candidates] searches and how it ranks.
/// [terms] default to the catalogue names and chapter number. With
/// [includeCloud], torrents PikPak's index holds are PikPak candidates too.
/// [automatic] playback leaves out sources needing a manual choice and
/// optional site pages, and with [settleOn] stops waiting
/// [PlaySelectionRepository.settleGrace] after a result it accepts.
class CandidateSearch {
  const CandidateSearch({
    this.terms,
    this.includeDownloads = true,
    this.includeOnline = true,
    this.includeTorrents = true,
    this.includeCloud = true,
    this.order = const PlayOrder(),
    this.automatic = false,
    this.useContinuity = false,
    this.settleOn,
  });
  final ResourceTerms? terms;
  final bool includeDownloads;
  final bool includeOnline;
  final bool includeTorrents;
  final bool includeCloud;
  final PlayOrder order;
  final bool automatic;
  final bool useContinuity;
  final bool Function(PlayCandidate)? settleOn;
}

/// One [PlaySelectionRepository.candidates] search: what it found so far,
/// and when it settles.
class _CandidateRun {
  _CandidateRun(
    this.repository,
    this.subject,
    this.episode,
    this.search, {
    required this.preferred,
    required this.onUpdate,
    required this.onProgress,
  }) : terms = search.terms ?? ResourceTerms.of(subject, episode),
       order = PlayOrder(
         onlineFirst: preferred != null
             ? preferred.family == 'online'
             : search.order.onlineFirst,
         language: search.order.language,
       ),
       cloud = _CloudLookups(repository.cloud, onProgress);

  final PlaySelectionRepository repository;
  final Subject subject;
  final Episode? episode;
  final CandidateSearch search;
  final ResourceTerms terms;
  final RememberedSource? preferred;

  /// The [search]'s order, unless the subject's own last choice outranks it.
  final PlayOrder order;
  final void Function(List<PlayCandidate> Function() ranked)? onUpdate;
  final void Function(SourceProgress)? onProgress;
  final _CloudLookups cloud;
  final found = <String, PlayCandidate>{};

  // Searches still running once the result is settled are dropped.
  final searches = RequestCancellation();
  final settled = Completer<void>();
  Timer? grace;
  late final bool searchCloud;

  int get subjectId => subject.id;

  // The taste is read on each ranking: the resource page ranks again as
  // the preferred groups are dragged in its group filter.
  List<PlayCandidate> ranked() => rankPlayCandidates(
    found.values,
    order: order,
    remembered: preferred,
    continuity: search.useContinuity ? repository.continuity[subjectId] : null,
    singleEpisode: episode != null,
    taste: repository.taste(subjectId),
  );

  void add(Iterable<PlayCandidate> values) {
    if (searches.isCancelled) return;
    final continuityKey = search.useContinuity
        ? repository.continuity[subjectId]
        : null;
    var hasQualifying = false;
    var hasPreferredLine = false;
    final settleOn = search.settleOn;
    for (final candidate in values) {
      candidate.health = -(repository._failures[candidate.id] ?? 0);
      found[candidate.id] = candidate;
      if (settleOn != null && settleOn(candidate)) {
        hasQualifying = true;
        hasPreferredLine |= _preferredLine(candidate, continuityKey);
      }
    }
    if (hasPreferredLine && !_settlingFast) {
      _settlingFast = true;
      _settleAfter(PlaySelectionRepository.preferredSettleGrace);
    } else if (hasQualifying && grace == null) {
      _settleAfter(PlaySelectionRepository.settleGrace);
    }
    onUpdate?.call(ranked);
  }

  bool _settlingFast = false;

  /// The remembered or continuing online line, answering and not failed
  /// before.
  bool _preferredLine(PlayCandidate candidate, String? continuityKey) =>
      candidate.kind == PlayKind.online &&
      candidate.health == 0 &&
      (preferred?.affinity(candidate) == 2 ||
          (continuityKey != null && candidate.continuityKey == continuityKey));

  void _settleAfter(Duration wait) {
    grace?.cancel();
    grace = Timer(wait, () {
      if (!settled.isCompleted) settled.complete();
    });
  }

  Future<List<PlayCandidate>> run(RequestCancellation? cancel) async {
    // Cancelling stops waiting at once, PikPak lookups included.
    final unlink = cancel?.listen(() {
      searches.cancel();
      if (!settled.isCompleted) settled.complete();
    });
    try {
      await _addDownloads();
    } on Object {
      unlink?.call();
      rethrow;
    }
    final onlineRequest = search.includeOnline
        ? OnlineCandidateSearch(
            repository.registry,
            subject,
            episode,
            names: terms.searchNames,
            onProgress: onProgress,
            onUpdate: add,
            cancel: searches,
            includeManual: !search.automatic,
          ).run()
        : Future<void>.value();
    searchCloud =
        search.includeTorrents &&
        search.includeCloud &&
        repository.cloud.available &&
        repository.registry.isEnabled('pikpak');
    final sourceRequest = search.includeTorrents
        ? repository.releases
              .search(
                subject,
                terms,
                episodeId: episode?.id,
                cancel: searches,
                includeMetadata: !search.automatic,
                onUpdate: _addReleases,
              )
              .then(_addReleases)
        : Future<void>.value();
    try {
      await Future.any([
        _everything(onlineRequest, sourceRequest),
        settled.future,
      ]);
    } on RequestCancelled {
      cancel?.throwIfCancelled();
      // A settled search cancelled the sources still running.
    } finally {
      grace?.cancel();
      unlink?.call();
      searches.cancel();
    }
    cancel?.throwIfCancelled();
    return ranked();
  }

  Future<void> _everything(
    Future<void> onlineRequest,
    Future<void> sourceRequest,
  ) async {
    await Future.wait([onlineRequest, sourceRequest]);
    cloud.sourcesDone = true;
    if (searchCloud) {
      cloud.report();
      await Future.wait(cloud.checks);
    }
  }

  Future<void> _addDownloads() async {
    final episode = this.episode;
    final episodeId = episode?.id;
    final store = repository.store;
    final downloads = repository.downloads;
    final binding = episodeId == null || !search.includeDownloads
        ? null
        : await store.get('episode_files', '$subjectId:$episodeId');
    final snapshot = downloads.snapshot();
    final tasks = search.includeDownloads
        ? [
            ...snapshot.forSubject(subjectId),
            // A torrent added before without this subject, as by hand, that
            // [load] played as the episode.
            if (binding?['downloadId'] case final String id)
              if (snapshot.task(id) case final task?
                  when task.subjectId != subjectId)
                task,
          ]
        : const <DownloadTask>[];
    for (final task in tasks) {
      final bound = binding?['downloadId'] == task.id;
      final file = episode == null
          ? null
          : episodeFiles(subject, task)[episode.id];
      if (episodeId != null &&
          !bound &&
          file == null &&
          task.episodeId != episodeId) {
        continue;
      }
      try {
        final media = downloads.media(
          task.id,
          fileId: bound ? binding!['fileId'] as String? : file?.id,
        );
        if (_unplayable(task, media)) continue;
        add([_downloadCandidate(task, media)]);
      } on Object catch (e) {
        if (e is! StateError) rethrow;
        // A task awaiting metadata cannot supply a playable file yet.
      }
    }
  }

  bool _unplayable(DownloadTask task, TransferMedia media) =>
      (media.incomplete &&
          task.cloud &&
          !repository.registry.isEnabled('pikpak')) ||
      (!media.incomplete && !File(media.file.path).existsSync());

  // For one episode, releases stating other episodes are left out.
  bool _holdsInfo(ResourceTitleInfo info) {
    final episode = this.episode;
    return episode == null || releaseMayHold(subject, episode, info);
  }

  void _addReleases(ReleaseSearchResult result) {
    if (searches.isCancelled) return;
    final onProgress = this.onProgress;
    if (onProgress != null) result.sources.forEach(onProgress);
    final batch = <PlayCandidate>[];
    for (final (index, candidate) in result.candidates.indexed) {
      final release = candidate.release;
      final info = describeResource(
        release.title,
        releaseGroups: release.releaseGroups,
      );
      if (!_holdsInfo(info)) continue;
      final hash = torrentIdentity(release.locator);
      batch.add(_releaseCandidate(candidate, index, described: info));
      if (cloud.held.contains(hash)) {
        batch.add(
          _releaseCandidate(
            candidate,
            index,
            kind: PlayKind.pikpak,
            described: info,
          ),
        );
      }
      if (searchCloud && _infoHash.hasMatch(hash) && cloud.checked.add(hash)) {
        cloud.checks.add(
          cloud.check(
            hash,
            searches,
            onHeld: () => add([
              _releaseCandidate(
                candidate,
                index,
                kind: PlayKind.pikpak,
                described: info,
              ),
            ]),
          ),
        );
      }
    }
    if (batch.isNotEmpty) add(batch);
    if (searchCloud) cloud.report();
  }
}

/// PikPak index lookups of a search's torrents, a few at a time: a page of
/// results at once would flood the API.
class _CloudLookups {
  _CloudLookups(this.cloud, this.onProgress);
  final CloudIndex cloud;
  final void Function(SourceProgress)? onProgress;

  // Torrents by info hash: checked against the index, and held there.
  final checked = <String>{};
  final held = <String>{};
  final checks = <Future<void>>[];
  bool sourcesDone = false;
  var _done = 0;
  var _failed = 0;
  var _slots = 8;
  String? _issue;
  final _turns = Queue<Completer<void>>();

  void report() => onProgress?.call(
    SourceProgress(
      sourceId: 'pikpak',
      sourceName: 'PikPak',
      total: checked.length,
      completed: _done,
      failed: _failed,
      resultCount: held.length,
      message: _issue,
      status: _done < checked.length || !sourcesDone
          ? SearchStatus.loading
          : _failed == 0
          ? SearchStatus.ready
          : _failed == _done
          ? SearchStatus.error
          : SearchStatus.partial,
    ),
  );

  Future<void> check(
    String hash,
    RequestCancellation searches, {
    required void Function() onHeld,
  }) async {
    // A finished lookup hands its slot to the next waiting one.
    if (_slots == 0) {
      final turn = Completer<void>();
      _turns.add(turn);
      await turn.future;
    } else {
      _slots--;
    }
    try {
      if (!searches.isCancelled && await cloud.holds(hash)) {
        held.add(hash);
        onHeld();
      }
    } on Object catch (error) {
      _failed++;
      _issue = appLog.failed('查询 PikPak 有没有这个资源', error);
    } finally {
      if (_turns.isNotEmpty) {
        _turns.removeFirst().complete();
      } else {
        _slots++;
      }
      _done++;
      if (_done == checked.length || _done % 4 == 0) report();
    }
  }
}

PlayCandidate _downloadCandidate(DownloadTask task, TransferMedia media) {
  final info = describeResource(task.title, releaseGroups: task.releaseGroups);
  return PlayCandidate(
    kind: !media.incomplete
        ? PlayKind.local
        : switch (task.method) {
            CacheMethod.bt => PlayKind.bt,
            CacheMethod.pikpak => PlayKind.pikpak,
            CacheMethod.online => PlayKind.online,
          },
    provider: task.method.name,
    providerLabel: switch (task.method) {
      CacheMethod.bt => 'BT 缓存',
      CacheMethod.pikpak => 'PikPak',
      CacheMethod.online => task.source ?? '在线缓存',
    },
    title: task.title,
    line: info.groups.join(' & '),
    quality: info.quality,
    languages: info.languages,
    target: DownloadTarget(task.id, media.file.id, task),
    instant: true,
  );
}
