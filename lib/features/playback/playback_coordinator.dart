import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import '../../core/app_log.dart';
import '../../core/network.dart';
import '../../core/notices.dart';
import '../../domain/catalog.dart';
import '../../domain/play_candidate.dart';
import '../../domain/playback_session.dart';
import '../../domain/sources.dart';
import '../../domain/transfer.dart';
import '../acquisition/saved_results.dart';
import '../downloads/download_repository.dart';
import '../tracking/tracking_repository.dart';
import 'play_ranking.dart';
import 'play_selection.dart';
import 'playback.dart';
import 'playback_library.dart';

/// Window operations the coordinator drives; implemented by the app shell.
abstract interface class PlaybackShell {
  bool get showingPlayer;

  /// Switches to the player route, remembering the page being left.
  void enterPlayer();
  void showError(String issue);

  /// Lets the user pick a source for [episode]; null when dismissed.
  Future<PlayCandidate?> chooseCandidate(Subject subject, Episode episode);

  /// Opens resource search for [episode]: the player's own sheet while the
  /// player shows, else the resources page.
  Future<void> openResources(Subject subject, Episode episode);

  /// Leaves for the cache page, where a notice leads.
  void openDownloads();

  /// Completes once the player's video texture is no longer drawn.
  Future<void> videoDetached();
}

/// A chosen source that could not be played; nothing else is tried for it.
class PlaybackFailure {
  const PlaybackFailure(this.reason, this.episode);
  final String reason;
  final Episode episode;
}

/// The player route opened before a session starts: an episode whose source
/// is being chosen, or a cached file being opened.
class PreparingPlayback {
  const PreparingPlayback({
    required this.title,
    this.detail,
    this.coverUrl,
    this.subject,
    this.episode,
    this.status,
    this.source,
    this.downloadId,
    this.failed,
  });

  PreparingPlayback.episode(Subject this.subject, Episode this.episode)
    : title = subject.title,
      detail = '${episode.label}  ${episode.title}',
      coverUrl = subject.coverUrl,
      status = null,
      source = null,
      downloadId = null,
      failed = null;

  final String title;
  final String? detail;
  final String? coverUrl;

  /// Set for an episode; choosing another source needs both.
  final Subject? subject;
  final Episode? episode;

  /// The current step, such as searching, resolving an address or opening
  /// the video.
  final String? status;

  final PlayCandidate? source;

  /// The download being started or streamed, whose live state is shown.
  final String? downloadId;

  /// Why no playable source could be started.
  final String? failed;

  PreparingPlayback _copy({
    String? status,
    PlayCandidate? source,
    String? downloadId,
    String? failed,
  }) => PreparingPlayback(
    title: title,
    detail: detail,
    coverUrl: coverUrl,
    subject: subject,
    episode: episode,
    status: status ?? this.status,
    source: source ?? this.source,
    downloadId: downloadId ?? this.downloadId,
    failed: failed,
  );
}

/// Selects a source, opens it, checks for a first frame, refreshes a failed
/// online address once, and prepares autoplay. A source that still fails
/// stops with its reason; another one is never picked in its place. Request
/// tickets and cancellation keep superseded work from reaching the player.
class PlaybackCoordinator extends ChangeNotifier {
  PlaybackCoordinator(
    this.playback,
    this.selection,
    this.library,
    this.tracking,
    this.downloads,
  ) {
    playback.resolveNext = _prepareAutoplay;
    playback.addListener(_markWatched);
    _subscriptions.add(
      playback.positions.listen((_) {
        _markWatched();
        _considerCacheNext();
      }),
    );
    _subscriptions.add(
      playback.errors.listen((reason) {
        if (_activeCandidate != null &&
            !playback.opening &&
            shell.showingPlayer) {
          unawaited(_recover(reason));
        }
      }),
    );
    _subscriptions.add(
      playback.buffering.listen((buffering) {
        _bufferDeadline?.cancel();
        // A transfer stream buffers while its data arrives; that is not a
        // failing source.
        if (buffering &&
            _activeCandidate?.kind == PlayKind.online &&
            !playback.opening &&
            shell.showingPlayer) {
          _watchBuffering();
        }
      }),
    );
  }
  final Playback playback;
  final PlaySelectionRepository selection;
  final PlaybackLibrary library;
  final TrackingRepository tracking;
  final DownloadRepository downloads;
  late PlaybackShell shell;

  Subject? _subject;

  /// Subject of the player route, with its episode list; marks still being
  /// saved show already.
  Subject? get subject {
    final saved = _subject;
    if (saved == null || _marks.isEmpty) return saved;
    final marked = {
      for (final (:episodeId, :status) in _marks) episodeId: status,
    };
    return saved.copyWith(
      episodes: [
        for (final episode in saved.episodes)
          if (marked[episode.id] case final status?)
            episode.withStatus(status)
          else
            episode,
      ],
    );
  }

