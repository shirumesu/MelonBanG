import 'dart:async';
import 'dart:collection';
import 'dart:isolate';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../core/app_log.dart';
import '../../core/cancellation.dart';
import '../../domain/catalog.dart';
import '../../domain/danmaku.dart';
import '../../domain/sources.dart';
import '../acquisition/resource_metadata.dart';
import '../acquisition/title_matching.dart';
import 'danmaku_preferences.dart';
import 'danmaku_repository.dart';

enum DanmakuStatus { idle, loading, ready, unmatched, error }

class DanmakuSourceState {
  DanmakuSourceState(this.id, this.label, {required this.enabled});
  final String id;
  final String label;
  bool enabled;
  DanmakuStatus status = DanmakuStatus.idle;
  int count = 0;

  /// The loaded episode, where sent comments go.
  String? locator;

  /// The episode carried over from one picked for another episode.
  String? followed;

  /// Why an unmatched source loaded nothing.
  String? message;
  String? error;
  List<DanmakuCandidate> candidates = const [];
}

/// The current session's danmaku: per-source state and merged comments.
/// Each load holds a per-source ticket; a newer load or a new session
/// discards older results.
class DanmakuController extends ChangeNotifier {
  DanmakuController(this.repository, this.preferences)
    : _enabled = preferences.enabled {
    preferences.addListener(_preferencesChanged);
  }
  final DanmakuRepository repository;
  final DanmakuPreferences preferences;
  DanmakuTarget? _target;
  List<DanmakuSourceState> sources = [];

  /// Enabled sources' comments, merged by time, without copies one source
  /// took from another.
  List<DanmakuComment> comments = const [];

  /// How many copies merging dropped from [comments].
  int duplicates = 0;

  /// [comments] after preferences.
  List<DanmakuComment> visible = const [];

  /// How many comments the per-episode limit left out of [visible].
  int thinned = 0;
  final _comments = <String, List<DanmakuComment>>{};
  final _loads = <String, Object>{};
  final _sourceCancels = <String, RequestCancellation>{};
  RequestCancellation? _sessionCancel;
  Timer? _mergeTimer;

  /// The latest merge, and the latest [visible] worked out: a result that
  /// arrives after a newer one started is dropped.
  int _mergeTicket = 0;
  int _filterTicket = 0;

  /// Merges off the UI isolate not yet back.
  int _merging = 0;

  /// A filter is off the UI isolate, and the rules changed again since it
  /// left: one more runs when it is back, however often they changed.
  bool _filtering = false;
  bool _filterAgain = false;
  bool _enabled;
  bool _disposed = false;

  /// Changes whenever [visible] changes, except by a sent comment, which
  /// the player places itself on [sent] without laying out the rest again.
  int revision = 0;
  final _sent = StreamController<DanmakuComment>.broadcast();
  Stream<DanmakuComment> get sent => _sent.stream;

  /// The media length automatic matching last ran with in this session;
  /// null until it has.
  double? _duration;

  void _cancelPending() {
    _mergeTimer?.cancel();
    _mergeTimer = null;
    _mergeTicket++;
    _filterTicket++;
    _sessionCancel?.cancel();
    _sessionCancel = null;
    for (final cancel in _sourceCancels.values) {
      cancel.cancel();
    }
    _sourceCancels.clear();
  }

  /// Drops all comments and cancels in-flight matching/loading when playback
  /// unloads.
  void clear() {
    _cancelPending();
    _target = null;
    _duration = null;
    _comments.clear();
    _loads.clear();
    sources = [];
    comments = const [];
    duplicates = 0;
    visible = const [];
    thinned = 0;
    revision++;
    notifyListeners();
  }

  /// Starts a session with each provider's saved default enable state.
  void begin(DanmakuTarget target) {
    _cancelPending();
    _sessionCancel = RequestCancellation();
    _target = target;
    _duration = null;
    _comments.clear();
    _loads.clear();
    sources = [
      for (final provider in repository.matchers)
        DanmakuSourceState(
          provider.id,
          provider.label,
          enabled: preferences.sourceEnabled(provider.id),
        ),
    ];
    comments = const [];
    duplicates = 0;
    visible = const [];
    thinned = 0;
    _shownBy = preferences.shownBy;
    revision++;
    notifyListeners();
  }

