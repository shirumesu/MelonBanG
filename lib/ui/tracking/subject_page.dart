import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/error_message.dart';
import '../../core/notices.dart';
import '../../domain/catalog.dart';
import '../../domain/collection_edit.dart';
import '../../domain/community.dart';
import '../../domain/episode_release.dart';
import '../../features/playback/next_episode.dart';
import '../../features/playback/playback_library.dart';
import '../../features/playback/resume_controller.dart';
import '../../features/tracking/subject_controller.dart';
import '../../features/tracking/tracking_controller.dart';
import '../core/action_feedback.dart';
import '../core/collection_labels.dart';
import '../core/external_link.dart';
import '../core/motion.dart';
import '../core/page_widgets.dart';
import '../core/progress_line.dart';
import '../core/rolling_text.dart';
import '../core/selection_controls.dart';
import '../core/skin.dart';
import '../core/subject_cover.dart';
import '../core/subject_posters.dart';
import '../core/theme.dart';
import '../discovery/release_labels.dart';
import 'collection_controls.dart';
import 'collection_editor.dart';
import 'episode_grid.dart';
import 'sign_in_button.dart';
import 'subject_community.dart';
import 'subject_people.dart';
import 'subject_relations.dart';
import 'subject_stats_card.dart';

class SubjectPage extends StatelessWidget {
  const SubjectPage({
    super.key,
    required this.subjects,
    required this.personal,
    required this.resume,
    required this.airings,
    required this.community,
    required this.catalog,
    required this.onFindResources,
    required this.onPlayEpisode,
    required this.onOpenEpisode,
    required this.onOpenSubject,
    required this.onSearch,
    required this.onError,
    required this.coverTint,
    this.subscribeButton,
  });
  final SubjectController subjects;
  final TrackingController personal;
  final ResumeController resume;

  /// The subject's broadcasts in the coming week's schedule.
  final List<DateTime> airings;
  final SubjectCommunitySource community;

  /// Reads the pages of the subject's characters and staff.
  final Catalog catalog;
  final ValueChanged<Episode?> onFindResources;
  final ValueChanged<Episode> onPlayEpisode;

  /// An episode cell clicked: plays its cache, or lets the user pick a source.
  final ValueChanged<Episode> onOpenEpisode;
  final ValueChanged<Subject> onOpenSubject;

  /// A tag, the air quarter or the kind clicked: searches the catalogue.
  final ValueChanged<SubjectQuery> onSearch;
  final ValueChanged<Object> onError;

  /// The theme colour is the cover's; the main panel's top takes a wash of it.
  final bool coverTint;

  /// The button subscribing to a show, or showing its subscription.
  final Widget Function(Subject subject)? subscribeButton;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([subjects, personal, resume]),
    builder: (context, _) {
      final subject = subjects.subject;
      return _SubjectDetail(
        subject: subject,
        loading: subjects.loading,
        signedIn: personal.signedIn,
        signInButton: SignInButton(
          busy: personal.accountBusy,
          onPressed: () =>
              unawaited(personal.toggleAccount().catchError(onError)),
        ),
        coverTint: coverTint,
        community: community,
        catalog: catalog,
        resume: resume.resumeOf(subject?.id),
        airings: airings,
        cachedEpisodeIds: resume.playableOf(subject?.id),
        onSaveCollection: (change) async {
          final marked = await subjects.saveCollection(change);
          unawaited(subjects.reload().catchError(onError));
          return marked;
        },
        onSaveEpisodes: (ids, status) async {
          await subjects.saveEpisodes(ids, status);
          unawaited(subjects.reload().catchError(onError));
        },
        onFindResources: onFindResources,
        onPlayEpisode: onPlayEpisode,
        onOpenEpisode: onOpenEpisode,
        onOpenSubject: onOpenSubject,
        onSearch: onSearch,
        subscribeButton: subscribeButton,
        onRetry: () => unawaited(subjects.open(subject!).catchError(onError)),
      );
    },
  );
}

class _SubjectDetail extends StatefulWidget {
  const _SubjectDetail({
    required this.subject,
    required this.community,
    required this.catalog,
    required this.onSaveCollection,
    required this.onSaveEpisodes,
    required this.onFindResources,
    required this.onPlayEpisode,
    required this.onOpenEpisode,
    required this.onOpenSubject,
    required this.onSearch,
    required this.onRetry,
    required this.resume,
    required this.airings,
    required this.cachedEpisodeIds,
    required this.loading,
    required this.signedIn,
    required this.signInButton,
    required this.coverTint,
    this.subscribeButton,
  });
  final Subject? subject;
  final Widget Function(Subject subject)? subscribeButton;
  final List<DateTime> airings;
  final bool loading;
  final bool signedIn;
  final Widget signInButton;
  final bool coverTint;
  final SubjectCommunitySource community;
  final Catalog catalog;
  final PlaybackResume? resume;
  final Set<int>? cachedEpisodeIds;

  /// Saves the change, returning the episodes it marked
  /// ([SubjectController.saveCollection]).
  final Future<Map<int, EpisodeStatus>> Function(CollectionChange)
  onSaveCollection;
  final Future<void> Function(List<int>, EpisodeStatus) onSaveEpisodes;
  final ValueChanged<Episode?> onFindResources;
  final ValueChanged<Episode> onPlayEpisode;
  final ValueChanged<Episode> onOpenEpisode;
  final ValueChanged<Subject> onOpenSubject;
  final ValueChanged<SubjectQuery> onSearch;

  /// Loads the parts that failed again.
  final VoidCallback onRetry;
  @override
  State<_SubjectDetail> createState() => _SubjectDetailState();
}

class _SubjectDetailState extends State<_SubjectDetail> {
  CollectionStatus? _selectedStatus;
  String? _feedback;

  /// Whether [_feedback] says that the show has joined the collection.
  bool _joined = false;
  String? _collectionError;
  String? _nudge;

  /// Fields that restore the collection before the last quick edit.
  CollectionChange? _undo;
  int _nudges = 0;
  bool _savingCollection = false;
  bool _summaryExpanded = false;
  bool _infoExpanded = false;
  bool _tagsExpanded = false;

