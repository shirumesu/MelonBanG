import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

import '../../domain/playback_session.dart';
import '../../features/playback/playback.dart';
import '../../features/playback/seek_preview.dart';
import '../core/motion.dart';
import '../core/overlay_glass.dart';
import '../core/theme.dart';
import 'danmaku_composer.dart';
import 'player_glyphs.dart';
import 'player_menus.dart';
import 'player_popovers.dart';
import 'player_progress_bar.dart';
import 'player_settings.dart';
import 'player_time_field.dart';

/// Video widths at which the transport gives up room; see
/// [PlayerControls._buttons].
const _fullWidth = 720.0;
const _trimmedWidth = 620.0;
const _bareWidth = 520.0;

/// The small window's width below which volume leaves its bar too.
const _miniVolumeWidth = 400.0;

/// Room before a glyph that starts [margin] units into Material's 24-unit
/// grid, drawn at [size] in the middle of a button [side] wide.
double _inset(double side, double size, double margin) =>
    (side - size) / 2 + margin * size / 24;

/// The transport bar on a gradient over the video: progress on top,
/// playback left, danmaku in the middle, viewing options right. It stays
/// white; the mint accent belongs to the light panels.
class PlayerControls extends StatelessWidget {
  const PlayerControls({
    super.key,
    required this.playback,
    required this.controlsVisible,
    required this.fullScreen,
    required this.dragging,
    required this.onDragStart,
    required this.onDragChanged,
    required this.onDragEnd,
    required this.onReveal,
    required this.onFullscreen,
    required this.onWindowFullScreen,
    required this.windowFullScreen,
    required this.danmakuMenuOpen,
    required this.onDanmakuMenu,
    required this.onPopupChanged,
    required this.onFeedback,
    required this.onStepFrame,
    required this.danmakuMenu,
    required this.danmakuDraft,
    required this.danmakuInput,
    required this.onDanmakuInputDone,
    required this.onDanmakuSent,
    required this.danmakuHint,
    required this.mini,
    required this.onMini,
    required this.onJump,
    required this.onTimeDone,
    required this.onReturn,
    this.returnTo,
    this.preview,
    this.danmakuMenuFocus,
    this.danmakuMenuGroup,
    this.onDanmakuMenuOutside,
  });
  final Playback playback;
  final bool controlsVisible;
  final bool fullScreen;
  final bool windowFullScreen;
  final bool danmakuMenuOpen;
  final VoidCallback onDanmakuMenu;
  final FocusNode? danmakuMenuFocus;

  /// The tap region group the danmaku settings belong to, and what a tap
  /// outside it does while they are open.
  final Object? danmakuMenuGroup;
  final VoidCallback? onDanmakuMenuOutside;

  /// The danmaku settings shown above their button while
  /// [danmakuMenuOpen], given how far they have faded in.
  final Widget Function(double visibility) danmakuMenu;

  final TextEditingController danmakuDraft;
  final FocusNode danmakuInput;

  /// Gives the keys back to the video after sending or leaving the field.
  final VoidCallback onDanmakuInputDone;
  final ValueChanged<String> onDanmakuSent;
  final String danmakuHint;
  final ValueChanged<bool> onPopupChanged;
  final VoidCallback onWindowFullScreen;

  /// The small window's bar, without the menus; see [_buttons].
  final bool mini;
  final VoidCallback onMini;
  final ValueListenable<double?> dragging;
  final ValueChanged<double> onDragStart;
  final ValueChanged<double> onDragChanged;
  final ValueChanged<double> onDragEnd;
  final VoidCallback onReveal;
  final VoidCallback onFullscreen;
  final ValueChanged<String> onFeedback;
  final ValueChanged<bool> onStepFrame;

  /// Jumps to a time typed over the position; [onTimeDone] gives the keys
  /// back to the video when typing stops otherwise.
  final ValueChanged<double> onJump;
  final VoidCallback onTimeDone;

  /// Where the viewer was before a jump, and going back there.
  final double? returnTo;
  final VoidCallback onReturn;