  /// Loads every enabled automatic source: a saved manual match, then the
  /// stream's own locator, then the episode following one picked for another
  /// episode of the subject, then the provider's own matching. A match the
  /// viewer picked for this media goes first, as a Bilibili video's own
  /// comments are only its default. [only] limits it to one source.
  Future<void> autoMatch(
    double duration, {
    DanmakuTarget? target,
    String? only,
  }) async {
    final current = _target;
    if (current == null || (target != null && !identical(target, current))) {
      return;
    }
    _duration = duration;
    Future<DanmakuEpisode>? episode;
    final query = DanmakuQuery(
      episode: () => episode ??= repository.episode(current),
      episodeId: current.episodeId,
      file: current.path == null
          ? null
          : DanmakuFile(
              path: current.path!,
              duration: duration,
              size: current.fileSize,
              filenameOnly: current.remote,
            ),
    );
    final selected = [
      for (final source in sources)
        if (source.enabled && (only == null || source.id == only)) source,
    ];
    if (selected.isEmpty) return;
    final jobs = <(DanmakuSourceState, Object, RequestCancellation)>[];
    for (final source in selected) {
      final (ticket, cancel) = _prepareLoad(source);
      jobs.add((source, ticket, cancel));
    }
    _scheduleMerge(immediate: true);
    await Future.wait([
      for (final (source, ticket, cancel) in jobs)
        _runLoad(
          source,
          current,
          ticket,
          cancel,
          () => _autoLoad(source.id, current, query, cancel),
        ),
    ]);
  }

  Future<_Loaded> _autoLoad(
    String sourceId,
    DanmakuTarget current,
    DanmakuQuery query,
    RequestCancellation cancel,
  ) async {
    cancel.throwIfCancelled();
    final provider = repository.matcher(sourceId);
    if (provider.unconfigured case final reason?) {
      throw DanmakuUnmatched(reason);
    }
    Future<_Loaded> load(String locator, {String? followed}) async =>
        (locator, await provider.load(locator, cancel: cancel), followed);
    final saved = current.matchKey == null
        ? null
        : await repository.savedLocator(current.matchKey!, sourceId);
    cancel.throwIfCancelled();
    if (saved != null) return await load(saved);
    if (current.embedded case (final id, final locator) when id == sourceId) {
      return await load(locator);
    }
    // A stream opened on its own names neither an episode nor a
    // file to match by.
    if (current.subjectId == null && current.path == null) {
      throw const DanmakuUnmatched('这个视频没有对应的剧集，可以在这里手动匹配');
    }
    final (:loaded, :missed) = await _follow(
      provider,
      sourceId,
      current,
      query,
      load,
      cancel,
    );
    if (loaded != null) return loaded;
    final match = await provider.match(query, cancel: cancel);
    cancel.throwIfCancelled();
    if (match.locator case final locator?) return await load(locator);
    throw _NoMatch(
      missed != null && match.candidates.isEmpty
          ? DanmakuMatch.none(missed)
          : match,
    );
  }

  /// The episode following one picked for another episode of the subject:
  /// loaded, or why that video holds no such episode.
  Future<_Followed> _follow(
    DanmakuMatcher provider,
    String sourceId,
    DanmakuTarget current,
    DanmakuQuery query,
    Future<_Loaded> Function(String locator, {String? followed}) load,
    RequestCancellation cancel,
  ) async {
    if ((provider, current.subjectId) case (
      final DanmakuFollower follower,
      final subjectId?,
    )) {
      if (await repository.followed(subjectId, sourceId)
          case (final locator, final from)?) {
        cancel.throwIfCancelled();
        final ep = await query.episode();
        if (!ep.special) {
          return await _followTo(
            follower,
            locator,
            from,
            ep.number,
            load,
            cancel,
          );
        }
      }
    }
    return (loaded: null, missed: null);
  }

