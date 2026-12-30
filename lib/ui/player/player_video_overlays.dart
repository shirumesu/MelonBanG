import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/notices.dart';
import '../../domain/catalog.dart';
import '../../domain/playback_session.dart';
import '../../domain/transfer.dart';
import '../../features/playback/playback.dart';
import '../core/motion.dart';
import '../core/notice_cards.dart';
import '../core/overlay_glass.dart';
import '../core/skin.dart';
import '../core/theme.dart';
import 'player_corner_cards.dart';
import 'player_episodes_pane.dart';
import 'player_preparing.dart';
import 'player_progress_bar.dart';

/// The picture itself, rendered at the size it is shown.
class PlayerVideoView extends StatelessWidget {
  const PlayerVideoView({super.key, required this.playback});
  final Playback playback;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => ValueListenableBuilder<Rect?>(
      valueListenable: playback.video.rect,
      builder: (context, rect, _) {
        final view = constraints.biggest;
        final chosen = switch (playback.aspect.split(':')) {
          [final width, final height] =>
            double.parse(width) / double.parse(height),
          _ => null,
        };
        // Before the first frame the output is a 1 px placeholder.
        final shape =
            chosen ??
            (rect != null && rect.height > 1 ? rect.width / rect.height : null);
        final fit = playback.aspect == 'fill' ? BoxFit.fill : _fit(view, shape);
        // Super-resolution renders at the shown size.
        playback.showAt(
          _shown(view, shape, fit) * MediaQuery.devicePixelRatioOf(context),
        );
        return Video(
          controller: playback.video,
          controls: null,
          fit: fit,
          aspectRatio: chosen,
          subtitleViewConfiguration: const SubtitleViewConfiguration(
            visible: false,
          ),
        );
      },
    ),
  );

  /// Covers [view] when the picture's [shape], its width over height, is
  /// within 3% of the view's: bars that thin read as a gap, and as little
  /// is cut off the edges goes unnoticed. Otherwise fits inside it.
  static BoxFit _fit(Size view, double? shape) {
    if (shape == null || view.isEmpty) return BoxFit.contain;
    final ratio = view.aspectRatio / shape;
    return math.max(ratio, 1 / ratio) <= 1.03 ? BoxFit.cover : BoxFit.contain;
  }

  /// The picture's size on screen, larger than [view] where it covers it.
  static Size _shown(Size view, double? shape, BoxFit fit) {
    if (fit != BoxFit.cover || shape == null) return view;
    return view.aspectRatio > shape
        ? Size(view.width, view.width / shape)
        : Size(view.height * shape, view.height);
  }
}

/// The spinner while the video opens or buffers, with the download feeding
/// a streamed source.
class PlayerBufferingIndicator extends StatelessWidget {
  const PlayerBufferingIndicator({
    super.key,
    required this.playback,
    required this.downloads,
    required this.failed,
  });
  final Playback playback;
  final ValueNotifier<TransferSnapshot> downloads;
  final bool failed;

  @override
  Widget build(BuildContext context) => StreamBuilder<bool>(
    stream: playback.player.stream.buffering,
    initialData: playback.player.state.buffering,
    builder: (_, snapshot) =>
        (playback.opening || snapshot.data == true) && !failed
        // Fades in after a moment, so a brief stall does not
        // flash the spinner.
        ? MotionAppear(
            offset: 0,
            delay: 250,
            child: ValueListenableBuilder(
              valueListenable: downloads,
              builder: (context, downloads, _) => BufferingStatus(
                opening: playback.opening,
                task: switch (playback.session) {
                  PlaybackSession(:final downloadId?, streamId: _?) =>
                    downloads.task(downloadId),
                  _ => null,
                },
              ),
            ),
          )
        : const SizedBox.shrink(),
  );
}

/// The large play button in the middle while the video rests paused.
class PausedPlayButton extends StatelessWidget {
  const PausedPlayButton({
    super.key,
    required this.playback,
    required this.failed,
    required this.menuOpen,
  });
  final Playback playback;
  final bool failed;
  final bool menuOpen;

  @override
  Widget build(BuildContext context) {
    final player = playback.player;
    return StreamBuilder<bool>(
      stream: player.stream.playing,
      initialData: player.state.playing,
      builder: (_, playing) => StreamBuilder<bool>(
        stream: player.stream.buffering,
        initialData: player.state.buffering,
        builder: (_, buffering) {
          final paused =
              playing.data == false &&
              buffering.data != true &&
              !playback.opening &&
              !failed &&
              !playback.frameStepping &&
              !menuOpen;
          return _button(context, paused: paused);
        },
      ),
    );
  }