  /// Pictures for the seek bar, for a complete local file.
  final SeekPreview? preview;
  Player get player => playback.player;

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (_) => playback.cancelAutoplay(),
    child: _transport(),
  );

  List<({double at, String label})> get _marks => [
    if (playback.openingEnding?.opening case final opening?)
      (at: opening.end, label: 'OP 结束'),
    if (playback.openingEnding?.ending case final ending?)
      (at: ending.start, label: 'ED 开始'),
  ];

  Widget _transport() => Container(
    padding: EdgeInsets.fromLTRB(0, mini ? Gap.xl : 56, 0, Gap.sm),
    decoration: const BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Colors.transparent, overlayScrim, overlayScrimDeep],
        stops: [0, .55, 1],
      ),
    ),
    child: DefaultTextStyle.merge(
      style: const TextStyle(color: overlayText),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageGutter),
            child: _ProgressTimeline(
              playback: playback,
              active: controlsVisible,
              dragging: dragging,
              marks: _marks,
              returnTo: returnTo,
              onReturn: onReturn,
              preview: mini ? null : preview,
              onDragStart: onDragStart,
              onDragChanged: onDragChanged,
              onDragEnd: onDragEnd,
            ),
          ),
          const SizedBox(height: Gap.xxs),
          MotionReflow(
            widths: mini
                ? const [_miniVolumeWidth]
                : const [_bareWidth, _trimmedWidth],
            child: LayoutBuilder(
              builder: (context, constraints) => _buttons(constraints.maxWidth),
            ),
          ),
        ],
      ),
    ),
  );

  /// The button row for a video [width] wide. Below [_fullWidth] the buttons
  /// shrink; below [_trimmedWidth] volume (still on ↑↓), subtitles, the
  /// small window and window fullscreen leave; below [_bareWidth] the frame
  /// steps leave too. The small window keeps small buttons and none of the
  /// menus or frame steps, and volume while it is [_miniVolumeWidth] wide.
  Widget _buttons(double width) {
    final compact = mini || width < _fullWidth;
    final trimmed = mini || width < _trimmedWidth;
    final bare = mini || width < _bareWidth;
    final volume = mini ? width >= _miniVolumeWidth : !trimmed;
    final side = compact ? 32.0 : 36.0;
    final padding = compact ? 4.0 : 6.0;
    final icon = compact ? 20.0 : 22.0;
    final play = compact ? 26.0 : 28.0;
    final fullscreenIcon = compact ? 22.0 : 24.0;
    final gap = compact ? Gap.sm : Gap.lg;
    // Line the first and last glyphs up with the title and the timeline.
    final leading = _inset(math.max(side, play + padding * 2), play, 8);
    final trailing = _inset(
      math.max(side, fullscreenIcon + padding * 2),
      fullscreenIcon,
      5,
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(
        pageGutter - leading,
        0,
        pageGutter - trailing,
        0,
      ),
      child: IconButtonTheme(
        data: _buttonTheme(side: side, padding: padding, icon: icon),
        child: Row(
          children: [
            _left(play: play, volume: volume, frames: !bare),
            SizedBox(width: gap),
            Expanded(child: _middle(side)),
            SizedBox(width: gap),
            _right(
              compact: compact,
              trimmed: trimmed,
              fullscreenIcon: fullscreenIcon,
            ),
          ],
        ),
      ),
    );
  }

  static IconButtonThemeData _buttonTheme({
    required double side,
    required double padding,
    required double icon,
  }) => IconButtonThemeData(
    style: ButtonStyle(
      foregroundColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.disabled)
            ? overlayDisabled
            : overlayText,
      ),
      backgroundColor: WidgetStateProperty.resolveWith(
        (states) =>
            states.contains(WidgetState.selected) ? overlayFillActive : null,
      ),
      overlayColor: const WidgetStatePropertyAll(overlayWash),
      minimumSize: WidgetStatePropertyAll(Size.square(side)),
      padding: WidgetStatePropertyAll(EdgeInsets.all(padding)),
      iconSize: WidgetStatePropertyAll(icon),
    ),
  );

  /// The danmaku buttons, and the comment field beside them where it fits
  /// next to buttons [side] wide.
  Widget _middle(double side) => LayoutBuilder(
    builder: (context, constraints) => Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        ..._danmaku(),
        if (playback.danmaku.sendable &&
            constraints.maxWidth >=
                (mini
                        ? DanmakuComposer.compactMinWidth
                        : DanmakuComposer.minWidth) +
                    side * 2 +
                    Gap.sm)
          Flexible(
            child: DanmakuComposer(
              playback: playback,
              draft: danmakuDraft,
              focusNode: danmakuInput,
              onPopupChanged: onPopupChanged,
              onFeedback: onFeedback,
              onDone: onDanmakuInputDone,
              onSent: onDanmakuSent,
              hint: danmakuHint,
              compact: mini,
            ),
          ),
      ],
    ),
  );

  Widget _left({
    required double play,
    required bool volume,
    required bool frames,
  }) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      StreamBuilder<bool>(
        stream: player.stream.playing,
        initialData: player.state.playing,
        builder: (_, playing) => IconButton(
          tooltip: playing.data == true ? '暂停 (Space)' : '播放 (Space)',
          iconSize: play,
          onPressed: () {
            unawaited(playback.playOrPause());
            onReveal();
          },
          icon: MotionSwap(
            value: playing.data == true,
            scale: .6,
            child: Icon(
              playing.data == true
                  ? Icons.pause_rounded
                  : Icons.play_arrow_rounded,
            ),
          ),
        ),
      ),
      if (frames) ...[
        IconHover(
          child: IconButton(
            tooltip: '上一帧',
            onPressed: () => onStepFrame(false),
            icon: const GestureIcon(
              IconGesture.back,
              child: PlayerGlyph(PlayerGlyphKind.previousFrame),
            ),
          ),
        ),
        IconHover(
          child: IconButton(
            tooltip: '下一帧',
            onPressed: () => onStepFrame(true),
            icon: const GestureIcon(
              IconGesture.forward,
              child: PlayerGlyph(PlayerGlyphKind.nextFrame),
            ),
          ),
        ),
      ],
      if (volume)
        PlayerVolumeControl(
          playback: playback,
          onFeedback: onFeedback,
          onPopupChanged: onPopupChanged,
        ),
      const SizedBox(width: Gap.xs),
      _PlaybackTime(
        player: player,
        active: controlsVisible,
        dragging: dragging,
        onJump: onJump,
        onFeedback: onFeedback,
        onDone: onTimeDone,
      ),
      if (returnTo case final at?)
        MotionAppear(
          key: ValueKey(at),
          offset: 0,
          milliseconds: 200,
          child: _ReturnButton(at: at, onPressed: onReturn),
        ),
    ],
  );

  /// The danmaku switch and its settings, which open above the button.
  List<Widget> _danmaku() => [
    IconButton(
      tooltip: playback.danmakuEnabled ? '关闭弹幕 (D)' : '开启弹幕 (D)',
      onPressed: () {
        playback.toggleDanmaku();
        onFeedback(playback.danmakuEnabled ? '弹幕已开启' : '弹幕已关闭');
        onReveal();
      },
      icon: MotionSwap(
        value: playback.danmakuEnabled,
        child: PlayerGlyph(
          playback.danmakuEnabled
              ? PlayerGlyphKind.danmaku
              : PlayerGlyphKind.danmakuOff,
        ),
      ),
    ),
    AnchoredPanel(
      open: danmakuMenuOpen,
      panel: danmakuMenu,
      tapGroup: danmakuMenuGroup,
      onTapOutside: onDanmakuMenuOutside,
      child: IconHover(
        child: IconButton(
          focusNode: danmakuMenuFocus,
          tooltip: '弹幕设置',
          isSelected: danmakuMenuOpen,
          onPressed: onDanmakuMenu,
          icon: const PlayerGlyph(PlayerGlyphKind.danmakuSettings),
        ),
      ),
    ),
  ];

  Widget _right({
    required bool compact,
    required bool trimmed,
    required double fullscreenIcon,
  }) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (mini)
        IconHover(
          child: IconButton(
            tooltip: '回到窗口 (Esc)',
            onPressed: onMini,
            icon: const GestureIcon(
              IconGesture.swell,
              child: Icon(Icons.open_in_full_rounded, size: IconSize.small),
            ),
          ),
        )
      else ...[
        PlaybackMenu(playback: playback, onPopupChanged: onPopupChanged),
        if (Playback.superResolutionAvailable)
          SuperResolutionMenu(
            playback: playback,
            onPopupChanged: onPopupChanged,
            compact: compact,
          ),
        SpeedMenu(
          player: player,
          onPopupChanged: onPopupChanged,
          onFeedback: onFeedback,
        ),
        if (!trimmed) ...[
          SubtitleMenu(playback: playback, onPopupChanged: onPopupChanged),
          ..._windowButtons(compact: compact),
        ],
      ],
      IconHover(
        child: IconButton(
          tooltip: fullScreen ? '退出全屏 (F)' : '全屏 (F)',
          onPressed: onFullscreen,
          icon: GestureIcon(
            IconGesture.swell,
            child: MotionSwap(
              value: fullScreen,
              child: Icon(
                fullScreen
                    ? Icons.fullscreen_exit_rounded
                    : Icons.fullscreen_rounded,
                size: fullscreenIcon,
              ),
            ),
          ),
        ),
      ),
    ],
  );

  /// The small window and window fullscreen.
  List<Widget> _windowButtons({required bool compact}) => [
    IconHover(
      child: IconButton(
        tooltip: '小窗播放',
        onPressed: onMini,
        icon: GestureIcon(
          IconGesture.swell,
          child: Icon(
            Icons.picture_in_picture_alt_rounded,
            size: compact ? 18 : 20,
          ),
        ),
      ),
    ),
    IconHover(
      child: IconButton(
        tooltip: windowFullScreen ? '退出窗口全屏' : '窗口全屏',
        onPressed: onWindowFullScreen,
        icon: GestureIcon(
          IconGesture.swell,
          child: MotionSwap(
            value: windowFullScreen,
            child: Icon(
              windowFullScreen
                  ? Icons.close_fullscreen_rounded
                  : Icons.open_in_full_rounded,
              size: compact ? 16 : 18,
            ),
          ),
        ),
      ),
    ),
  ];
}

