import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_log.dart';
import '../../domain/catalog.dart';
import '../../domain/community.dart';
import '../../domain/play_candidate.dart';
import '../../domain/playback_session.dart';
import '../../domain/transfer.dart';
import '../../features/playback/play_ranking.dart';
import '../../features/playback/playback.dart';
import '../core/cut_text.dart';
import '../core/episode_undo.dart';
import '../core/motion.dart';
import '../core/selection_controls.dart';
import '../core/skin.dart';
import '../core/theme.dart';
import 'player_danmaku_panel.dart';
import 'player_discussion_pane.dart';
import 'player_episodes_pane.dart';

enum PlayerPanelTab { episodes, discussion, danmaku }

/// The panel beside the video: the subject's episodes with the playing
/// source and cache, the episode's Bangumi comments, and danmaku sources.
/// It follows the app's light or dark theme.
class PlayerSidePanel extends StatefulWidget {
  const PlayerSidePanel({
    super.key,
    required this.playback,
    required this.community,
    required this.subject,
    required this.session,
    required this.source,
    required this.downloads,
    required this.tab,
    required this.onTab,
    required this.onEpisode,
    required this.onFindResources,
    required this.onPlayFile,
    required this.onToggleTask,
    required this.onMarkEpisode,
    required this.onOpenSubject,
    required this.onError,
    required this.onForgetSource,
    this.visible = true,
    this.remembered,
  });
  final Playback playback;
  final SubjectCommunitySource community;
  final Subject? subject;
  final PlaybackSession? session;

  /// The source chosen for the session, when one was.
  final PlayCandidate? source;

  /// The source the subject remembers for its next episodes.
  final RememberedSource? remembered;
  final VoidCallback onForgetSource;
  final ValueListenable<TransferSnapshot> downloads;
  final PlayerPanelTab tab;
  final bool visible;
  final ValueChanged<PlayerPanelTab> onTab;
  final ValueChanged<Episode> onEpisode;
  final ValueChanged<Episode?> onFindResources;
  final void Function(String id, String? fileId) onPlayFile;
  final Future<void> Function(DownloadTask) onToggleTask;
  final Future<void> Function(Episode episode, EpisodeStatus status)
  onMarkEpisode;
  final ValueChanged<Subject> onOpenSubject;
  final ValueChanged<String> onError;

  @override
  State<PlayerSidePanel> createState() => _PlayerSidePanelState();
}

class _PlayerSidePanelState extends State<PlayerSidePanel> {
  int _tabDirection = 1;
  final _undo = EpisodeUndo();