  /// Wide layout: 我的收藏 and 收藏统计 stacked, which the main panel matches,
  /// and the summary's room there, both as last laid out.
  double? _sideHeight;
  double? _summaryRoom;
  final GlobalKey<State<StatefulWidget>> _sideKey = GlobalKey();
  final GlobalKey<State<StatefulWidget>> _summaryKey = GlobalKey();
  final GlobalKey<State<StatefulWidget>> _heroTopKey = GlobalKey();
  final GlobalKey<State<StatefulWidget>> _heroBottomKey = GlobalKey();
  bool _fitScheduled = false;
  Timer? _feedbackTimer;
  final _episodeOverrides = <int, EpisodeStatus>{};
  String? _episodeError;

  /// The last mark, with each episode's status before it, while it can be
  /// taken back.
  ({Map<int, EpisodeStatus> before, String text})? _episodeUndo;
  Timer? _episodeUndoTimer;

  /// The episode under the pointer; only the summary beside 剧集 follows it.
  final _hoverEpisode = ValueNotifier<Episode?>(null);

  bool _loadingPart(String part) {
    if (!widget.loading) return false;
    final pending = widget.subject?.pending;
    return pending == null
        ? widget.subject?.detailed != true
        : pending.contains(part);
  }

  bool _failedPart(String part) =>
      !widget.loading && widget.subject?.pending?.contains(part) == true;

  bool get _episodesLoading =>
      _loadingPart('episodes') && (widget.subject?.episodes.isEmpty ?? true);

  SubjectCollection get _collection {
    final saved = widget.subject?.collection ?? const SubjectCollection();
    return SubjectCollection(
      status: _selectedStatus ?? saved.status,
      score: saved.score,
      tags: saved.tags,
      comment: saved.comment,
    );
  }

  CollectionStatus? get _status => _collection.status;

  String get _draftKey =>
      CollectionDrafts.key(widget.community.userId, widget.subject?.id);