  /// The episode marks still being saved, oldest first.
  final _marks = <({int episodeId, EpisodeStatus status})>[];

  /// Ends when the last mark made has been saved or has failed.
  Future<void> _marking = Future.value();
  PreparingPlayback? preparing;

  /// Why the chosen source stopped while a video is open.
  PlaybackFailure? failure;
  int _preparingTicket = 0;
  late Future<void> Function() _retryPreparing;
  final _subscriptions = <StreamSubscription<dynamic>>[];
  Future<void> _operations = Future.value();
  (String, String)? _watchedSession;
  Future<void>? _closing;
  bool _closed = false;
  int _selectionRequest = 0;
  int _playbackRequest = 0;
  RequestCancellation _selectionCancel = RequestCancellation();
  PlayCandidate? _activeCandidate;
  Subject? _candidateSubject;
  Episode? _candidateEpisode;
  bool _recovering = false;
  bool _onlineRefreshed = false;
  Timer? _firstFrameDeadline;
  Timer? _bufferDeadline;

  void _cancelDeadlines() {
    _firstFrameDeadline?.cancel();
    _bufferDeadline?.cancel();
  }

  int _longBufferCount = 0;
  DateTime? _lastLongBuffer;

  /// Acts on the second long stall within two minutes.
  void _watchBuffering() {
    _bufferDeadline = Timer(const Duration(seconds: 15), () {
      // Reconnecting plays on, which a video the user paused must not.
      if (!playback.playing) return _watchBuffering();
      final now = DateTime.now();
      if (_lastLongBuffer == null ||
          now.difference(_lastLongBuffer!) > const Duration(minutes: 2)) {
        _longBufferCount = 0;
      }
      _lastLongBuffer = now;
      if (++_longBufferCount < 2) return;
      // A fresh address often ends the stall; past that the stream keeps
      // going and the choice of another source stays the user's.
      if (_onlineRefreshed) {
        playback.notices.show(
          const Notice(
            '一直在缓冲',
            detail: '可以在侧栏换个资源',
            tone: NoticeTone.warning,
            key: 'playback-buffering',
          ),
        );
      } else {
        unawaited(_recover('播放反复长时间缓冲'));
      }
    });
  }

  /// The source last chosen for playback, shown beside the video.
  PlayCandidate? get activeCandidate => _activeCandidate;

  /// The source the playing subject remembers for its next episodes.
  RememberedSource? remembered;

  /// The session whose next episode was considered for caching.
  String? _cacheNextSession;
  RequestCancellation? _cacheNextCancel;

  Future<void> _loadRemembered(int subjectId) async {
    final value = await selection.remembered(subjectId);
    if (_closed || _candidateSubject?.id != subjectId) return;
    remembered = value;
    notifyListeners();
  }

  /// Stops preferring the playing subject's remembered source.
  Future<void> forgetSource() async {
    final id = _candidateSubject?.id;
    if (id == null) return;
    await selection.forget(id);
    remembered = null;
    notifyListeners();
  }

  int _nextSelection() {
    _selectionCancel.cancel();
    _selectionCancel = RequestCancellation();
    if (failure != null) {
      failure = null;
      notifyListeners();
    }
    return ++_selectionRequest;
  }

  /// Runs [action], which the log calls [doing], and shows its failure.
  Future<void> _perform(String doing, Future<void> Function() action) async {
    try {
      await action();
    } on RequestCancelled {
      return;
    } on Object catch (e, stack) {
      shell.showError(appLog.failed(doing, e, stack));
    }
  }

  void _markWatched() {
    final current = playback.session;
    if (_closed ||
        current == null ||
        current.standalone ||
        playback.opening ||
        playback.error != null) {
      return;
    }
    final subjectId = current.subjectId;
    final episodeId = current.episodeId;
    final key = (current.id, tracking.account.userId);
    if (subjectId == null || episodeId == null || _watchedSession == key) {
      return;
    }
    if (!playback.settings.autoMarkWatched || !playback.watchedTo(.8)) return;
    _watchedSession = key;
    unawaited(
      _perform(
        '标记剧集',
        () => _setEpisode(subjectId, episodeId, EpisodeStatus.watched),
      ),
    );
  }

  Future<void> markEpisode(Episode episode, EpisodeStatus status) =>
      _setEpisode(episode.subjectId, episode.id, status);

  /// Shows the mark at once and saves it after those made before; it no
  /// longer shows when that fails.
  Future<void> _setEpisode(
    int subjectId,
    int episodeId,
    EpisodeStatus status,
  ) async {
    final mark = (episodeId: episodeId, status: status);
    _marks.add(mark);
    notifyListeners();
    final earlier = _marking;
    final ended = Completer<void>();
    _marking = ended.future;
    await earlier;
    try {
      await _saveEpisode(subjectId, episodeId, status);
    } on Object {
      await _readProgress(subjectId);
      rethrow;
    } finally {
      _marks.remove(mark);
      ended.complete();
      if (!_closed) notifyListeners();
    }
  }