  Future<_Followed> _followTo(
    DanmakuFollower follower,
    String locator,
    double from,
    double to,
    Future<_Loaded> Function(String locator, {String? followed}) load,
    RequestCancellation cancel,
  ) async {
    if (to == from) return (loaded: await load(locator), missed: null);
    DanmakuCandidate? row;
    try {
      row = await follower.follow(locator, from, to, cancel: cancel);
    } on RequestCancelled {
      rethrow;
    } on Object catch (error) {
      // The video picked before may be gone; matching on its
      // own can still find this episode.
      appLog.ignored('沿用上一话选的弹幕', error);
    }
    if (row != null) {
      return (
        loaded: await load(row.locator!, followed: row.title),
        missed: null,
      );
    }
    final fromLabel = from % 1 == 0 ? from.toInt() : from;
    final toLabel = to % 1 == 0 ? to.toInt() : to;
    return (
      loaded: null,
      missed: '之前为第 $fromLabel 集选的视频里没有找到唯一的第 $toLabel 集，请手动匹配',
    );
  }

  /// Loads a chosen locator and remembers it for this media and, by episode
  /// number, for the subject's other episodes to follow.
  Future<void> load(String provider, String locator) => _load(
    provider,
    (cancel) async => (
      locator,
      await repository.matcher(provider).load(locator, cancel: cancel),
      null,
    ),
    save: true,
  );

  bool searchable(String provider) =>
      repository.matcher(provider) is DanmakuSearch;

  /// Search rows for [title]; rows standing for a resource search entry
  /// keep only those resource search would offer for the playing subject.
  Future<List<DanmakuCandidate>> search(String provider, String title) async {
    final target = _target;
    final rows = await (repository.matcher(provider) as DanmakuSearch).search(
      title,
    );
    final subjectId = target?.subjectId;
    if (subjectId == null || rows.every((row) => row.site == null)) {
      return rows;
    }
    final subject = await repository.catalog.subject(subjectId);
    final episode = subject.episodes
        .where((episode) => episode.id == target!.episodeId)
        .firstOrNull;
    final kept = _offeredRows(
      rows,
      subject,
      episode,
      names: {title, ...resourceNames(subject)},
    );
    return [
      ...kept.where((row) => !(row.site?.choosePart ?? false)),
      ..._rankedUploads(kept, subject, episode),
    ];
  }

  (Object, RequestCancellation) _prepareLoad(DanmakuSourceState source) {
    _sourceCancels.remove(source.id)?.cancel();
    final cancel = RequestCancellation();
    final sessionCancel = _sessionCancel;
    if (sessionCancel != null) {
      // Leaves the session once this load is replaced or cancelled.
      cancel.listen(sessionCancel.listen(cancel.cancel));
    }
    _sourceCancels[source.id] = cancel;
    final ticket = Object();
    _loads[source.id] = ticket;
    _comments.remove(source.id);
    source
      ..status = DanmakuStatus.loading
      ..count = 0
      ..locator = null
      ..followed = null
      ..error = null
      ..message = null
      ..candidates = const [];
    return (ticket, cancel);
  }

  Future<void> _load(
    String provider,
    Future<_Loaded> Function(RequestCancellation cancel) fetch, {
    bool save = false,
  }) async {
    final target = _target;
    if (target == null) return;
    final source = sources.firstWhere((source) => source.id == provider);
    final (ticket, cancel) = _prepareLoad(source);
    _scheduleMerge(immediate: true);
    await _runLoad(
      source,
      target,
      ticket,
      cancel,
      () => fetch(cancel),
      save: save,
    );
  }