  @override
  void didUpdateWidget(covariant _SubjectDetail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.subject?.id != widget.subject?.id) {
      _feedbackTimer?.cancel();
      _selectedStatus = _feedback = _collectionError = _nudge = null;
      _undo = _hoverEpisode.value = null;
      _episodeError = _episodeUndo = null;
      _episodeUndoTimer?.cancel();
      _savingCollection = _summaryExpanded = _infoExpanded = false;
      _tagsExpanded = false;
      _episodeOverrides.clear();
    } else if (!_savingCollection &&
        oldWidget.subject?.status != widget.subject?.status) {
      _selectedStatus = null;
    }
  }

  @override
  void dispose() {
    _feedbackTimer?.cancel();
    _episodeUndoTimer?.cancel();
    _releaseTimer?.cancel();
    _hoverEpisode.dispose();
    super.dispose();
  }

  DateTime? _releaseAt;
  Timer? _releaseTimer;

  /// Rebuilds when the next episode airs, so it becomes playable.
  void _rebuildAt(DateTime? at) {
    if (at == _releaseAt) return;
    _releaseAt = at;
    _releaseTimer?.cancel();
    if (at == null) return;
    final wait = at.difference(DateTime.now());
    // Long waits check again daily rather than holding a far timer.
    const day = Duration(days: 1);
    _releaseTimer = Timer(wait < day ? wait : day, () {
      if (mounted) setState(() => _releaseAt = null);
    });
  }

  Release? _release(Episode episode) => episodeRelease(episode, widget.airings);

  bool _aired(Episode episode) => episodeAired(episode, widget.airings);

  /// Saves [fields], then says [label] and offers [undo], which also puts
  /// back the episodes the save marked.
  Future<bool> _saveFields(
    CollectionChange fields, {
    required String label,
    CollectionChange? undo,
  }) async {
    if (_savingCollection) return false;
    final subjectId = widget.subject?.id;
    final previousStatus = _selectedStatus;
    final joins = _status == null && fields.status != null;
    _feedbackTimer?.cancel();
    setState(() {
      if (fields.status case final status?) _selectedStatus = status;
      _savingCollection = true;
      _collectionError = _nudge = null;
      _feedback = '正在保存…';
      _joined = false;
      _undo = null;
    });
    try {
      final marked = await widget.onSaveCollection(fields);
      if (!mounted || widget.subject?.id != subjectId) return true;
      setState(() {
        _savingCollection = false;
        _joined = joins;
        _feedback = marked.isEmpty ? label : '$label，${marked.length} 话正片标为已看';
        _undo = marked.isEmpty ? undo : undo?.restoring(marked);
      });
      _feedbackTimer = Timer(const Duration(seconds: 5), () {
        if (mounted) {
          setState(() {
            _feedback = null;
            _undo = null;
          });
        }
      });
      return true;
    } on Object catch (error) {
      if (!mounted || widget.subject?.id != subjectId) return false;
      setState(() {
        _selectedStatus = previousStatus;
        _savingCollection = false;
        _feedback = null;
        _collectionError = '保存失败：${errorMessage(error)}';
      });
      return false;
    }
  }

  void _nudgeStatus(String message) {
    _feedbackTimer?.cancel();
    setState(() {
      _nudges++;
      _nudge = message;
      _feedback = null;
      _undo = null;
    });
  }

  Future<void> _saveStatus(CollectionStatus status) async {
    final previous = _status;
    if (status == previous) return;
    final previousScore = _collection.score;
    await _saveFields(
      CollectionChange(
        status: status,
        completeEpisodes: status == CollectionStatus.completed,
      ),
      label: previous == null
          ? '已加入${collectionLabels[status]}'
          : '已改为${collectionLabels[status]}',
      undo: previous == null
          ? null
          : CollectionChange(
              status: previous,
              score: status == CollectionStatus.wish && previousScore > 0
                  ? previousScore
                  : null,
            ),
    );
  }

  void _saveScore(int score) {
    if (_status == null) {
      _nudgeStatus('选择收藏状态后可评分');
      return;
    }
    if (_status == CollectionStatus.wish) {
      _nudgeStatus('想看状态不能评分，先改成在看或看过');
      return;
    }
    final previous = _collection.score;
    if (score == previous) return;
    unawaited(
      _saveFields(
        CollectionChange(score: score),
        label: score == 0 ? '已清除评分' : '已评 $score 分',
        undo: CollectionChange(score: previous),
      ),
    );
  }

  List<String> get _tags => _collection.tags;

  Future<String?> _saveTags(List<String> tags) async {
    if (_status == null) {
      _nudgeStatus('选择收藏状态后可加标签');
      return null;
    }
    final List<String> normalized;
    try {
      normalized = normalizeCollectionTags(tags);
    } on FormatException catch (error) {
      return error.message;
    }
    // The typed tags stay in the field when they were not saved.
    if (_savingCollection) return '正在保存上一项修改，请稍后再添加';
    final previous = _tags;
    final saved = await _saveFields(
      CollectionChange(tags: normalized),
      label: '已保存标签',
      undo: CollectionChange(tags: previous),
    );
    return saved ? null : '标签未保存';
  }

  Future<void> _saveComment(String comment) =>
      widget.onSaveCollection(CollectionChange(comment: comment));

  Future<void> _openDrawer({bool focusComment = false}) async {
    final subjectId = widget.subject?.id;
    final user = widget.community.userId;
    final key = _draftKey;
    final mutation = await showCollectionDrawer(
      context,
      subject: widget.subject!.copyWith(collection: _collection),
      draftKey: key,
      focusComment: focusComment,
    );
    if (!mounted ||
        widget.subject?.id != subjectId ||
        widget.community.userId != user) {
      return;
    }
    if (mutation == null || mutation.isEmpty) {
      _feedbackTimer?.cancel();
      setState(() {
        _undo = null;
        _nudge = null;
        _feedback = CollectionDrafts.has(key) ? '草稿已保存' : null;
        _joined = false;
      });
      return;
    }
    if (await _saveFields(mutation, label: '已保存收藏')) {
      CollectionDrafts.clear(key);
      if (mounted) {
        setState(() {
          // Rebuild to update the draft badge after clearing the draft.
          return;
        });
      }
    }
  }

  /// Marks [episodes] and offers to take the mark back for a few seconds.
  Future<void> _markEpisodes(
    List<Episode> episodes,
    EpisodeStatus status,
  ) async {
    if (episodes.isEmpty) return;
    final before = {
      for (final episode in episodes) episode.id: _episodeStatus(episode),
    };
    final subjectId = widget.subject?.id;
    if (!await _saveEpisodes({for (final id in before.keys) id: status})) {
      return;
    }
    if (!mounted || widget.subject?.id != subjectId) return;
    final what = episodes.length == 1
        ? episodes.single.label
        : '${episodes.length} 话';
    _episodeUndoTimer?.cancel();
    setState(
      () => _episodeUndo = (
        before: before,
        text: '已将$what标为${status == EpisodeStatus.watched ? '已看' : '未看'}',
      ),
    );
    _episodeUndoTimer = Timer(const Duration(seconds: 8), () {
      if (mounted) setState(() => _episodeUndo = null);
    });
  }

  /// Puts back the statuses the last mark changed.
  Future<void> _undoEpisodes() async {
    final undo = _episodeUndo;
    if (undo == null) return;
    _episodeUndoTimer?.cancel();
    setState(() => _episodeUndo = null);
    await _saveEpisodes(undo.before);
  }

  /// Saves each episode's status in [changes], showing them at once; false
  /// when saving failed, which then shows under the grid.
  Future<bool> _saveEpisodes(Map<int, EpisodeStatus> changes) async {
    final subjectId = widget.subject?.id;
    setState(() {
      _episodeOverrides.addAll(changes);
      _episodeError = null;
    });
    try {
      // Bangumi rejects episode progress for subjects outside the collection.
      if (_status == null &&
          !await _saveFields(
            const CollectionChange(status: CollectionStatus.watching),
            label: '已加入在看',
          )) {
        throw StateError('需要先加入收藏');
      }
      final byStatus = <EpisodeStatus, List<int>>{};
      for (final MapEntry(key: id, value: status) in changes.entries) {
        (byStatus[status] ??= []).add(id);
      }
      for (final MapEntry(key: status, value: ids) in byStatus.entries) {
        await widget.onSaveEpisodes(ids, status);
      }
      return true;
    } on Object catch (error) {
      if (mounted && widget.subject?.id == subjectId) {
        _episodeError = '标记失败：${errorMessage(error)}';
      }
      return false;
    } finally {
      if (mounted && widget.subject?.id == subjectId) {
        setState(() => changes.keys.forEach(_episodeOverrides.remove));
      }
    }
  }

  EpisodeStatus _episodeStatus(Episode episode) =>
      _episodeOverrides[episode.id] ?? episode.status;

  Episode? _nextEpisode(List<Episode> episodes) => nextEpisode(
    episodes,
    watched: {
      for (final e in episodes)
        if (_episodeStatus(e) == EpisodeStatus.watched) e.id,
    },
    resume: widget.resume,
  );

  bool _isResume(Episode episode) => resumesAt(widget.resume, episode);

  bool? _available(Episode episode) =>
      widget.cachedEpisodeIds?.contains(episode.id);

  String _timestamp(double seconds) {
    final value = seconds.toInt();
    return '${value ~/ 60}:${(value % 60).toString().padLeft(2, '0')}';
  }

  TextSpan _episodeSummary(Episode episode) {
    final date = episode.airDate ?? '';
    return TextSpan(
      children: [
        TextSpan(
          text: '${episode.placedLabel}  ${episode.title}',
          style: TextStyle(color: Theme.of(context).colorScheme.onSurface),
        ),
        for (final detail in [
          if (_isResume(episode))
            '看到 ${_timestamp(widget.resume!.position)}'
          else if (!_aired(episode))
            '未更新'
          else if (_episodeStatus(episode) == EpisodeStatus.watched)
            '已看',
          if (_available(episode) ?? false) '已缓存',
          if (date.isNotEmpty) date,
        ])
          TextSpan(text: '    $detail'),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.subject;
    // Opened from a card, the page always has one; the title bar shows the
    // rare load without.
    if (item == null) return const SizedBox.shrink();
    return MotionReflow(
      widths: const [twoColumnPageWidth],
      child: PageScroll(
        children: [
          const SizedBox(height: Gap.md),
          PageSliver(child: _columns(item)),
        ],
      ),
    );
  }

  /// Wide, two columns that each run on by themselves: the main panel heads
  /// the left, 我的收藏 and 收藏统计 the right, so unfolding the summary moves
  /// only what sits under the main panel.
  Widget _columns(Subject item) {
    final subjectId = item.id;
    final user = widget.community.userId;
    final panels = (
      cards: [_collectionCard(item), ?_statsCard(item)],
      main: [?_charactersPanel(item), ?_staffPanel(item)],
      side: [
        ?_infoPanel(item),
        SubjectRelations(
          key: ValueKey('relations:$subjectId:$user'),
          client: widget.community,
          subjectId: subjectId,
          onOpenSubject: widget.onOpenSubject,
        ),
      ],
      community: SubjectCommunity(
        key: ValueKey('community:$subjectId:$user'),
        client: widget.community,
        subjectId: subjectId,
        collection: _collection,
        canWrite: widget.signedIn,
        onSaveComment: _saveComment,
        // The header's 有草稿 follows a comment kept as a draft.
        onDraftChanged: () => setState(() {
          return;
        }),
      ),
    );
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.crossAxisExtent;
        return width < twoColumnWidth
            ? _narrowColumn(item, panels, width: width)
            : _wideColumns(item, panels);
      },
    );
  }

  Widget _heroBox(Subject item, {required bool wide}) => _box(
    DelayedBusy(
      busy: _loadingPart('base') || _episodesLoading,
      builder: (context, skeleton) =>
          _hero(item, skeleton: skeleton, wide: wide),
    ),
  );

  Widget _narrowColumn(Subject item, _Panels panels, {required double width}) {
    final cards = panels.cards;
    return SliverMainAxisGroup(
      slivers: [
        _heroBox(item, wide: false),
        if (width >= 600 && cards.length > 1)
          _box(
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: cards[0]),
                const SizedBox(width: Gap.lg),
                Expanded(child: cards[1]),
              ],
            ),
          )
        else
          ...cards.map(_box),
        ...panels.main.map(_box),
        ...panels.side.map(_box),
        panels.community,
      ],
    );
  }

  Widget _wideColumns(Subject item, _Panels panels) => SliverCrossAxisGroup(
    slivers: [
      SliverCrossAxisExpanded(
        flex: 1,
        sliver: SliverMainAxisGroup(
          slivers: [
            _heroBox(item, wide: true),
            ...panels.main.map(_box),
            panels.community,
          ],
        ),
      ),
      SliverConstrainedCrossAxis(
        maxExtent: homeSideColumnWidth + Gap.lg,
        sliver: SliverPadding(
          padding: const EdgeInsets.only(left: Gap.lg),
          sliver: SliverMainAxisGroup(
            slivers: [
              _box(
                _LayoutProbe(
                  key: _sideKey,
                  onLayout: _scheduleFit,
                  child: Column(
                    children: [
                      for (final (index, card) in panels.cards.indexed) ...[
                        if (index > 0) const SizedBox(height: Gap.lg),
                        card,
                      ],
                    ],
                  ),
                ),
              ),
              ...panels.side.map(_box),
            ],
          ),
        ),
      ),
    ],
  );

  /// Measures once after a frame that laid out the main panel, its summary
  /// or the cards beside it.
  void _scheduleFit() {
    if (_fitScheduled) return;
    _fitScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _fitScheduled = false;
      if (mounted) _fit();
    });
  }

  /// In the wide layout, gives the summary the main panel's room left beside
  /// 我的收藏 and 收藏统计, so both columns end level.
  void _fit() {
    double? height(GlobalKey key) =>
        switch (key.currentContext?.findRenderObject()) {
          final RenderBox box when box.hasSize => box.size.height,
          _ => null,
        };
    final side = height(_sideKey);
    final top = height(_heroTopKey);
    final bottom = height(_heroBottomKey);
    final summary = height(_summaryKey);
    final room =
        side == null || top == null || bottom == null || summary == null
        ? null
        : side - _heroPadding * 2 - (top + bottom - summary);
    bool moved(double? a, double? b) =>
        a == null || b == null ? a != b : (a - b).abs() > .5;
    if (moved(side, _sideHeight) || moved(room, _summaryRoom)) {
      setState(() {
        _sideHeight = side;
        _summaryRoom = room;
      });
    }
  }

  /// The main panel; [skeleton] once the parts still loading have taken
  /// [busyDelay], when grey lines hold their places. [wide] beside 我的收藏
  /// and 收藏统计, whose height it fills.
  Widget _hero(Subject item, {required bool skeleton, required bool wide}) {
    final episodes = item.episodes;
    final next = _nextEpisode(episodes);
    _rebuildAt(_nextRelease(episodes));
    final info = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _HeroTitle(item),
        if ((item.name ?? '').isNotEmpty && item.name != item.title)
          SelectionArea(
            child: Text(
              item.name!,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        const SizedBox(height: Gap.md),
        _badges(item),
        const SizedBox(height: Gap.lg),
        _HeroRating(
          item: item,
          progress: _progress(item),
          loading: _episodesLoading,
          skeleton: skeleton,
        ),
        const SizedBox(height: Gap.lg),
        _actions(item, next),
        const SizedBox(height: Gap.lg),
        _LayoutProbe(
          key: _summaryKey,
          onLayout: _scheduleFit,
          child: _summary(
            item,
            skeleton: skeleton,
            room: wide ? _summaryRoom : null,
          ),
        ),
      ],
    );
    // Given a height to fill, the room a whole summary line can't take
    // opens above the episodes, which stay level with the cards beside.
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        _LayoutProbe(
          key: _heroTopKey,
          onLayout: _scheduleFit,
          child: _CoverBeside(item: item, child: info),
        ),
        _LayoutProbe(
          key: _heroBottomKey,
          onLayout: _scheduleFit,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Divider(height: Gap.xl),
              _episodeSection(episodes, next, skeleton: skeleton),
            ],
          ),
        ),
      ],
    );
    return _HeroPanel(
      tint: widget.coverTint,
      minHeight: wide ? _sideHeight : null,
      child: content,
    );
  }

  DateTime? _nextRelease(List<Episode> episodes) {
    final now = DateTime.now();
    return ([
      for (final episode in episodes)
        if (_release(episode)?.at case final at? when at.isAfter(now)) at,
    ]..sort()).firstOrNull;
  }

  /// Counted as Bangumi counts progress: every watched episode, specials
  /// included, up to the episode count.
  ({int watched, int total}) _progress(Subject item) {
    final episodes = item.episodes;
    final total = math.max(
      item.episodeTotal ?? 0,
      episodes.where((e) => e.main).length,
    );
    final watched = math.min(
      episodes.where((e) => _episodeStatus(e) == EpisodeStatus.watched).length,
      total,
    );
    return (watched: watched, total: total);
  }

  Widget _badges(Subject item) {
    final date = DateTime.tryParse('${item.airDate}');
    // The date and kind badges already show time tags (2025, 2025年10月,
    // 10月) and the platform.
    final tags = item.tags
        .where(
          (tag) =>
              tag.name != (item.platform ?? '动画') &&
              !_timeTag.hasMatch(tag.name),
        )
        .toList();
    return Wrap(
      spacing: Gap.sm,
      runSpacing: Gap.sm,
      children: [
        if (date != null)
          MelonBadge(
            '${date.year}年${date.month}月',
            color: coral,
            tooltip: '同季度番剧',
            onTap: () => widget.onSearch(SubjectQuery.season(date)),
          )
        else if (item.airDate case final airDate?)
          MelonBadge(airDate, color: coral),
        MelonBadge(
          item.platform ?? '动画',
          color: sky,
          onTap: SubjectQuery.kinds.contains(item.platform)
              ? () => widget.onSearch(SubjectQuery(kind: item.platform))
              : null,
        ),
        for (final tag in _tagsExpanded ? tags : tags.take(3))
          MelonBadge(
            tag.name,
            color: grape,
            onTap: () => widget.onSearch(SubjectQuery.ofTag(tag.name)),
          ),
        if (tags.length > 3)
          MelonBadge(
            _tagsExpanded ? '收起' : '+${tags.length - 3}',
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            tooltip: _tagsExpanded ? null : '显示全部标签',
            onTap: () => setState(() => _tagsExpanded = !_tagsExpanded),
          ),
      ],
    );
  }

  String _playLabel(Episode? next, {required bool done}) {
    if (_episodesLoading) return '加载剧集…';
    if (next == null) return '暂无剧集';
    if (_isResume(next)) return '继续观看${next.label}';
    return done ? '已看完' : '观看${next.label}';
  }

  Widget _actions(Subject item, Episode? next) {
    // Like Animeko, a finished subject offers its last episode quietly.
    final done =
        next != null &&
        !_episodesLoading &&
        !_isResume(next) &&
        _episodeStatus(next) == EpisodeStatus.watched;
    final upcoming = next == null || _isResume(next) || _aired(next)
        ? null
        : _release(next);
    final playLabel = _playLabel(next, done: done);
    return Wrap(
      spacing: Gap.sm,
      runSpacing: Gap.sm,
      children: [
        if (upcoming != null && !_episodesLoading)
          ProminentButton(
            onPressed: null,
            icon: const Icon(Icons.schedule_rounded, size: 18),
            label: _ReleaseCountdown(upcoming),
          )
        else if (done)
          FilledButton.tonalIcon(
            onPressed: () => widget.onPlayEpisode(next),
            icon: const Icon(Icons.play_arrow_rounded, size: 19),
            label: Text(playLabel),
          )
        else
          ProminentButton(
            onPressed: next == null || _episodesLoading
                ? null
                : () => widget.onPlayEpisode(next),
            icon: const Icon(Icons.play_arrow_rounded, size: 19),
            label: Text(playLabel),
          ),
        OutlinedButton.icon(
          onPressed: () => widget.onFindResources(null),
          icon: const Icon(Icons.download_outlined, size: 18),
          label: const Text('查找资源'),
        ),
        if (widget.subscribeButton case final button? when !_episodesLoading)
          button(item),
      ],
    );
  }

  /// The summary, folded to three lines or, given [room], to as many as
  /// fill it beside 展开简介; all of it, in paragraphs if they fit, when it
  /// fits.
  Widget _summary(
    Subject item, {
    required bool skeleton,
    required double? room,
  }) => LayoutBuilder(
    builder: (context, constraints) {
      if (item.summary == null && _failedPart('base')) {
        return InlineIssue('简介加载失败', onRetry: widget.onRetry);
      }
      final loading = item.summary == null && _loadingPart('base');
      final summary = item.summary ?? '暂无简介';
      final flat = summary.replaceAll(RegExp(r'\s+'), ' ');
      final width = constraints.maxWidth;
      final bottoms = loading
          ? const <double>[]
          : _lineBottoms(context, flat, width);
      bool fits(double? bottom) => room != null && (bottom ?? 0) <= room + .5;
      final whole =
          room != null &&
          !loading &&
          fits(_lineBottoms(context, summary, width).lastOrNull);
      final lines = fits(bottoms.lastOrNull)
          ? bottoms.length
          : math.max(
              3,
              room == null
                  ? 0
                  : bottoms.where((b) => b <= room - _toggleHeight + .5).length,
            );
      final folded = !_summaryExpanded && bottoms.length > lines;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AnimatedSize(
            duration: motionDuration(context, 260),
            curve: MotionCurves.standard,
            alignment: Alignment.topLeft,
            // Selectable folded too: copying it shouldn't need unfolding.
            child: loading
                ? Column(
                    children: [
                      for (final share in const [1.0, .94, .58])
                        SkeletonLine(
                          style: _summaryStyle,
                          widthFactor: share,
                          shown: skeleton,
                        ),
                    ],
                  )
                : SelectionArea(
                    child: whole || _summaryExpanded
                        ? Text(summary, style: _summaryStyle)
                        : Text(
                            flat,
                            maxLines: lines,
                            overflow: TextOverflow.ellipsis,
                            style: _summaryStyle,
                          ),
                  ),
          ),
          // While loading, 展开简介's room: most summaries run past three
          // lines.
          if (loading)
            const SizedBox(height: _toggleHeight)
          else if (folded || (_summaryExpanded && !whole))
            SizedBox(
              height: _toggleHeight,
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(0, _toggleHeight),
                  ),
                  onPressed: () =>
                      setState(() => _summaryExpanded = !_summaryExpanded),
                  child: Text(_summaryExpanded ? '收起简介' : '展开简介'),
                ),
              ),
            ),
        ],
      );
    },
  );

  /// Where each line of [text] ends, from the top, set as the summary
  /// [width] wide.
  List<double> _lineBottoms(BuildContext context, String text, double width) {
    final defaults = DefaultTextStyle.of(context);
    var style = defaults.style.merge(_summaryStyle);
    if (MediaQuery.boldTextOf(context)) {
      style = style.merge(const TextStyle(fontWeight: FontWeight.bold));
    }
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      textHeightBehavior:
          defaults.textHeightBehavior ??
          DefaultTextHeightBehavior.maybeOf(context),
    )..layout(maxWidth: width);
    final bottoms = [
      for (final line in painter.computeLineMetrics())
        line.baseline + line.descent,
    ];
    painter.dispose();
    return bottoms;
  }

  Widget _episodeSection(
    List<Episode> episodes,
    Episode? next, {
    required bool skeleton,
  }) {
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('剧集', style: text.titleSmall),
            const SizedBox(width: Gap.md),
            Expanded(
              child: ValueListenableBuilder(
                valueListenable: _hoverEpisode,
                builder: (context, hover, _) => switch (hover ?? next) {
                  final shown? => Text.rich(
                    _episodeSummary(shown),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall,
                  ),
                  null => const SizedBox.shrink(),
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: Gap.sm),
        if (_episodesLoading)
          EpisodeGridSkeleton(
            count: widget.subject?.episodeTotal,
            shown: skeleton,
          )
        else if (episodes.isEmpty && _failedPart('episodes'))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Gap.md),
            child: InlineIssue('剧集加载失败', onRetry: widget.onRetry),
          )
        else if (episodes.isEmpty)
          const EmptyState.compact(text: '暂无剧集信息', center: false)
        else
          EpisodeGrid(
            episodes: episodes,
            nextId: next?.id,
            statusOf: _episodeStatus,
            aired: _aired,
            cached: (episode) => _available(episode) ?? false,
            onSelect: widget.onOpenEpisode,
            onOpen: (episode) => widget.onFindResources(episode),
            onPlay: widget.onPlayEpisode,
            onMark: (values, status) =>
                unawaited(_markEpisodes(values, status)),
            onHover: (episode) {
              if (episode?.id != _hoverEpisode.value?.id) {
                _hoverEpisode.value = episode;
              }
            },
          ),
        if (_episodeError != null)
          Padding(
            padding: const EdgeInsets.only(top: Gap.sm),
            child: InlineIssue(_episodeError!),
          )
        else if (_episodeUndo case final undo?)
          Padding(
            padding: const EdgeInsets.only(top: Gap.sm),
            child: Semantics(
              liveRegion: true,
              child: Row(
                children: [
                  Flexible(child: Text(undo.text, style: text.bodySmall)),
                  const SizedBox(width: Gap.xs),
                  TextButton(
                    style: compactTextButtonStyle,
                    onPressed: () => unawaited(_undoEpisodes()),
                    child: const Text('撤销'),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _collectionCard(Subject item) {
    final text = Theme.of(context).textTheme;
    final status = _status;
    return MelonPanel(
      padding: const EdgeInsets.fromLTRB(20, Gap.md, Gap.md, Gap.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _collectionHeader(),
          const SizedBox(height: Gap.sm),
          Padding(
            padding: const EdgeInsets.only(right: Gap.sm),
            child: _Nudge(
              trigger: _nudges,
              child: MelonSegmentedControl<CollectionStatus>(
                options: collectionLabels,
                value: status,
                onChanged: _savingCollection
                    ? null
                    : (value) => unawaited(_saveStatus(value)),
                allowDrag: true,
                semanticLabel: '收藏状态',
              ),
            ),
          ),
          if (widget.signedIn) ...[
            _CollectionField(label: '评分', child: _scoreField(status)),
            _CollectionField(
              label: '标签',
              top: _tags.isNotEmpty,
              child: _tagsField(item, status),
            ),
            _CollectionField(
              label: '吐槽',
              top: true,
              child: _commentField(status),
            ),
          ] else
            Padding(
              padding: const EdgeInsets.only(top: Gap.md),
              child: Row(
                children: [
                  Flexible(
                    child: Text('登录后可以评分、加标签和写吐槽', style: text.bodySmall),
                  ),
                  const SizedBox(width: Gap.xs),
                  widget.signInButton,
                ],
              ),
            ),
          const SizedBox(height: Gap.sm),
          _collectionFeedback(),
        ],
      ),
    );
  }

  Widget _collectionHeader() {
    final draft = widget.signedIn && CollectionDrafts.has(_draftKey);
    return Row(
      children: [
        Text('我的收藏', style: Theme.of(context).textTheme.titleSmall),
        if (draft) ...[const SizedBox(width: Gap.sm), const MelonBadge('有草稿')],
        const Spacer(),
        if (widget.signedIn)
          TextButton.icon(
            onPressed: _savingCollection
                ? null
                : () => unawaited(_openDrawer()),
            icon: const Icon(Icons.edit_outlined, size: 17),
            label: const Text('编辑'),
          ),
      ],
    );
  }

  Widget _scoreField(CollectionStatus? status) {
    final score = _collection.score;
    return Row(
      children: [
        StarRating(
          value: score,
          size: 16,
          labelWidth: 64,
          enabled: status != null && status != CollectionStatus.wish,
          onTap: _saveScore,
        ),
        const Spacer(),
        if (score > 0)
          IconButton(
            tooltip: '清除评分',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 28, height: 28),
            onPressed: _savingCollection ? null : () => _saveScore(0),
            icon: const Icon(Icons.close_rounded, size: 16),
          ),
      ],
    );
  }

  Widget _tagsField(Subject item, CollectionStatus? status) => Wrap(
    spacing: Gap.sm,
    runSpacing: Gap.sm,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      for (final tag in _tags)
        InputChip(
          label: Text(tag),
          visualDensity: VisualDensity.compact,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          deleteButtonTooltipMessage: '移除 $tag',
          onDeleted: _savingCollection
              ? null
              : () => unawaited(_saveTags([..._tags]..remove(tag))),
        ),
      TagAdder(
        tags: _tags,
        popular: item.tags.map((tag) => tag.name).take(16).toList(),
        blocked: status == null,
        onBlocked: () => _nudgeStatus('选择收藏状态后可加标签'),
        onSave: _saveTags,
      ),
    ],
  );

  Widget _commentField(CollectionStatus? status) {
    final comment = _collection.comment;
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainer,
      borderRadius: controlBorderRadius,
      child: InkWell(
        borderRadius: controlBorderRadius,
        onTap: () => status == null
            ? _nudgeStatus('选择收藏状态后可写吐槽')
            : _openDrawer(focusComment: true),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: Gap.md,
            vertical: Gap.sm,
          ),
          child: Text(
            comment.isEmpty ? '写一句吐槽…' : comment,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: comment.isEmpty
                ? Theme.of(context).textTheme.bodySmall
                : const TextStyle(fontSize: FontSize.small, height: 1.6),
          ),
        ),
      ),
    );
  }

  Widget _collectionFeedback() {
    final small = Theme.of(context).textTheme.bodySmall;
    final Widget? content;
    if (_collectionError != null) {
      content = InlineIssue(_collectionError!);
    } else if (_nudge != null) {
      content = InlineIssue(_nudge!, tone: NoticeTone.warning);
    } else if (_savingCollection || _feedback != null || _undo != null) {
      content = Wrap(
        spacing: Gap.xs,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (_savingCollection)
            const Padding(
              padding: EdgeInsets.only(right: Gap.xs),
              child: BusyIndicator(size: 12),
            ),
          if (_feedback != null) Text(_feedback!, style: small),
          if (_undo != null && !_savingCollection)
            TextButton(
              onPressed: () {
                final undo = _undo!;
                unawaited(_saveFields(undo, label: '已撤销'));
              },
              child: const Text('撤销'),
            ),
        ],
      );
    } else {
      content = null;
    }
    // Collapsed when idle so the card has no empty strip under 吐槽.
    return Semantics(
      liveRegion: true,
      child: AnimatedSize(
        duration: motionDuration(context),
        alignment: Alignment.topLeft,
        child: content == null
            ? const SizedBox(width: double.infinity)
            : Padding(
                padding: const EdgeInsets.only(top: Gap.sm),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 30),
                  child: SkinSlot(
                    SkinSpot.joined,
                    active: _joined && _feedback != null,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: content,
                    ),
                  ),
                ),
              ),
      ),
    );
  }

  Widget? _statsCard(Subject item) {
    final stats = item.collectionStats;
    final total = collectionLabels.keys.fold<int>(
      0,
      (sum, key) => sum + (stats[key] ?? 0),
    );
    if (total == 0) return null;
    return SubjectStatsCard(stats: stats, total: total);
  }

  Widget? _infoPanel(Subject item) {
    final rows = item.infoBox;
    if (rows.isEmpty) return null;
    final small = Theme.of(context).textTheme.bodySmall;
    final shown = _infoExpanded ? rows : rows.take(10);
    return MelonPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('作品资料', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: Gap.sm),
          AnimatedSize(
            duration: motionDuration(context, 280),
            curve: MotionCurves.standard,
            alignment: Alignment.topLeft,
            child: Column(
              children: [
                for (final row in shown)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: Gap.xs),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(width: 76, child: Text(row.key, style: small)),
                        Expanded(
                          child: SelectableText(
                            key: PageStorageKey(
                              'subject-info:${item.id}:${row.key}',
                            ),
                            row.value,
                            style: const TextStyle(fontSize: FontSize.small),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          if (rows.length > 10)
            TextButton(
              onPressed: () => setState(() => _infoExpanded = !_infoExpanded),
              child: Text(_infoExpanded ? '收起' : '展开全部 ${rows.length} 项'),
            ),
        ],
      ),
    );
  }

  Widget? _charactersPanel(Subject item) =>
      _peoplePanel(item, characters: true);

  Widget? _staffPanel(Subject item) => _peoplePanel(item, characters: false);

  Widget? _peoplePanel(Subject item, {required bool characters}) {
    final part = characters ? 'characters' : 'staff';
    final loading = _loadingPart(part);
    if ((characters ? item.characters : item.staff).isEmpty &&
        !loading &&
        !_failedPart(part)) {
      return null;
    }
    return SubjectPeoplePanel(
      subject: item,
      characters: characters,
      loading: loading,
      onRetry: widget.onRetry,
      catalog: widget.catalog,
      onOpenSubject: widget.onOpenSubject,
    );
  }
}