  /// Shows the progress saved for [subjectId] again: the subject may have
  /// been read while a mark that then failed was written.
  Future<void> _readProgress(int subjectId) async {
    final shown = _subject;
    if (shown == null || shown.id != subjectId) return;
    final saved = await tracking.withProgress(shown);
    if (identical(_subject, shown)) _subject = saved;
  }

  /// Bangumi rejects episode progress for subjects outside the collection,
  /// so watching one first adds the subject to 在看 and says so.
  Future<void> _saveEpisode(
    int subjectId,
    int episodeId,
    EpisodeStatus status,
  ) async {
    final collecting =
        status == EpisodeStatus.watched &&
        await tracking.collectionStatus(subjectId) == null;
    try {
      if (collecting) {
        await tracking.setCollection(
          subjectId,
          const CollectionChange(status: CollectionStatus.watching),
        );
      }
      await tracking.setEpisode(subjectId, episodeId, status);
    } on SyncFailure catch (e, stackTrace) {
      final action = status == EpisodeStatus.watched ? '标记看过' : '取消看过';
      Error.throwWithStackTrace(
        SyncFailure('$action失败：${e.userMessage}', e.cause),
        stackTrace,
      );
    }
    final current = _subject;
    if (collecting) {
      playback.notices.show(
        Notice(
          '已加入在看',
          detail: current?.id == subjectId
              ? '标记看过需要先收藏，已把「${current!.title}」加入在看'
              : '标记看过需要先收藏，已自动加入在看',
          tone: NoticeTone.done,
          key: 'auto-collect:$subjectId',
        ),
      );
    }
    if (_subject?.id != subjectId) return;
    _record(
      episodeId,
      status,
      collection: collecting
          ? const SubjectCollection(status: CollectionStatus.watching)
          : null,
    );
  }

  void _record(
    int episodeId,
    EpisodeStatus status, {
    SubjectCollection? collection,
  }) => _subject = _subject?.copyWith(
    collection: collection,
    episodes: [
      for (final episode in _subject!.episodes)
        if (episode.id == episodeId) episode.withStatus(status) else episode,
    ],
  );

  /// Drops pending selection, checks and autoplay.
  void cancel() {
    playback.cancelAutoplay();
    _nextSelection();
    _cancelDeadlines();
    _playbackRequest++;
  }

  /// Leaves the player: [cancel]s and clears the preparing state.
  void leave() {
    cancel();
    _preparingTicket++;
    preparing = null;
  }

  /// Closes the video after queued playback work, saving its place and
  /// freeing what it held, then runs [afterwards]. Playing again reloads it.
  void stop(Future<void> Function() afterwards) {
    _operations = _operations.then(
      (_) => _perform('关闭视频', () async {
        await playback.unload(shell.videoDetached);
        await afterwards();
      }),
    );
  }

  /// Opens a session that needs no source selection, such as a chosen file,
  /// entering the player at once in a preparing state titled [title].
  Future<void> play(
    Future<PlaybackSession> Function() load, {
    required String title,
    String? coverUrl,
    String? downloadId,
  }) async {
    final request = _nextSelection();
    _activeCandidate = null;
    // A chosen file has no source choice to show beside it.
    remembered = null;
    _cancelDeadlines();
    final ticket = _enterPreparing(
      PreparingPlayback(
        title: title,
        coverUrl: coverUrl,
        status: '正在打开视频…',
        downloadId: downloadId,
      ),
      retry: () =>
          play(load, title: title, coverUrl: coverUrl, downloadId: downloadId),
    );
    try {
      await _queue(() async {
        final session = await load();
        if (_closed || request != _selectionRequest) {
          downloads.releaseStreamsExcept(playback.session?.streamId);
          return;
        }
        await playback.open(session);
        if (playback.error != null) throw StateError(playback.error!);
      }, isCurrent: () => request == _selectionRequest);
    } on Object catch (error) {
      _failPreparing(ticket, appLog.failed('播放缓存的视频', error));
    }
  }

  /// Runs [open] after the playback operations before it, unless a newer
  /// one replaced it while waiting; its failure reaches the caller.
  Future<void> _queue(
    Future<void> Function() open, {
    required bool Function() isCurrent,
  }) {
    final ticket = ++_playbackRequest;
    final operation = _operations.then((_) async {
      if (_closed || ticket != _playbackRequest) return;
      final previousSessionId = playback.session?.id;
      await open();
      if (_closed || ticket != _playbackRequest || !isCurrent()) {
        if (playback.session?.id != previousSessionId) {
          await playback.player.pause();
          await playback.saveProgress();
        }
        return;
      }
      _show(ticket);
    });
    _operations = operation.catchError((Object _) {
      // Failure reaches only the caller.
      return;
    });
    return operation;
  }