  Future<void> _runLoad(
    DanmakuSourceState source,
    DanmakuTarget target,
    Object ticket,
    RequestCancellation cancel,
    Future<_Loaded> Function() fetch, {
    bool save = false,
  }) async {
    final provider = source.id;
    bool current() =>
        !_disposed &&
        identical(_target, target) &&
        identical(_loads[provider], ticket);
    try {
      final (locator, loadedComments, followed) = await fetch();
      if (!current()) return;
      if (save) {
        if (target.matchKey != null) {
          await repository.saveLocator(target.matchKey!, provider, locator);
        }
        await _saveFollowed(target, provider, locator);
        if (!current()) return;
      }
      _comments[provider] = loadedComments;
      source
        ..status = DanmakuStatus.ready
        ..count = loadedComments.length
        ..locator = locator
        ..followed = followed;
      if (repository.matcher(provider) case final DanmakuSender sender) {
        unawaited(_refreshQuota(sender));
      }
    } on RequestCancelled {
      return;
    } on _NoMatch catch (e) {
      if (!current()) return;
      source
        ..status = DanmakuStatus.unmatched
        ..message = e.match.message
        ..candidates = e.match.candidates;
    } on DanmakuUnmatched catch (e) {
      if (!current()) return;
      source
        ..status = DanmakuStatus.unmatched
        ..message = e.message;
    } on Object catch (e) {
      if (!current()) return;
      source
        ..status = DanmakuStatus.error
        ..error = appLog.failed('读取${source.label}弹幕', e);
    } finally {
      if (identical(_sourceCancels[provider], cancel)) {
        _sourceCancels.remove(provider);
      }
    }
    if (!current()) return;
    final stillLoading = sources.any(
      (s) => s.enabled && s.status == DanmakuStatus.loading,
    );
    _scheduleMerge(immediate: !stillLoading || comments.isEmpty);
  }

  Future<void> _saveFollowed(
    DanmakuTarget target,
    String provider,
    String locator,
  ) async {
    final subjectId = target.subjectId;
    if (subjectId == null) return;
    if (repository.matcher(provider) case DanmakuFollower()) {
      final DanmakuEpisode episode;
      try {
        episode = await repository.episode(target);
      } on DanmakuUnmatched {
        return; // No episode number for others to follow from.
      }
      await repository.saveFollowed(
        subjectId,
        provider,
        locator,
        episode.number,
      );
    }
  }

  /// Whether any source takes comments.
  bool get sendable =>
      repository.matchers.whereType<DanmakuSender>().isNotEmpty;

  /// What the viewer may still send, once known.
  DanmakuQuota? quota;

  /// The next comment may go from then on.
  DateTime? sendAfter;

  /// The source comments are sent to: an enabled source, loaded for this
  /// episode, whose provider takes them now.
  DanmakuSourceState? get sendSource => sources
      .where(
        (source) =>
            source.enabled &&
            source.locator != null &&
            source.status == DanmakuStatus.ready &&
            switch (repository.matcher(source.id)) {
              DanmakuSender(:final unavailable) => unavailable == null,
              _ => false,
            },
      )
      .firstOrNull;

  /// Why nothing can be sent now; null when [sendSource] can take a
  /// comment. Waiting between comments does not block.
  String? get sendBlocked {
    if (_target == null) return '播放视频后发送弹幕';
    final senders = [
      for (final source in sources)
        if (repository.matcher(source.id) case final DanmakuSender provider)
          (source, provider),
    ];
    if (senders.isEmpty) return '暂不能发送弹幕';
    final (sender, provider) = senders.first;
    if (provider.unavailable case final reason?) {
      return reason;
    }
    if (quota case DanmakuQuota(:final limit, remaining: <= 0)) {
      return '为防滥用，每天最多发送 $limit 条弹幕';
    }
    if (sendSource != null) return null;
    if (!sender.enabled) return '${sender.label} 弹幕已关闭';
    if (sender.status == DanmakuStatus.loading) {
      return '正在加载${sender.label} 弹幕…';
    }
    return sender.status == DanmakuStatus.error
        ? '${sender.label} 弹幕加载失败'
        : '本集没有关联 Bangumi 章节，无法发送';
  }