/// Shakes and outlines its child each time [trigger] changes.
class _Nudge extends StatelessWidget {
  const _Nudge({required this.trigger, required this.child});
  final int trigger;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    return TweenAnimationBuilder<double>(
      key: ValueKey(trigger),
      tween: Tween(begin: trigger == 0 ? 1 : 0, end: 1),
      duration: motionDuration(context, 480),
      child: child,
      builder: (context, t, child) => Transform.translate(
        offset: Offset(math.sin(t * math.pi * 6) * (1 - t) * 6, 0),
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: controlBorderRadius,
            border: Border.all(
              color: color.withValues(alpha: (1 - t) * .8),
              width: 2,
            ),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// The main panel's frame, its top washed with the cover's colour when
/// [tint]; at least [minHeight] tall when given.
class _HeroPanel extends StatelessWidget {
  const _HeroPanel({
    required this.tint,
    required this.minHeight,
    required this.child,
  });
  final bool tint;
  final double? minHeight;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final wash = accentOf(context).accent;
    return MelonPanel(
      padding: EdgeInsets.zero,
      child: Stack(
        children: [
          if (tint)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: 170,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      wash.withValues(alpha: .1),
                      wash.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.all(_heroPadding),
            child: switch (minHeight) {
              final side? => ConstrainedBox(
                constraints: BoxConstraints(minHeight: side - _heroPadding * 2),
                child: child,
              ),
              _ => child,
            },
          ),
        ],
      ),
    );
  }
}

/// The cover beside [child], smaller where that has less room.
class _CoverBeside extends StatelessWidget {
  const _CoverBeside({required this.item, required this.child});
  final Subject item;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: (constraints.maxWidth * .22).clamp(112.0, 158.0),
            child: AspectRatio(
              aspectRatio: .75,
              child: CoverFrame(
                shadow: true,
                child: SubjectCover(
                  url: item.coverUrl,
                  title: item.title,
                  id: item.id,
                  viewable: true,
                ),
              ),
            ),
          ),
          const SizedBox(width: Gap.xl),
          Expanded(child: child),
        ],
      );
    },
  );
}