  /// Plays [episode] of the subject on the player route, picking its source
  /// as every other automatic start does.
  void playEpisode(Episode episode) {
    final current = _subject;
    if (current != null) {
      unawaited(
        prepare(current, episode, () => selectEpisode(current, episode)),
      );
    }
  }

  /// The cached copy of [episode] that plays first, if it has one. A cache
  /// that cannot open is reported rather than replaced by another source
  /// when [strict]; an unfinished one streams from its transfer.
  Future<PlayCandidate?> _cached(
    Subject item,
    Episode episode, {
    required RequestCancellation cancel,
    bool strict = true,
  }) async {
    if (!(await library.playableEpisodes(item.id)).contains(episode.id)) {
      return null;
    }
    final local = await selection.candidates(
      item,
      episode,
      search: CandidateSearch(
        includeOnline: false,
        includeTorrents: false,
        useContinuity: true,
        order: PlayOrder(language: playback.settings.subtitleLanguage),
      ),
      cancel: cancel,
    );
    if (local.isEmpty && strict) {
      throw StateError('${episode.label}的缓存暂时无法播放');
    }
    return local.firstOrNull;
  }

  /// Plays a cached file when one exists, otherwise the source [_pick]
  /// chooses; the preparing player shows the search and the choice.
  Future<void> selectEpisode(Subject item, Episode episode) async {
    playback.cancelAutoplay();
    final request = _nextSelection();
    final cancel = _selectionCancel;
    _activeCandidate = null;
    _cancelDeadlines();
    final local = await _cached(item, episode, cancel: cancel);
    if (_closed || request != _selectionRequest) return;
    if (local != null) {
      await playCandidate(local, item, episode);
      return;
    }
    final chosen = await _pick(item, episode, cancel: cancel, show: true);
    if (_closed || request != _selectionRequest) return;
    if (chosen.candidate case final candidate?) {
      _preparingStep(source: candidate);
      await playCandidate(candidate, item, episode, picked: true);
    } else {
      _failPreparing(_preparingTicket, chosen.reason!);
    }
  }

  /// The source automatic playback opens for [episode], or why there is
  /// none; [show] reports the search on the preparing player.
  Future<({PlayCandidate? candidate, String? reason})> _pick(
    Subject item,
    Episode episode, {
    required RequestCancellation cancel,
    bool show = false,
  }) async {
    final settings = playback.settings;
    final onlineFirst = settings.onlineFirst(item);
    final sources = <String, SourceProgress>{};
    if (show) {
      _preparingStep(status: onlineFirst ? '正在查找在线资源…' : '正在查找资源…');
    }
    // Reports arriving after the pick, or for a replaced one, are dropped.
    var done = false;
    final result = await selection.pick(
      item,
      episode,
      order: PlayOrder(
        onlineFirst: onlineFirst,
        language: settings.subtitleLanguage,
      ),
      cancel: cancel,
      onProgress: show
          ? (progress) {
              if (done || cancel.isCancelled) return;
              sources[progress.sourceId] = progress;
              _preparingStep(status: _searchStatus(sources.values));
            }
          : null,
    );
    done = true;
    if (result.chosen case final chosen?) {
      return (candidate: chosen, reason: null);
    }
    return (
      candidate: null,
      reason: result.uncertain
          ? '只找到可能不是这部番的资源，请自己选择'
          : result.online
          ? '没有找到能在线播放的${episode.label}，可以选择资源下载观看'
          : '没有找到${episode.label}的资源，可以换个关键词搜索',
    );
  }

  /// Plays [episode]'s cache when it has one, otherwise lets the user pick a
  /// source.
  Future<void> openEpisode(Subject item, Episode episode) async {
    if ((await library.playableEpisodes(item.id)).contains(episode.id)) {
      await prepare(item, episode, () => selectEpisode(item, episode));
    } else {
      await chooseSource(item, episode);
    }
  }

  /// Plays [item]'s cache from where it was left: the last played episode
  /// while unfinished, else the first cached episode after it, else the first
  /// cached one. An episode played to the automatic watched mark counts as
  /// finished.
  Future<void> continueCache(Subject item) async {
    final available = await library.playableEpisodes(item.id);
    final last = await library.lastPlayed(item.id);
    final episodes = item.episodes;
    final cached = [
      for (final (index, episode) in episodes.indexed)
        if (available.contains(episode.id)) index,
    ];
    if (cached.isEmpty) throw StateError('没有可以播放的缓存');
    var start = cached.first;
    if (last case (:final episodeId, :final progress)) {
      final played = episodes.indexWhere((e) => e.id == episodeId);
      final finished =
          progress.completed ||
          (playback.settings.autoMarkWatched &&
              progress.duration > 0 &&
              progress.position >= progress.duration * .8);
      if (played >= 0) {
        start = cached.firstWhere(
          (index) => finished ? index > played : index >= played,
          orElse: () => cached.first,
        );
      }
    }
    final episode = episodes[start];
    await prepare(item, episode, () => selectEpisode(item, episode));
  }