/// Goes back to where the viewer was before a jump.
class _ReturnButton extends StatelessWidget {
  const _ReturnButton({required this.at, required this.onPressed});
  final double at;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: '回到跳转前的位置',
    child: TextButton.icon(
      style: overlayTextButtonStyle().copyWith(
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: Gap.sm),
        ),
        textStyle: WidgetStatePropertyAll(
          appFont.copyWith(
            fontSize: FontSize.small,
            fontFeatures: tabularFigures,
          ),
        ),
      ),
      onPressed: onPressed,
      icon: const Icon(Icons.undo_rounded, size: IconSize.small),
      label: Text(formatTime(at)),
    ),
  );
}

/// Progress bar wired to live position, buffer, and download-range streams
/// only while the transport bar is [active], eliminating hidden-bar rebuilds.
class _ProgressTimeline extends StatefulWidget {
  const _ProgressTimeline({
    required this.playback,
    required this.active,
    required this.dragging,
    required this.marks,
    required this.onReturn,
    required this.onDragStart,
    required this.onDragChanged,
    required this.onDragEnd,
    this.returnTo,
    this.preview,
  });
  final Playback playback;
  final bool active;
  final ValueListenable<double?> dragging;
  final List<({double at, String label})> marks;
  final double? returnTo;
  final VoidCallback onReturn;
  final SeekPreview? preview;
  final ValueChanged<double> onDragStart;
  final ValueChanged<double> onDragChanged;
  final ValueChanged<double> onDragEnd;