class _HeroTitle extends StatelessWidget {
  const _HeroTitle(this.item);
  final Subject item;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: SelectionArea(child: Text(item.title, style: text.titleLarge)),
        ),
        // As tall as one title line, so it centres on the first.
        IconButton(
          tooltip: '在 Bangumi 打开',
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints.tightFor(width: 28, height: 28),
          onPressed: () =>
              openExternal(context, 'https://bgm.tv/subject/${item.id}'),
          icon: const Icon(Icons.open_in_new_rounded, size: 18),
        ),
      ],
    );
  }
}

/// The public score and rank, then the watch progress; the progress count
/// is a grey line while the episodes [loading].
class _HeroRating extends StatelessWidget {
  const _HeroRating({
    required this.item,
    required this.progress,
    required this.loading,
    required this.skeleton,
  });
  final Subject item;
  final ({int watched, int total}) progress;
  final bool loading;
  final bool skeleton;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final score = item.score ?? 0;
    return Wrap(
      spacing: Gap.lg,
      runSpacing: Gap.sm,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (score > 0)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.star_rounded, color: gold, size: 26),
              const SizedBox(width: 2),
              Text(
                scoreLabel(score),
                style: const TextStyle(
                  fontSize: FontSize.headline,
                  fontWeight: FontWeight.w700,
                  height: 1,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        if (item.rank != null || item.ratingCount != null)
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (item.rank != null)
                Text('排名 #${item.rank}', style: text.bodySmall),
              if (item.ratingCount != null)
                Text('${item.ratingCount} 人评分', style: text.bodySmall),
            ],
          ),
        SizedBox(width: 220, child: _progressBar(context)),
      ],
    );
  }

  Widget _progressBar(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    final (:watched, :total) = progress;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (loading)
          SkeletonLine(style: small, width: 96, shown: skeleton)
        else
          RollingText('已看 $watched / 全 $total 话', style: small),
        const SizedBox(height: Gap.sm),
        ClipRRect(
          borderRadius: pillBorderRadius,
          child: MotionValue(
            key: const PageStorageKey('watch-progress'),
            value: total == 0 ? 0 : watched / total,
            from: 0,
            milliseconds: 600,
            builder: (context, value) => ProgressLine(
              value: value,
              height: 6,
              color: accentOf(context).accent,
              track: Theme.of(context).colorScheme.surfaceContainerHigh,
            ),
          ),
        ),
      ],
    );
  }
}