  Future<void> _refreshQuota(DanmakuSender sender) async {
    if (sender.unavailable != null) return;
    try {
      _applyQuota(await sender.quota());
      notifyListeners();
    } on Object catch (error) {
      // Sending reports the limit itself.
      appLog.ignored('读取弹幕发送额度', error);
    }
  }

  void _applyQuota(DanmakuQuota value) {
    quota = value;
    sendAfter = DateTime.now().add(value.wait);
  }

  /// Sends [text] at [time] in the saved look and shows it at once, framed
  /// as the viewer's own.
  Future<void> send(double time, String text) async {
    // Not blocked means there is a target and a source to send to.
    if (sendBlocked case final blocked?) throw StateError(blocked);
    final target = _target!;
    final source = sendSource!;
    final comment = DanmakuComment(
      time,
      text.trim(),
      source: source.id,
      mode: preferences.sendStyle.value.mode,
      color: preferences.sendStyle.value.color,
      own: true,
    );
    final sender = repository.matcher(source.id) as DanmakuSender;
    try {
      _applyQuota(await sender.send(source.locator!, comment));
    } on DanmakuSendRejected catch (e, stackTrace) {
      if (e.quota case final value?) _applyQuota(value);
      notifyListeners();
      Error.throwWithStackTrace(StateError(e.message), stackTrace);
    }
    if (!identical(_target, target)) {
      notifyListeners();
      return;
    }
    _comments[source.id] = _insertSorted(_comments[source.id], comment);
    source.count++;
    if (source.enabled) {
      comments = _insertSorted(comments, comment);
      if (!preferences.visibilityConfig().modeHidden(comment)) {
        visible = _insertSorted(visible, comment);
      }
    }
    // Work still off the UI isolate started without this comment.
    if (_merging > 0) unawaited(_runMerge());
    if (_filtering) _filterAgain = true;
    _sent.add(comment);
    notifyListeners();
  }

  static List<DanmakuComment> _insertSorted(
    List<DanmakuComment>? existing,
    DanmakuComment comment,
  ) {
    final list = [...?existing];
    var low = 0;
    var high = list.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      if (list[mid].time <= comment.time) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return list..insert(low, comment);
  }

  /// Whether new sessions load [provider]; the current session follows
  /// ([_preferencesChanged]).
  void setDefault(String provider, bool enabled) =>
      preferences.setProvider(provider, enabled);

  /// Reads what the viewer may still send, for the data sources page.
  Future<void> refreshQuota() async {
    for (final provider in repository.matchers) {
      if (provider case final DanmakuSender sender) {
        await _refreshQuota(sender);
      }
    }
  }

  /// Coalesces multiple providers completing near the same time before
  /// running the full merge & filter off the UI isolate.
  void _scheduleMerge({required bool immediate}) {
    _mergeTimer?.cancel();
    if (immediate) {
      _mergeTimer = null;
      unawaited(_runMerge());
      return;
    }
    // Notify source status badges without re-running the merge yet.
    notifyListeners();
    _mergeTimer = Timer(const Duration(milliseconds: 140), () {
      _mergeTimer = null;
      if (!_disposed) unawaited(_runMerge());
    });
  }

  Future<void> _runMerge() async {
    final ticket = ++_mergeTicket;
    final lists = [
      for (final source in sources)
        if (source.enabled)
          if (_comments[source.id] case final list? when list.isNotEmpty) list,
    ];
    final config = preferences.visibilityConfig();
    final shownBy = preferences.shownBy;
    final total = lists.fold<int>(0, (sum, list) => sum + list.length);
    final _MergedResult result;
    if (total == 0) {
      result = (
        comments: const <DanmakuComment>[],
        duplicates: 0,
        visible: const <DanmakuComment>[],
        thinned: 0,
      );
    } else if (total < _offIsolateFrom) {
      result = _mergeAndFilter(lists, config);
    } else {
      _merging++;
      try {
        result = await Isolate.run(() => _mergeAndFilter(lists, config));
      } finally {
        _merging--;
      }
    }
    if (_disposed || ticket != _mergeTicket) return;
    // A filter still out works on the comments this replaces.
    _filterTicket++;
    _shownBy = shownBy;
    comments = result.comments;
    duplicates = result.duplicates;
    visible = result.visible;
    thinned = result.thinned;
    revision++;
    notifyListeners();
    // The rules changed while this merge was out.
    if (preferences.shownBy != shownBy) unawaited(_runRefresh());
  }