  /// Lets the user pick a source for [episode] and plays it; in a playing
  /// player that is its own resource sheet.
  Future<void> chooseSource(Subject item, Episode episode) async {
    cancel();
    if (shell.showingPlayer && preparing == null && playback.uri != null) {
      await shell.openResources(item, episode);
      return;
    }
    // The search being replaced stops reporting on the preparing player,
    // whose outcome is now the choice.
    if (preparing != null) _preparingTicket++;
    final chosen = await shell.chooseCandidate(item, episode);
    if (_closed) return;
    if (chosen != null) {
      // Prepared afresh, so a failure shown before gives way to the steps
      // of opening the chosen source.
      await prepare(item, episode, () => playCandidate(chosen, item, episode));
    } else if (preparing != null) {
      _failPreparing(_preparingTicket, '没有选择资源');
    }
  }

  /// Enters the player on [value], which stands in for the video until
  /// [_show] clears it or [_failPreparing] says why none plays; the ticket
  /// says whether it is still the one shown.
  int _enterPreparing(
    PreparingPlayback value, {
    required Future<void> Function() retry,
  }) {
    // The video being left stays where it was, behind the preparing view.
    unawaited(playback.pause());
    shell.enterPlayer();
    final ticket = ++_preparingTicket;
    _retryPreparing = retry;
    _subject = value.subject;
    preparing = value;
    notifyListeners();
    return ticket;
  }

  /// Enters the player for [item], of which only its list entry is known,
  /// and plays the episode [find] reads is next.
  Future<void> prepareNext(
    Subject item,
    Future<(Subject, Episode)> Function() find,
  ) async {
    playback.cancelAutoplay();
    // What was still being chosen must not open meanwhile.
    _nextSelection();
    _cancelDeadlines();
    final ticket = _enterPreparing(
      PreparingPlayback(
        title: item.title,
        coverUrl: item.coverUrl,
        status: '正在读取剧集…',
      ),
      retry: () => prepareNext(item, find),
    );
    final (Subject, Episode) next;
    try {
      next = await find();
    } on Object catch (e) {
      _failPreparing(ticket, appLog.failed('查找要播放的一话', e));
      return;
    }
    if (_closed || ticket != _preparingTicket) return;
    final (subject, episode) = next;
    await prepare(subject, episode, () => selectEpisode(subject, episode));
  }

  /// Enters the player at once and keeps it in a preparing state until
  /// [start] opens a session or fails.
  Future<void> prepare(
    Subject item,
    Episode episode,
    Future<void> Function() start,
  ) async {
    final ticket = _enterPreparing(
      PreparingPlayback.episode(item, episode),
      retry: () => prepare(item, episode, () => selectEpisode(item, episode)),
    );
    try {
      await start();
    } on RequestCancelled {
      return;
    } on Object catch (e) {
      _failPreparing(ticket, appLog.failed('准备播放', e));
      return;
    }
    _failPreparing(ticket, '没能开始播放，可以换一个资源再试');
  }

  void retryPreparing() => unawaited(_perform('准备播放', _retryPreparing));

  void retryFailure() {
    final candidate = _activeCandidate;
    final item = _candidateSubject;
    final episode = _candidateEpisode;
    if (candidate == null || item == null || episode == null) return;
    unawaited(_perform('准备播放', () => playCandidate(candidate, item, episode)));
  }

  void choosePreparing() {
    final PreparingPlayback(:subject, :episode) = preparing!;
    unawaited(_perform('选择播放来源', () => chooseSource(subject!, episode!)));
  }

  void _failPreparing(int ticket, String reason) {
    final current = preparing;
    if (_closed ||
        ticket != _preparingTicket ||
        current == null ||
        current.failed != null) {
      return;
    }
    preparing = current._copy(failed: reason);
    notifyListeners();
  }

  /// Shows the step a preparing player is at, the source it picked and the
  /// download it waits on.
  void _preparingStep({
    String? status,
    PlayCandidate? source,
    String? downloadId,
  }) {
    final current = preparing;
    if (_closed || current == null || current.failed != null) return;
    preparing = current._copy(
      status: status,
      source: source,
      downloadId: downloadId,
    );
    notifyListeners();
  }