/// A row of 我的收藏: [label] in a narrow column before [child], on its
/// first line when [top], otherwise centred on it.
class _CollectionField extends StatelessWidget {
  const _CollectionField({
    required this.label,
    required this.child,
    this.top = false,
  });
  final String label;
  final Widget child;
  final bool top;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: Gap.md),
    child: Row(
      crossAxisAlignment: top
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.center,
      children: [
        Padding(
          padding: EdgeInsets.only(top: top ? Gap.sm : 0),
          child: SizedBox(
            width: 34,
            child: Text(label, style: Theme.of(context).textTheme.bodySmall),
          ),
        ),
        Expanded(child: child),
      ],
    ),
  );
}

/// The panels around the main one, built once for either layout.
typedef _Panels = ({
  List<Widget> cards,
  List<Widget> main,
  List<Widget> side,
  Widget community,
});

Widget _box(Widget child) => SliverToBoxAdapter(
  child: Padding(
    padding: const EdgeInsets.only(bottom: Gap.lg),
    child: child,
  ),
);

const _heroPadding = 20.0;
const _toggleHeight = 30.0;
const _summaryStyle = TextStyle(fontSize: FontSize.body, height: 1.75);

/// Calls [onLayout] each time its child is laid out, so a size read after
/// that frame is current.
class _LayoutProbe extends SingleChildRenderObjectWidget {
  const _LayoutProbe({super.key, required this.onLayout, super.child});
  final VoidCallback onLayout;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLayoutProbe(onLayout);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderLayoutProbe renderObject,
  ) => renderObject.onLayout = onLayout;
}

class _RenderLayoutProbe extends RenderProxyBox {
  _RenderLayoutProbe(this.onLayout);
  VoidCallback onLayout;

  @override
  void performLayout() {
    super.performLayout();
    onLayout();
  }
}

final _timeTag = RegExp(r'^(\d{4}(年(\d{1,2}月)?)?|\d{1,2}月)$');

/// The play button's label while the next episode has not aired, kept
/// current as the time nears.
class _ReleaseCountdown extends StatelessWidget {
  const _ReleaseCountdown(this.release);
  final Release release;

  @override
  Widget build(BuildContext context) => ShownClock(
    period: const Duration(seconds: 30),
    builder: (context) => Text('${releaseWhen(release)}更新'),
  );
}