  Widget _button(BuildContext context, {required bool paused}) => Center(
    child: IgnorePointer(
      ignoring: !paused,
      child: AnimatedOpacity(
        opacity: paused ? 1 : 0,
        duration: motionOpacityDuration(context, paused ? 100 : 120),
        curve: paused ? MotionCurves.fade : MotionCurves.exitForward,
        child: AnimatedScale(
          scale: paused || motionReduced(context) ? 1 : .88,
          duration: motionDuration(context, paused ? 200 : 140),
          curve: paused ? MotionCurves.standard : MotionCurves.exitForward,
          child: Material(
            color: overlayDisc,
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            child: IconButton(
              tooltip: '播放 (Space)',
              iconSize: 40,
              padding: const EdgeInsets.all(Gap.md),
              color: overlayText,
              onPressed: () {
                unawaited(playback.resume());
              },
              icon: const Icon(Icons.play_arrow_rounded),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Brief confirmation of an action, or the 3× hold, kept while it fades.
class PlayerFeedbackToast extends StatelessWidget {
  const PlayerFeedbackToast({
    super.key,
    required this.visible,
    required this.boost,
    required this.text,
  });
  final bool visible;
  final bool boost;
  final String text;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Center(
      // The glass fades itself: an Opacity around its blur
      // would blur nothing on some renderers. Faded out it
      // is not painted, so no blur runs under the video.
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: visible ? 1 : 0),
        duration: motionOpacityDuration(context, visible ? 120 : 160),
        curve: visible ? MotionCurves.fade : MotionCurves.exitForward,
        builder: (context, visibility, child) => Offstage(
          offstage: visibility == 0 && !visible,
          child: AnimatedScale(
            scale: visible || motionReduced(context) ? 1 : .94,
            duration: motionDuration(context, visible ? 220 : 140),
            curve: visible ? MotionCurves.standard : MotionCurves.exitForward,
            child: OverlayGlass(visibility: visibility, child: child!),
          ),
        ),
        child: AnimatedSize(
          duration: motionDuration(context),
          curve: MotionCurves.standard,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: Gap.lg,
              vertical: Gap.sm,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (boost) ...[
                  const Icon(
                    Icons.fast_forward_rounded,
                    size: IconSize.control,
                    color: overlayText,
                  ),
                  const SizedBox(width: Gap.sm),
                ],
                Text(
                  text,
                  style: const TextStyle(
                    fontSize: FontSize.body,
                    color: overlayText,
                    fontFeatures: tabularFigures,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

/// The title and episode over a scrim along the top, shown with the controls.
class PlayerTitleBar extends StatelessWidget {
  const PlayerTitleBar({
    super.key,
    required this.visible,
    required this.title,
    this.episode,
  });
  final bool visible;
  final String title;
  final Episode? episode;

  @override
  Widget build(BuildContext context) {
    final reduced = motionReduced(context);
    return IgnorePointer(
      child: AnimatedSlide(
        offset: visible || reduced ? Offset.zero : const Offset(0, -.06),
        duration: motionDuration(context, visible ? 200 : 140),
        curve: visible ? MotionCurves.standard : MotionCurves.exitForward,
        child: AnimatedOpacity(
          opacity: visible ? 1 : 0,
          duration: motionOpacityDuration(context, 140),
          curve: visible ? MotionCurves.fade : MotionCurves.exitForward,
          child: Container(
            padding: const EdgeInsets.fromLTRB(
              pageGutter,
              Gap.lg,
              pageGutter,
              Gap.xxl,
            ),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [overlayScrim, Colors.transparent],
              ),
            ),
            child: _Title(title: title, episode: episode),
          ),
        ),
      ),
    );
  }
}

class _Title extends StatelessWidget {
  const _Title({required this.title, this.episode});
  final String title;
  final Episode? episode;

  @override
  Widget build(BuildContext context) {
    const shadow = [overlayTextShadow];
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(text: title, style: TextRole.emphasis),
          if (episode case final episode?)
            TextSpan(
              text: '   ${episodeLabel(episode)}',
              style: const TextStyle(
                fontSize: FontSize.body,
                color: overlayMuted,
              ),
            ),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(color: overlayText, shadows: shadow),
    );
  }
}

/// Offers to skip the OP or ED the file marks while it plays, or counts
/// down to skipping it by itself. The button stays over the picture for
/// the song's first seconds, then only while [controlsShown].
class SkipPrompt extends StatelessWidget {
  const SkipPrompt({
    super.key,
    required this.playback,
    required this.failed,
    required this.controlsShown,
    required this.onSkip,
    required this.onSettled,
  });
  final Playback playback;
  final bool failed;
  final bool controlsShown;
  final void Function(String label, double target) onSkip;

  /// After the countdown was confirmed or called off.
  final VoidCallback onSettled;

  @override
  Widget build(BuildContext context) {
    if (failed) return const SizedBox.shrink();
    final upcoming = playback.upcomingSkip;
    if (upcoming != null) {
      return Padding(
        padding: const EdgeInsets.only(top: Gap.sm),
        child: MotionAppear(
          key: ValueKey(upcoming),
          offset: 8,
          milliseconds: 260,
          child: _skipCountdown(upcoming),
        ),
      );
    }
    return ValueListenableBuilder<({String label, double target, bool alone})?>(
      valueListenable: playback.manualSkip,
      builder: (context, manual, _) {
        if (manual == null) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(top: Gap.sm),
          child: MotionAppear(
            key: ValueKey(manual.label),
            offset: 8,
            milliseconds: 260,
            child: _skipButton(
              context,
              manual.label,
              manual.target,
              shown: controlsShown || manual.alone,
            ),
          ),
        );
      },
    );
  }

  /// Fades out once its time alone is over, and back in with the controls.
  Widget _skipButton(
    BuildContext context,
    String label,
    double target, {
    required bool shown,
  }) => TweenAnimationBuilder<double>(
    tween: Tween(end: shown ? 1 : 0),
    duration: motionDuration(context, 220),
    curve: MotionCurves.standard,
    builder: (_, visibility, _) => visibility == 0 && !shown
        ? const SizedBox.shrink()
        : IgnorePointer(
            ignoring: !shown,
            child: SkipButton(
              label: label,
              visibility: visibility,
              onPressed: () => onSkip(label, target),
            ),
          ),
  );

  Widget _skipCountdown(String upcoming) => ValueListenableBuilder<int>(
    valueListenable: playback.skipSeconds,
    builder: (_, seconds, _) => CountdownCard(
      title: '即将跳过 $upcoming',
      detail: '跳到 ${formatTime(playback.skipTarget!)}',
      seconds: seconds,
      // Each second eases the ring down to where the next one starts.
      remaining: ((seconds - 1) / playback.skipLength).clamp(0.0, 1.0),
      ease: 1000,
      confirm: '立即跳过',
      onConfirm: () {
        playback.skipNow();
        onSettled();
      },
      onCancel: () {
        playback.cancelSkip();
        onSettled();
      },
    ),
  );
}

/// Counts down to the next episode, or says why autoplay did not start it.
class AutoplayPrompt extends StatelessWidget {
  const AutoplayPrompt({
    super.key,
    required this.playback,
    required this.videoWidth,
    required this.onFindResources,
  });
  final Playback playback;
  final double videoWidth;
  final ValueChanged<Episode> onFindResources;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: Gap.sm),
    child: MotionAppear(
      offset: 8,
      milliseconds: 260,
      child: switch (playback.autoplayTarget) {
        final target? => SkinSlot(
          SkinSpot.nextEpisode,
          child: ValueListenableBuilder<int>(
            valueListenable: playback.autoplayCountdown,
            builder: (_, seconds, _) => CountdownCard(
              title: '即将播放${target.episode.label}',
              detail: target.sourceLabel,
              seconds: seconds,
              // The seconds tick one at a time; the ring
              // runs through each toward the next.
              remaining: ((seconds - 1) / playback.autoplayLength).clamp(
                0.0,
                1.0,
              ),
              ease: 1000,
              confirm: '立即播放',
              onConfirm: () => unawaited(playback.playAutoplay()),
              onCancel: playback.cancelAutoplay,
            ),
          ),
        ),
        // As wide as the notices above it, and no wider than the small
        // window; a minimized window on Windows has no width at all.
        null => SizedBox(
          width: (videoWidth - 2 * pageGutter).clamp(0.0, NoticeStack.width),
          child: NoticeCard(
            title: playback.autoplayMessage!,
            tone: playback.autoplayTone,
            actions: [
              if (playback.autoplayEndEpisode case final episode?)
                NoticeAction('查找资源', () => onFindResources(episode)),
            ],
            onClose: playback.dismissAutoplayMessage,
            glass: true,
          ),
        ),
      },
    ),
  );
}