  @override
  State<_ProgressTimeline> createState() => _ProgressTimelineState();
}

class _ProgressTimelineState extends State<_ProgressTimeline> {
  String? _rangesSessionId;
  bool _rangesActive = false;
  Stream<List<(int, int)>?>? _rangesStream;

  @override
  void initState() {
    super.initState();
    _syncStreams();
  }

  @override
  void didUpdateWidget(_ProgressTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncStreams();
  }

  void _syncStreams() {
    final session = widget.playback.session;
    final id = session?.id;
    if (id == _rangesSessionId && widget.active == _rangesActive) return;
    _rangesSessionId = id;
    _rangesActive = widget.active;
    if (!widget.active ||
        session == null ||
        !session.remote ||
        session.downloadId == null ||
        session.streamId == null ||
        (session.fileSize ?? 0) <= 0) {
      _rangesStream = null;
      return;
    }
    _rangesStream = _watchRanges(widget.playback.downloads.changes.stream)
        .distinct(_sameRanges);
  }

  /// The ranges now, then after each change: shown again, the bar starts
  /// from what arrived while it was hidden.
  Stream<List<(int, int)>?> _watchRanges(Stream<void> changes) async* {
    yield _currentRanges();
    yield* changes.map((_) => _currentRanges());
  }

  List<(int, int)>? _currentRanges() {
    final session = widget.playback.session;
    if (session
        case PlaybackSession(
          :final downloadId?,
          :final streamId?,
          :final fileSize?,
        )
        when session.remote && fileSize > 0) {
      return widget.playback.downloads.streamedRanges(downloadId, streamId);
    }
    return null;
  }