  /// Opens [candidate] as [episode]. [recoveryOf] is the request [_recover]
  /// retries; it stays that request's, so a video started meanwhile wins.
  Future<void> playCandidate(
    PlayCandidate candidate,
    Subject item,
    Episode episode, {
    int? recoveryOf,
    bool picked = false,
    Duration? recoveryPosition,
  }) async {
    final recovery = recoveryOf != null;
    final request = recoveryOf ?? _nextSelection();
    final cancellation = _selectionCancel;
    if (!recovery) _beginCandidate(item, episode);
    _cancelDeadlines();
    // Waiting in the queue, or for what cannot be cancelled, a replaced
    // request finds the player preparing something else.
    void step({String? status, String? downloadId}) {
      if (request != _selectionRequest) return;
      _preparingStep(status: status, downloadId: downloadId);
    }

    try {
      await _queue(() async {
        try {
          step(
            status: _loadingStatus(candidate),
            downloadId: switch (candidate.target) {
              DownloadTarget(:final downloadId) => downloadId,
              OnlineTarget() || ReleaseTarget() => null,
            },
          );
          var session = await selection.load(
            candidate,
            item.id,
            episode.id,
            cancel: cancellation,
            onTask: (id) => step(downloadId: id),
          );
          step(status: '正在打开视频…');
          if (_closed || request != _selectionRequest) {
            downloads.releaseStreamsExcept(playback.session?.streamId);
            return;
          }
          if (recoveryPosition != null) {
            session = session.startingAt(
              recoveryPosition.inMilliseconds / 1000,
            );
          }
          _activeCandidate = candidate;
          await playback.open(session);
          if (playback.error != null) throw StateError(playback.error!);
          if (request == _selectionRequest) {
            _opened(candidate, item, session, request, picked: picked);
          }
        } catch (e) {
          if (request == _selectionRequest) _activeCandidate = candidate;
          rethrow;
        }
      }, isCurrent: () => request == _selectionRequest);
    } catch (error) {
      if (_closed || request != _selectionRequest) return;
      if (recovery) rethrow;
      await _recover(appLog.failed('播放「${candidate.title}」', error));
    }
  }

  /// Starts following a candidate of [item] as its [episode].
  void _beginCandidate(Subject item, Episode episode) {
    playback.cancelAutoplay();
    if (_candidateSubject?.id != item.id) {
      remembered = null;
      unawaited(_loadRemembered(item.id));
    }
    _candidateSubject = item;
    _candidateEpisode = episode;
    _onlineRefreshed = false;
    _longBufferCount = 0;
    _lastLongBuffer = null;
    _activeCandidate = null;
  }

  static String _loadingStatus(PlayCandidate candidate) =>
      switch (candidate.target) {
        OnlineTarget() => '正在解析播放地址…',
        DownloadTarget() => '正在打开缓存…',
        ReleaseTarget() when candidate.kind == PlayKind.pikpak =>
          '正在提交到 PikPak…',
        ReleaseTarget() => '正在添加 BT 任务…',
      };

  /// Follows up [candidate] opening as [session]: tells an automatic
  /// choice, remembers the source and watches an online stream for its
  /// first frame.
  void _opened(
    PlayCandidate candidate,
    Subject item,
    PlaybackSession session,
    int request, {
    required bool picked,
  }) {
    if (picked) {
      playback.notices.show(
        Notice('已自动选择 ${candidate.sourceLabel}', key: 'playback-source'),
      );
    }
    // A failed write loses only the remembered source; playback goes on.
    unawaited(
      selection
          .played(item.id, candidate)
          .then((_) => _loadRemembered(item.id))
          .catchError((Object e) {
            if (_closed) return;
            playback.notices.show(
              Notice(
                '没能记住这次选的资源',
                detail: appLog.failed('记住所选的资源', e),
                tone: NoticeTone.warning,
                key: 'playback-remember',
              ),
            );
          }),
    );
    final sessionId = session.id;
    _firstFrameDeadline?.cancel();
    if (candidate.kind == PlayKind.online) {
      _firstFrameDeadline = Timer(const Duration(seconds: 15), () {
        unawaited(_checkFirstFrame(sessionId, request));
      });
    }
  }

  Future<void> _checkFirstFrame(String sessionId, int request) async {
    bool current() =>
        !_closed &&
        request == _selectionRequest &&
        playback.session?.id == sessionId;
    if (!current()) return;
    final platform = playback.player.platform;
    if (platform is! NativePlayer) return;
    final fps = double.tryParse(await platform.getProperty('estimated-vf-fps'));
    if (!current() || (fps != null && fps.isFinite && fps > 0)) return;
    final seeking = await platform.getProperty('seeking') == 'yes';
    if (!current()) return;
    if (seeking ||
        (!playback.player.state.playing && !playback.player.state.buffering)) {
      _firstFrameDeadline = Timer(const Duration(seconds: 5), () {
        unawaited(_checkFirstFrame(sessionId, request));
      });
      return;
    }
    await _recover('15 秒内未产生视频画面');
  }

  /// Re-resolves a failed online address once, then stops with [reason].
  /// Another source is never picked on the user's behalf: it may be one they
  /// did not want.
  Future<void> _recover(String reason) async {
    final failed = _activeCandidate;
    final item = _candidateSubject;
    final episode = _candidateEpisode;
    if (_recovering ||
        failed == null ||
        item == null ||
        episode == null ||
        _closed) {
      return;
    }
    _recovering = true;
    final request = _selectionRequest;
    var failureReason = reason;
    _cancelDeadlines();
    try {
      selection.failed(failed);
      if (failed.kind == PlayKind.online && !_onlineRefreshed) {
        _onlineRefreshed = true;
        final reconnected = await _reconnect(failed, item, episode, request);
        if (reconnected == null) return;
        if (reconnected.failure case final failure?) failureReason = failure;
      }
      if (!_closed && request == _selectionRequest) {
        _fail(item, episode, failed, failureReason);
      }
    } on Object catch (e, stack) {
      final issue = appLog.failed('更换播放来源', e, stack);
      if (!_closed && request == _selectionRequest) shell.showError(issue);
    } finally {
      _recovering = false;
    }
  }