  /// From this many comments merging and filtering run off the UI isolate:
  /// copying 50 000 there takes about 6 ms of the UI isolate, doing the work
  /// here 20 to 50 ms.
  static const _offIsolateFrom = 400;

  /// Uploads with fewer comments are left out of the search rows.
  static const minUploadComments = 200;

  /// How far a synced copy lands from its original: none from Bahamut's
  /// tenths, and up to half a hundredth where 弹弹play rounds Bilibili's
  /// milliseconds to hundredths; a little more absorbs floating point.
  /// Wider takes in viewers repeating a comment a moment later.
  static const copyWindow = .006;

  /// What [visible] depends on, when it last ran; size, opacity and the
  /// other looks only lay the shown comments out again.
  Object? _shownBy;

  void _preferencesChanged() {
    // A source switched here or on another device switches in the current
    // session too, matching one switched on that it has not tried yet.
    var switched = false;
    for (final source in sources) {
      final enabled = preferences.sourceEnabled(source.id);
      if (source.enabled == enabled) continue;
      source.enabled = enabled;
      switched = true;
      if (enabled && source.status == DanmakuStatus.idle) {
        if (_duration case final duration?) {
          unawaited(autoMatch(duration, only: source.id));
        }
      }
    }
    final enabledChanged = preferences.enabled != _enabled;
    _enabled = preferences.enabled;
    if (switched) {
      _scheduleMerge(immediate: true);
    } else if (preferences.shownBy != _shownBy) {
      unawaited(_runRefresh());
    } else if (enabledChanged) {
      // Master on/off toggle needs no re-merge or re-filter; just notify
      // listeners such as the player toolbar button.
      notifyListeners();
    }
  }