  static bool _sameRanges(List<(int, int)>? a, List<(int, int)>? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  List<(double, double)> _available(
    double current,
    double duration,
    double buffered,
    List<(int, int)>? ranges,
  ) {
    final session = widget.playback.session;
    if (session == null) return [(0, buffered)];
    if (!session.remote) return [(0, duration)];
    if (session
        case PlaybackSession(downloadId: _?, streamId: _?, :final fileSize?)
        when fileSize > 0) {
      return [
        (current, buffered),
        for (final (start, end) in ranges ?? const <(int, int)>[])
          (start / fileSize * duration, end / fileSize * duration),
      ];
    }
    return [(0, buffered)];
  }

  @override
  Widget build(BuildContext context) {
    final player = widget.playback.player;
    final active = widget.active;
    return StreamBuilder<List<(int, int)>?>(
      stream: active ? _rangesStream : null,
      initialData: _currentRanges(),
      builder: (_, ranges) => StreamBuilder<Duration>(
        stream: active ? player.stream.buffer : null,
        initialData: player.state.buffer,
        builder: (_, _) => StreamBuilder<Duration>(
          stream: active ? player.stream.position : null,
          initialData: player.state.position,
          // The streams only say when to redraw: shown again while paused,
          // the bar reads where the player is now.
          builder: (_, _) => ValueListenableBuilder<double?>(
            valueListenable: widget.dragging,
            builder: (_, dragging, _) {
              final current = player.state.position.inMilliseconds / 1000;
              final duration = player.state.duration.inMilliseconds / 1000;
              final buffered = player.state.buffer.inMilliseconds / 1000;
              return PlayerProgressBar(
                position: dragging ?? current,
                duration: duration,
                available: _available(current, duration, buffered, ranges.data),
                marks: widget.marks,
                returnTo: widget.returnTo,
                onReturn: widget.onReturn,
                preview: widget.preview,
                onDragStart: widget.onDragStart,
                onDragChanged: widget.onDragChanged,
                onDragEnd: widget.onDragEnd,
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Time readout updating at 1 Hz (whole seconds) while controls are visible,
/// plus live updates while scrubbing.
class _PlaybackTime extends StatefulWidget {
  const _PlaybackTime({
    required this.player,
    required this.active,
    required this.dragging,
    required this.onJump,
    required this.onFeedback,
    required this.onDone,
  });
  final Player player;
  final bool active;
  final ValueListenable<double?> dragging;
  final ValueChanged<double> onJump;
  final ValueChanged<String> onFeedback;
  final VoidCallback onDone;

  @override
  State<_PlaybackTime> createState() => _PlaybackTimeState();
}

class _PlaybackTimeState extends State<_PlaybackTime> {
  Stream<int>? _secondsStream;

  @override
  void initState() {
    super.initState();
    _syncStream();
  }

  @override
  void didUpdateWidget(_PlaybackTime oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.player, widget.player) ||
        oldWidget.active != widget.active) {
      _syncStream();
    }
  }

  void _syncStream() {
    _secondsStream = widget.active
        ? widget.player.stream.position.map((d) => d.inSeconds).distinct()
        : null;
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<int>(
    stream: _secondsStream,
    initialData: widget.player.state.position.inSeconds,
    builder: (_, _) => ValueListenableBuilder<double?>(
      valueListenable: widget.dragging,
      builder: (_, dragging, _) => PlayerTimeField(
        position: dragging ?? widget.player.state.position.inSeconds.toDouble(),
        duration: widget.player.state.duration.inMilliseconds / 1000,
        onJump: widget.onJump,
        onFeedback: widget.onFeedback,
        onDone: widget.onDone,
      ),
    ),
  );
}