  /// Plays [failed] again from where it was; null when that settles the
  /// [request], which a video started meanwhile also does, else why it
  /// failed again when it says.
  Future<({String? failure})?> _reconnect(
    PlayCandidate failed,
    Subject item,
    Episode episode,
    int request,
  ) async {
    final saved = await library.progress(item.id, episode.id);
    // Another video started while the place was read; reconnecting
    // would queue over it.
    if (_closed || request != _selectionRequest) return null;
    final position =
        playback.session?.subjectId == item.id &&
            playback.session?.episodeId == episode.id
        ? playback.player.state.position
        : Duration(milliseconds: ((saved?.position ?? 0) * 1000).round());
    playback.showNotice('正在重新连接');
    try {
      await playCandidate(
        failed,
        item,
        episode,
        recoveryOf: request,
        recoveryPosition: position,
      );
      return playback.error == null ? null : (failure: null);
    } on Object catch (error) {
      return (failure: appLog.failed('重新连接「${failed.title}」', error));
    }
  }

  /// Stops on [candidate]'s failure: a preparing or empty player shows it
  /// with retry and source choice, an open video pauses under it.
  void _fail(
    Subject item,
    Episode episode,
    PlayCandidate candidate,
    String reason,
  ) {
    _retryPreparing = () =>
        prepare(item, episode, () => playCandidate(candidate, item, episode));
    if (preparing == null && playback.uri == null) {
      _preparingTicket++;
      _subject = item;
      preparing = PreparingPlayback.episode(item, episode);
    }
    if (preparing != null) {
      _failPreparing(_preparingTicket, reason);
      return;
    }
    unawaited(playback.pause());
    failure = PlaybackFailure(reason, episode);
    notifyListeners();
  }

  /// The episode broadcast after [currentId] once it has aired, specials
  /// included, passing over recaps and programmes when the settings say so.
  Episode? _nextAired(Subject item, int currentId) {
    final next = item.after(
      currentId,
      skipExtras: playback.settings.skipExtras,
    );
    final date = next?.aired;
    if (date != null && date.isAfter(DateTime.now())) return null;
    return next;
  }

  /// Starts caching the next episode once the current one has played for a
  /// while (two minutes, or 30% of a shorter one), so trying out sources
  /// does not start downloads.
  void _considerCacheNext() {
    final current = playback.session;
    final playing = _activeCandidate;
    final item = _candidateSubject;
    final episode = _candidateEpisode;
    if (_closed ||
        current == null ||
        _cacheNextSession == current.id ||
        current.standalone ||
        playback.opening ||
        playback.error != null ||
        playing == null ||
        item == null ||
        episode == null ||
        current.subjectId != item.id ||
        current.episodeId != episode.id ||
        !playback.settings.cacheNext) {
      return;
    }
    final position = playback.player.state.position.inMilliseconds / 1000;
    final duration = playback.player.state.duration.inMilliseconds / 1000;
    if (position < math.min(120, duration > 0 ? duration * .3 : 120)) return;
    _cacheNextSession = current.id;
    unawaited(_cacheNext(item, episode, playing));
  }

  /// Adds the next aired episode from the playing source's family (BT,
  /// PikPak or online): its release group or line when that has the
  /// episode, else the best match of the family. Nothing is added when the
  /// episode is cached, being cached, or has no such source.
  Future<void> _cacheNext(
    Subject item,
    Episode episode,
    PlayCandidate playing,
  ) async {
    _cacheNextCancel?.cancel();
    final cancel = _cacheNextCancel = RequestCancellation();
    try {
      final detail = item.episodes.isNotEmpty
          ? item
          : await tracking.subject(item.id, forPlayback: true);
      final next = _nextAired(detail, episode.id);
      if (next == null || _closed) return;
      if ((await library.playableEpisodes(item.id)).contains(next.id)) return;
      if (downloads
          .snapshot()
          .forSubject(item.id)
          .any(
            (task) =>
                task.episodeId == next.id &&
                task.status != DownloadStatus.failed,
          )) {
        return;
      }
      final wanted = playing.family;
      final picked = await selection.pick(
        detail,
        next,
        order: PlayOrder(
          onlineFirst: wanted == 'online',
          language: playback.settings.subtitleLanguage,
        ),
        family: wanted,
        cancel: cancel,
      );
      if (_closed || cancel.isCancelled) return;
      final chosen = picked.chosen;
      if (chosen == null || describeCandidate(chosen).batch) {
        playback.notices.show(
          Notice('没有找到${next.label}的同类资源，未自动缓存', key: 'cache-next'),
        );
        return;
      }
      if (!await _save(chosen, item, next, cancel)) return;
      if (!_closed) {
        playback.notices.show(
          Notice(
            '已开始缓存${next.label}',
            key: 'cache-next',
            actions: [NoticeAction('查看缓存', shell.openDownloads)],
          ),
        );
      }
    } on RequestCancelled {
      return;
    } on Object catch (e) {
      if (!_closed) {
        playback.notices.show(
          Notice(
            '自动缓存下一话失败',
            detail: appLog.failed('自动缓存下一话', e),
            tone: NoticeTone.failed,
            key: 'cache-next',
          ),
        );
      }
    }
  }