  Future<void> _runRefresh() async {
    if (_filtering) {
      _filterAgain = true;
      return;
    }
    _filtering = true;
    try {
      while (true) {
        _filterAgain = false;
        final ticket = ++_filterTicket;
        final currentComments = comments;
        final config = preferences.visibilityConfig();
        final shownBy = preferences.shownBy;
        final result = currentComments.length < _offIsolateFrom
            ? filterVisibleDanmaku(currentComments, config)
            : await Isolate.run(
                () => filterVisibleDanmaku(currentComments, config),
              );
        if (_disposed) return;
        if (_filterAgain) continue;
        if (ticket != _filterTicket) return;
        _shownBy = shownBy;
        visible = result.shown;
        thinned = result.thinned;
        revision++;
        notifyListeners();
        return;
      }
    } finally {
      _filtering = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelPending();
    preferences.removeListener(_preferencesChanged);
    unawaited(_sent.close());
    super.dispose();
  }
}

typedef _MergedResult = ({
  List<DanmakuComment> comments,
  int duplicates,
  List<DanmakuComment> visible,
  int thinned,
});

/// Linear multiway merge of the enabled sources' sorted lists, then
/// [filterVisibleDanmaku]. A comment matching one from another source
/// within [DanmakuController.copyWindow] seconds, in either Chinese script,
/// is a synced copy and dropped, the kept one shown in simplified spelling;
/// viewers repeating it a moment apart stay.
_MergedResult _mergeAndFilter(
  List<List<DanmakuComment>> lists,
  DanmakuVisibilityConfig config,
) {
  final positions = List<int>.filled(lists.length, 0);
  final merged = <DanmakuComment>[];
  // Simplified text → indices in merged of kept comments with it in the
  // last copyWindow seconds.
  final recent = <String, List<int>>{};
  final window = Queue<(double time, String key, int index)>();
  var dropped = 0;
  while (true) {
    final earliest = _earliestList(lists, positions);
    if (earliest == -1) break;
    final item = lists[earliest][positions[earliest]++];
    if (item.own) {
      merged.add(item);
      continue;
    }
    _evictExpiredCopies(window, recent, item.time);
    final key = item.simplified;
    final kept = recent[key];
    final copy = kept == null
        ? null
        : _firstOtherSource(kept, merged, item.source);
    if (copy != null) {
      dropped++;
      final original = merged[copy];
      if (original.traditional && !item.traditional) {
        merged[copy] = DanmakuComment(
          original.time,
          key,
          source: original.source,
          mode: original.mode,
          color: original.color,
        );
      }
      continue;
    }
    final index = merged.length;
    (recent[key] ??= []).add(index);
    window.addLast((item.time, key, index));
    merged.add(item);
  }
  final filtered = filterVisibleDanmaku(merged, config);
  return (
    comments: merged,
    duplicates: dropped,
    visible: filtered.shown,
    thinned: filtered.thinned,
  );
}

int _earliestList(List<List<DanmakuComment>> lists, List<int> positions) {
  var earliest = -1;
  for (var i = 0; i < lists.length; i++) {
    if (positions[i] >= lists[i].length) continue;
    if (earliest == -1 ||
        lists[i][positions[i]].time <
            lists[earliest][positions[earliest]].time) {
      earliest = i;
    }
  }
  return earliest;
}

void _evictExpiredCopies(
  Queue<(double, String, int)> window,
  Map<String, List<int>> recent,
  double now,
) {
  while (window.isNotEmpty &&
      now - window.first.$1 > DanmakuController.copyWindow) {
    final (_, key, index) = window.removeFirst();
    final bucket = recent[key];
    if (bucket != null) {
      bucket.remove(index);
      if (bucket.isEmpty) recent.remove(key);
    }
  }
}

int? _firstOtherSource(
  List<int> indices,
  List<DanmakuComment> merged,
  String source,
) {
  for (final index in indices) {
    if (merged[index].source != source) return index;
  }
  return null;
}

/// A load's locator, comments and, when carried over, the episode's title.
typedef _Loaded = (String, List<DanmakuComment>, String?);
typedef _Followed = ({_Loaded? loaded, String? missed});

class _NoMatch implements Exception {
  const _NoMatch(this.match);
  final DanmakuMatch match;
}

// Uploads with few comments (under 200 is a few a minute), or naming
// only other episodes (第7话 while the second plays), add little to
// this one; an upload looked up by its own identifier stays.
List<DanmakuCandidate> _offeredRows(
  List<DanmakuCandidate> rows,
  Subject subject,
  Episode? episode, {
  required Set<String> names,
}) {
  bool idle(SourceSubject site) =>
      site.choosePart &&
      !site.direct &&
      ((site.danmakuCount ?? DanmakuController.minUploadComments) <
              DanmakuController.minUploadComments ||
          (episode != null && uploadNamesEpisode(site.title, episode) == 2));
  return [
    for (final row in rows)
      if (row.site == null ||
          (siteMatches(subject, episode, row.site!, names) && !idle(row.site!)))
        row,
  ];
}

// Uploads follow the other rows: first those whose titles name this
// episode, then by comments per episode they span, so a full-season
// compilation is not ranked by its whole count.
List<DanmakuCandidate> _rankedUploads(
  List<DanmakuCandidate> kept,
  Subject subject,
  Episode? episode,
) {
  final length = episodeLength(subject, episode);
  double perEpisode(SourceSubject site) {
    final count = site.danmakuCount ?? 0;
    final duration = site.durationSeconds;
    final episodes = length == null || duration == null || duration <= 0
        ? 1
        : max(1, (duration / length).round());
    return count / episodes;
  }

  return kept.where((row) => row.site?.choosePart ?? false).toList()
    ..sort((a, b) {
      if (episode != null) {
        final named =
            uploadNamesEpisode(a.title, episode) -
            uploadNamesEpisode(b.title, episode);
        if (named != 0) return named;
      }
      return perEpisode(b.site!).compareTo(perEpisode(a.site!));
    });
}
