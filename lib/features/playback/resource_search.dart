import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import '../../core/network.dart';
import '../../domain/catalog.dart';
import '../../domain/play_candidate.dart';
import '../../domain/sources.dart';
import '../../domain/transfer.dart';
import '../acquisition/resource_metadata.dart';
import '../acquisition/source_registry.dart';
import '../downloads/download_repository.dart';
import 'play_ranking.dart';
import 'play_selection.dart';
import 'playback.dart';

/// One resource search as shown: its context, request terms and results.
class ResourceSearchState {
  const ResourceSearchState({
    this.subject,
    this.episode,
    this.searched,
    this.terms,
    this.candidates = const [],
    this.sources = const [],
    this.remembered,
  });
  final Subject? subject;

  /// The chapter playback and downloads associate with; null searches the
  /// whole subject.
  final Episode? episode;

  /// The episode the terms name ([keywordEpisode]); null searches the whole
  /// subject.
  final Episode? searched;

  /// Terms of the latest search; null before the first one.
  final ResourceTerms? terms;
  final List<PlayCandidate> candidates;
  final List<SourceProgress> sources;

  /// Progress of the sites searched, without PikPak, which only looks up the
  /// torrents they list.
  List<SourceProgress> get sites =>
      sources.where((e) => e.sourceId != 'pikpak').toList();

  /// Whether nothing was found because no site answered.
  bool get failed =>
      candidates.isEmpty &&
      sites.isNotEmpty &&
      sites.every((site) => site.status == SearchStatus.error);

  /// PikPak's lookups of the torrents found, while it takes part.
  SourceProgress? get cloud =>
      sources.where((e) => e.sourceId == 'pikpak').firstOrNull;

  /// The source the subject was last played from, which ranks first.
  final RememberedSource? remembered;

  ResourceSearchState withCandidates(List<PlayCandidate> value) =>
      ResourceSearchState(
        subject: subject,
        episode: episode,
        searched: searched,
        terms: terms,
        candidates: value,
        sources: sources,
        remembered: remembered,
      );
}

/// Searches online sources, torrent indexes and PikPak's index together for
/// a subject or one of its chapters. Starting a new search or [cancel]
/// cancels the running one.
class ResourceSearchController extends ChangeNotifier {
  ResourceSearchController(this.selection, this.playback) {
    playback.settings.addListener(_rerank);
  }
  final PlaySelectionRepository selection;
  final Playback playback;

  /// Ranks what the current search found; run again when preferences such
  /// as the preferred groups change.
  List<PlayCandidate> Function()? _rank;

  DownloadRepository get downloads => selection.downloads;

  ResourceSearchState state = const ResourceSearchState();
  bool busy = false;

  /// Whether the running search has gone on past [patience]. Most sites
  /// answer within 3 seconds (measured 2026-11-07: 9 of 10 by 2.8 s); one
  /// still loading after that is shown as slow, its results joining when
  /// they arrive, instead of holding the whole page in a loading state.
  bool slow = false;
  static const patience = Duration(seconds: 5);
  Timer? _patience;
  int _ticket = 0;
  RequestCancellation _cancel = RequestCancellation();

  SourceRegistry get sources => selection.registry;

  /// Shows [subject] with no results yet.
  void open(Subject? subject, {Episode? episode}) {
    cancel();
    _rank = null;
    state = ResourceSearchState(subject: subject, episode: episode);
    notifyListeners();
  }

  void restore(ResourceSearchState value) {
    cancel();
    _rank = null;
    state = value;
    notifyListeners();
  }

  void cancel() {
    _cancel.cancel();
    _ticket++;
    busy = false;
    _patience?.cancel();
    slow = false;
  }

  void _rerank() {
    if (_rank case final rank?) {
      state = state.withCandidates(rank());
      notifyListeners();
    }
  }