  /// Adds [source] to the cache as [episode] of [item]; false where it is
  /// nothing to add, such as what is cached already.
  Future<bool> _save(
    PlayCandidate source,
    Subject item,
    Episode episode,
    RequestCancellation cancel,
  ) async {
    switch (source.target) {
      case ReleaseTarget(candidate: final release):
        await selection.releases.enqueue(
          release,
          method: releaseMethod(source),
          episodeId: episode.id,
          cancel: cancel,
        );
      case OnlineTarget(:final ref?):
        await downloads.addOnline(
          ref,
          title: source.title,
          source: source.sourceLabel,
          subjectId: item.id,
          episodeId: episode.id,
          coverUrl: item.coverUrl,
        );
      case OnlineTarget() || DownloadTarget():
        return false;
    }
    return true;
  }

  /// The next aired episode ([_nextAired]) and how it would play: its
  /// cache, else the source a click on it would pick, opened in the
  /// preparing player.
  Future<AutoplayTarget?> _prepareAutoplay(
    PlaybackSession session,
    RequestCancellation lookup,
  ) async {
    // Stops when another selection starts or autoplay is cancelled.
    final cancellation = RequestCancellation();
    final stopSelection = _selectionCancel.listen(cancellation.cancel);
    final stopLookup = lookup.listen(cancellation.cancel);
    try {
      return await _autoplayTarget(session, cancellation);
    } finally {
      stopSelection();
      stopLookup();
    }
  }

  Future<AutoplayTarget?> _autoplayTarget(
    PlaybackSession session,
    RequestCancellation cancellation,
  ) async {
    final id = session.subjectId;
    final currentId = session.episodeId;
    if (id == null || currentId == null) return null;
    final item = _subject?.id == id
        ? _subject!
        : await tracking.subject(id, forPlayback: true);
    cancellation.throwIfCancelled();
    final next = _nextAired(item, currentId);
    if (next == null) return null;
    final chosen =
        await _cached(item, next, cancel: cancellation, strict: false) ??
        (await _pick(item, next, cancel: cancellation)).candidate;
    cancellation.throwIfCancelled();
    if (chosen == null) {
      return AutoplayTarget(
        episode: next,
        sourceLabel: '',
        unavailable: true,
        play: Future<void>.value,
      );
    }
    return AutoplayTarget(
      episode: next,
      sourceLabel: chosen.sourceLabel,
      play: () => prepare(item, next, () async {
        _preparingStep(source: chosen);
        await playCandidate(chosen, item, next);
      }),
    );
  }

  void _show(int ticket) {
    if (_closed || ticket != _playbackRequest) return;
    final sessionId = playback.session?.id;
    final subjectId = playback.session?.subjectId;
    shell.enterPlayer();
    _preparingTicket++;
    if (_subject?.id != subjectId) _subject = null;
    preparing = null;
    failure = null;
    notifyListeners();
    if (subjectId == null) return;
    unawaited(
      _perform('读取正在播放的番剧', () async {
        final detail = await tracking.subject(subjectId, forPlayback: true);
        if (!_closed && sessionId == playback.session?.id) {
          _subject = detail;
          notifyListeners();
        }
      }),
    );
  }

  /// Lets queued playback work finish, then closes the player.
  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    _closed = true;
    playback.removeListener(_markWatched);
    _cancelDeadlines();
    _selectionCancel.cancel();
    _cacheNextCancel?.cancel();
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    await _operations;
    await _marking;
    await playback.close();
  }
}

/// What a source search is waiting on, for the preparing player.
String _searchStatus(Iterable<SourceProgress> sources) {
  final waiting = [
    for (final source in sources)
      if (source.status == SearchStatus.loading) source.sourceName,
  ];
  final found = sources.fold(0, (sum, source) => sum + source.resultCount);
  if (waiting.isEmpty) return '正在挑选最合适的资源…';
  final names = waiting.length > 3
      ? '${waiting.take(3).join('、')}等 ${waiting.length} 个来源'
      : waiting.join('、');
  return found == 0 ? '正在从 $names 查找…' : '已找到 $found 个结果，还在等 $names…';
}