  @override
  void didUpdateWidget(PlayerSidePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.tab != oldWidget.tab) {
      _tabDirection = widget.tab.index > oldWidget.tab.index ? 1 : -1;
    }
    if (widget.subject?.id != oldWidget.subject?.id) _undo.withdraw();
  }

  @override
  void dispose() {
    _undo.dispose();
    super.dispose();
  }

  Episode? get current => switch ((widget.subject, widget.session)) {
    (final subject?, PlaybackSession(:final episodeId?)) => subject.episode(
      episodeId,
    ),
    _ => null,
  };

  /// Marks [episode] and offers to take the mark back for a few seconds.
  Future<void> mark(Episode episode, EpisodeStatus status) async {
    if (!await _save(episode, status)) return;
    if (!mounted || widget.subject?.id != episode.subjectId) return;
    _undo.offer(
      [episode],
      status,
      undo: () => unawaited(_save(episode, episode.status)),
    );
  }

  /// False when it was not saved, which is reported.
  Future<bool> _save(Episode episode, EpisodeStatus status) async {
    try {
      await widget.onMarkEpisode(episode, status);
      return true;
    } on Object catch (e, stack) {
      widget.onError(appLog.failed('标记剧集', e, stack));
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final subject = widget.subject;
    final episode = current;
    final linked = widget.session?.subjectId != null;
    final tab = linked ? widget.tab : PlayerPanelTab.danmaku;
    return Material(
      color: scheme.surface,
      child: SkinStage(
        place: SkinPlace.besideVideo,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _PanelHeading(
              title: subject?.title ?? widget.session?.title ?? '播放器',
              episode: episode,
              onOpenSubject: subject != null && linked
                  ? () => widget.onOpenSubject(subject)
                  : null,
            ),
            if (linked)
              Padding(
                padding: const EdgeInsets.fromLTRB(Gap.lg, Gap.md, Gap.lg, 0),
                child: MelonSegmentedControl<PlayerPanelTab>(
                  options: const {
                    PlayerPanelTab.episodes: '剧集',
                    PlayerPanelTab.discussion: '讨论',
                    PlayerPanelTab.danmaku: '弹幕',
                  },
                  value: tab,
                  onChanged: widget.onTab,
                ),
              ),
            Expanded(
              child: MotionDirectionalSwitch(
                value: tab,
                direction: _tabDirection,
                child: SizedBox.expand(child: _pane(tab, episode)),
              ),
            ),
            // Below the list, which can be longer than the panel.
            if (tab == PlayerPanelTab.episodes)
              EpisodeUndoLine(
                _undo,
                padding: const EdgeInsets.fromLTRB(
                  Gap.lg,
                  Gap.xs,
                  Gap.lg,
                  Gap.sm,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _pane(PlayerPanelTab tab, Episode? episode) => switch (tab) {
    // Only this pane follows download progress, and pauses while folded.
    PlayerPanelTab.episodes => _VisibleValueBuilder<TransferSnapshot>(
      key: ValueKey('episodes:${widget.session?.subjectId}'),
      listenable: widget.downloads,
      active: widget.visible,
      builder: (context, downloads) => PlayerEpisodesPane(
        subject: widget.subject,
        session: widget.session,
        source: widget.source,
        remembered: widget.remembered,
        onForgetSource: widget.onForgetSource,
        downloads: downloads,
        onEpisode: widget.onEpisode,
        onFindResources: widget.onFindResources,
        onPlayFile: widget.onPlayFile,
        onToggleTask: widget.onToggleTask,
        onMark: (episode, status) => unawaited(mark(episode, status)),
      ),
    ),
    PlayerPanelTab.discussion => PlayerDiscussionPane(
      key: ValueKey('discussion:${episode?.id}'),
      community: widget.community,
      episode: episode,
    ),
    PlayerPanelTab.danmaku => PlayerDanmakuPane(
      playback: widget.playback,
      title: widget.subject?.title ?? widget.session?.title,
    ),
  };
}

/// The subject's title over the playing episode, and the way to its detail
/// page when [onOpenSubject] is set.
class _PanelHeading extends StatelessWidget {
  const _PanelHeading({
    required this.title,
    required this.episode,
    required this.onOpenSubject,
  });
  final String title;
  final Episode? episode;
  final VoidCallback? onOpenSubject;

  @override
  Widget build(BuildContext context) {
    final episode = this.episode;
    final onOpenSubject = this.onOpenSubject;
    return Padding(
      padding: const EdgeInsets.fromLTRB(panelInset, panelInset, panelInset, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CutText(
                  title,
                  maxLines: 2,
                  style: Theme.of(context).textTheme.titleSmall
                      ?.copyWith(fontSize: FontSize.emphasis),
                ),
                if (episode != null) ...[
                  const SizedBox(height: Gap.xs),
                  CutText(
                    episodeLabel(episode),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ],
            ),
          ),
          if (onOpenSubject != null) ...[
            const SizedBox(width: Gap.sm),
            _DetailButton(onPressed: onOpenSubject),
          ],
        ],
      ),
    );
  }
}

/// Leaves the player for the subject's detail page.
class _DetailButton extends StatelessWidget {
  const _DetailButton({required this.onPressed});
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return TextButton.icon(
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 30),
        padding: const EdgeInsets.symmetric(horizontal: Gap.md),
        backgroundColor: scheme.surfaceContainerHigh,
        foregroundColor: scheme.onSurface,
        shape: const RoundedRectangleBorder(borderRadius: badgeBorderRadius),
        textStyle: appFont.copyWith(fontSize: FontSize.small),
      ),
      onPressed: onPressed,
      icon: const Icon(Icons.info_outline_rounded, size: IconSize.small),
      label: const Text('番剧详情'),
    );
  }
}

/// Room the panel takes beside the video.
double sidePanelWidth(double contentWidth) =>
    math.min(contentWidth < 900 ? 296.0 : 336.0, contentWidth * .45);

/// Subscribes to [listenable] only while [active], preserving child state
/// without rebuilding offstage while the panel is folded.
class _VisibleValueBuilder<T> extends StatefulWidget {
  const _VisibleValueBuilder({
    super.key,
    required this.listenable,
    required this.active,
    required this.builder,
  });
  final ValueListenable<T> listenable;
  final bool active;
  final Widget Function(BuildContext context, T value) builder;

  @override
  State<_VisibleValueBuilder<T>> createState() =>
      _VisibleValueBuilderState<T>();
}

class _VisibleValueBuilderState<T> extends State<_VisibleValueBuilder<T>> {
  late T _value;

  @override
  void initState() {
    super.initState();
    _value = widget.listenable.value;
    if (widget.active) widget.listenable.addListener(_changed);
  }

  @override
  void didUpdateWidget(_VisibleValueBuilder<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.listenable != widget.listenable ||
        oldWidget.active != widget.active) {
      if (oldWidget.active) oldWidget.listenable.removeListener(_changed);
      _value = widget.listenable.value;
      if (widget.active) widget.listenable.addListener(_changed);
    }
  }

  void _changed() => setState(() => _value = widget.listenable.value);

  @override
  void dispose() {
    if (widget.active) widget.listenable.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _value);
}