  Future<void> search(ResourceTerms terms) async {
    var subject = state.subject;
    if (subject == null || terms.searchNames.isEmpty) return;
    _cancel.cancel();
    final cancellation = _cancel = RequestCancellation();
    final ticket = ++_ticket;
    final episode = state.episode;
    var searched = keywordEpisode(subject, terms.episodeKeyword, episode);
    var candidates = const <PlayCandidate>[];
    // Ranked only when shown: PikPak reports its lookups one at a time.
    _rank = null;
    var stale = false;
    RememberedSource? remembered;
    final progress = <String, SourceProgress>{};
    final updates = _PacedUpdates(current: () => ticket == _ticket, () {
      if (stale) {
        candidates = _rank!();
        stale = false;
      }
      state = ResourceSearchState(
        subject: subject,
        episode: episode,
        searched: searched,
        terms: terms,
        candidates: candidates,
        sources: progress.values.toList(),
        remembered: remembered,
      );
      notifyListeners();
    });
    _beginBusy();
    updates.now();
    final settings = playback.settings;
    try {
      // Opened from a detail page whose episodes had yet to arrive; releases
      // and site entries are matched to them.
      if (subject.pending?.contains('episodes') ?? !subject.detailed) {
        final detail = await selection.library.catalog.subject(
          subject.id,
          forPlayback: true,
        );
        if (ticket != _ticket) return;
        subject = detail.copyWith(collection: subject.collection);
        searched = keywordEpisode(subject, terms.episodeKeyword, episode);
        updates.now();
      }
      remembered = await selection.remembered(subject.id);
      candidates = await selection.candidates(
        subject,
        searched,
        search: CandidateSearch(
          terms: terms,
          includeDownloads: false,
          order: PlayOrder(
            onlineFirst: settings.onlineFirst(subject),
            language: settings.subtitleLanguage,
          ),
          useContinuity: playback.session?.subjectId == subject.id,
        ),
        cancel: cancellation,
        onUpdate: (rank) {
          _rank = rank;
          stale = true;
          updates.soon();
        },
        onProgress: (value) {
          progress[value.sourceId] = value;
          updates.soon();
        },
      );
      stale = false;
      updates.now();
      unawaited(settings.recordGroups(_btGroups(candidates)));
    } on RequestCancelled {
      // A newer search or leaving the page replaced this one.
    } finally {
      if (updates.pending) updates.now();
      if (ticket == _ticket) {
        busy = false;
        _patience?.cancel();
        notifyListeners();
      }
    }
  }

  void _beginBusy() {
    busy = true;
    slow = false;
    _patience?.cancel();
    _patience = Timer(patience, () {
      slow = true;
      notifyListeners();
    });
  }

  static List<String> _btGroups(List<PlayCandidate> candidates) => [
    for (final candidate in candidates)
      if (candidate.kind == PlayKind.bt) ...describeCandidate(candidate).groups,
  ];

  /// Entries of an upload or site subject that must be chosen before playing.
  Future<List<SourceEpisode>> entries(PlayCandidate candidate) {
    final target = candidate.target as OnlineTarget;
    return sources.episodes(candidate.provider, target.chooseFrom!);
  }

  /// Adds a torrent as [episode], by default the searched one.
  Future<DownloadTask> enqueue(
    ReleaseCandidate candidate, {
    required CacheMethod method,
    Episode? episode,
  }) {
    return selection.releases.enqueue(
      candidate,
      method: method,
      episodeId: episode?.id,
    );
  }

  /// Saves an online entry as [episode] of [subject], by default the searched
  /// one.
  Future<DownloadTask> saveOnline(
    PlayCandidate candidate,
    Subject subject, {
    Episode? episode,
  }) => downloads.addOnline(
    (candidate.target as OnlineTarget).ref!,
    title: candidate.title,
    source: candidate.sourceLabel,
    subjectId: subject.id,
    episodeId: (episode ?? state.searched)?.id,
    coverUrl: subject.coverUrl,
  );

  @override
  void dispose() {
    cancel();
    playback.settings.removeListener(_rerank);
    super.dispose();
  }
}

/// Shows a search's results as they arrive in bursts (a page of torrents, a
/// PikPak lookup per torrent). Ranking and laying them out runs on the
/// thread that handles input and moves the window, so each update waits
/// three times as long as the last one took, leaving most of that thread
/// free.
class _PacedUpdates {
  _PacedUpdates(this._update, {required this.current});
  final void Function() _update;

  /// Whether the search is still the one shown.
  final bool Function() current;
  Timer? _pending;
  Duration _interval = const Duration(milliseconds: 120);

  bool get pending => _pending != null;

  void now() {
    _pending?.cancel();
    _pending = null;
    if (!current()) return;
    final took = Stopwatch()..start();
    unawaited(
      SchedulerBinding.instance.endOfFrame.then((_) {
        final wait = took.elapsed * 3;
        _interval = wait > const Duration(milliseconds: 120)
            ? wait
            : const Duration(milliseconds: 120);
      }),
    );
    _update();
  }

  void soon() => _pending ??= Timer(_interval, now);
}
