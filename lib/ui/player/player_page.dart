import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;

import '../../core/app_log.dart';
import '../../core/file_manager.dart';
import '../../core/notices.dart';
import '../../core/system_settings.dart';
import '../../domain/catalog.dart';
import '../../domain/community.dart';
import '../../domain/play_candidate.dart';
import '../../features/downloads/downloads_controller.dart';
import '../../features/playback/play_ranking.dart';
import '../../features/playback/playback.dart';
import '../../features/playback/playback_coordinator.dart';
import '../../features/playback/resource_search.dart';
import '../../features/playback/seek_preview.dart';
import '../core/context_menu.dart';
import '../core/motion.dart';
import '../core/notice_cards.dart';
import '../core/overlay_glass.dart';
import '../core/skin.dart';
import '../core/theme.dart';
import 'danmaku.dart';
import 'player_controls.dart';
import 'player_preparing.dart';
import 'player_progress_bar.dart';
import 'player_resource_sheet.dart';
import 'player_settings.dart';
import 'player_side_panel.dart';
import 'player_stats.dart';
import 'player_theme.dart';
import 'player_video_overlays.dart';

class PlayerPage extends StatefulWidget {
  const PlayerPage({
    super.key,
    required this.playback,
    required this.newResourceSearch,
    required this.onBack,
    required this.onError,
    required this.fullScreen,
    required this.onFullScreenChanged,
    required this.onEpisode,
    required this.onRetryPreparing,
    required this.onChoosePreparing,
    required this.downloads,
    required this.windowFullScreen,
    required this.onWindowFullScreenChanged,
    required this.onPlayFile,
    required this.onPlayCandidate,
    required this.onOpenResources,
    required this.onOpenSources,
    required this.onOpenDownloads,
    required this.panelOpen,
    required this.community,
    required this.onForgetSource,
    required this.onRetryFailure,
    required this.onMarkEpisode,
    required this.onOpenSubject,
    required this.mini,
    required this.onMiniChanged,
    required this.onDragWindow,
    this.subject,
    this.preparing,
    this.source,
    this.remembered,
    this.failure,
  });
  final Playback playback;
  final ResourceSearchController Function() newResourceSearch;
  final VoidCallback onBack;
  final ValueChanged<String> onError;
  final bool fullScreen;
  final bool windowFullScreen;
  final Future<void> Function(bool) onFullScreenChanged;
  final Future<void> Function(bool) onWindowFullScreenChanged;
  final Subject? subject;

  /// Set while the player was opened before a source started.
  final PreparingPlayback? preparing;
  final VoidCallback onRetryPreparing;
  final VoidCallback onChoosePreparing;
  final DownloadsController downloads;
  final ValueChanged<Episode> onEpisode;
  final void Function(String id, String? fileId) onPlayFile;

  final Future<void> Function(PlayCandidate candidate, Episode episode)
  onPlayCandidate;

  /// Continues a resource-sheet search on the resources page.
  final void Function(ResourceSearchController search) onOpenResources;

  /// Leaves for the Sources page.
  final VoidCallback onOpenSources;

  /// Leaves for the cache page.
  final VoidCallback onOpenDownloads;

  /// Whether the side panel shows; null until the first layout picks a
  /// default from the width. The title bar toggles it too.
  final ValueNotifier<bool?> panelOpen;
  final SubjectCommunitySource community;

  /// The source chosen for the session, when one was.
  final PlayCandidate? source;

  /// The source the subject remembers, and forgetting it.
  final RememberedSource? remembered;
  final VoidCallback onForgetSource;

  /// Why the chosen source stopped; the video stays paused under it.
  final PlaybackFailure? failure;
  final VoidCallback onRetryFailure;
  final Future<void> Function(Episode episode, EpisodeStatus status)
  onMarkEpisode;
  final ValueChanged<Subject> onOpenSubject;

  /// The player alone in a small window above the others; dragging the
  /// video moves it.
  final bool mini;
  final Future<void> Function(bool) onMiniChanged;
  final VoidCallback onDragWindow;
  @override
  State<PlayerPage> createState() => PlayerPageState();
}

class PlayerPageState extends State<PlayerPage>
    with SingleTickerProviderStateMixin {
  final focus = FocusNode();
  final preparingFocus = FocusNode();
  final menuCloseFocus = FocusNode();
  final danmakuMenuFocus = FocusNode();

  /// The video and the danmaku settings, outside which a tap closes them.
  final menuTapGroup = Object();
  final danmakuDraft = TextEditingController();
  final danmakuInput = FocusNode();

  /// The comment field's placeholder, picked anew for each episode.
  String danmakuHint = _danmakuHint();

  bool controls = true;
  bool controlsHovered = false;
  bool controlsFocused = false;
  bool controlsPopup = false;
  bool handleHovered = false;
  bool resourcesOpen = false;
  int? resourceEpisode;
  bool danmakuMenu = false;

  /// 详细参数 over the video's top left.
  bool stats = false;
  PlayerPanelTab panelTab = PlayerPanelTab.episodes;

  /// → held past [_boostDelay] plays at 3× until released; a tap seeks.
  Timer? boostTimer;
  bool boosting = false;
  static const _boostDelay = Duration(milliseconds: 300);

  /// Position shown instead of the player's while dragging or seeking; held
  /// in a notifier so scrubbing only repaints the progress bar and clock.
  final dragging = ValueNotifier<double?>(null);
  int seekTicket = 0;

  /// Where a drag on the seek bar started from.
  double? seekFrom;

  /// Where the viewer was before jumping away, to go back to; see [noteJump].
  double? returnTo;
  DateTime? lastJumpAt;
  double? lastPosition;

  /// Pictures for the seek bar while a complete local file plays.
  SeekPreview? preview;
  late final StreamSubscription<Duration> positionSubscription;
  String? feedback;

  /// The last confirmation shown, kept while it fades out.
  String shownFeedback = '';
  bool shownBoost = false;
  Timer? hideTimer;
  DateTime? _lastRevealAt;
  Timer? feedbackTimer;
  String? overload;
  ThemeData? _baseTheme;
  late ThemeData _playerTheme;

  /// The share of the overload card's six seconds left, run down like a
  /// notice's: held while the pointer rests on it, closing it at zero.
  late final overloadLeft =
      AnimationController(
        vsync: this,
        duration: const Duration(seconds: 6),
        animationBehavior: AnimationBehavior.preserve,
      )..addStatusListener((status) {
        if (status == AnimationStatus.dismissed) playback.dismissOverload();
      });
  late final StreamSubscription<bool> playingSubscription;
  String? sessionId;
  int lastNotice = 0;
  Playback get playback => widget.playback;
  Player get player => playback.player;
  bool get immersive =>
      widget.fullScreen || widget.windowFullScreen || widget.mini;

  @override
  void initState() {
    super.initState();
    sessionId = playback.session?.id;
    // Notices from before this page was shown are not repeated.
    lastNotice = playback.noticeRevision;
    syncOverload();
    playback.addListener(refresh);
    widget.panelOpen.addListener(refresh);
    // Follows every player without opening one while a source is prepared.
    playingSubscription = playback.playingChanges.listen((_) => reveal());
    positionSubscription = playback.positions.listen(followReturn);
    preview = SeekPreview.of(playback.session, hwdec: playback.hwdec);
  }

  @override
  void didUpdateWidget(PlayerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.subject?.id != widget.subject?.id) {
      resourcesOpen = false;
      resourceEpisode = null;
    }
    if (oldWidget.fullScreen != widget.fullScreen ||
        oldWidget.windowFullScreen != widget.windowFullScreen ||
        oldWidget.mini != widget.mini) {
      danmakuMenu = false;
      if (widget.mini) resourcesOpen = false;
      controls = true;
      // Shell changes reparent the player; restore focus after it reattaches.
      WidgetsBinding.instance.addPostFrameCallback((_) => focusView());
    } else if ((oldWidget.preparing == null) != (widget.preparing == null)) {
      // The keys go to whichever of the video and the preparing view shows.
      WidgetsBinding.instance.addPostFrameCallback((_) => focusView());
    }
  }

  void focusView() {
    if (!mounted) return;
    (widget.preparing == null ? focus : preparingFocus).requestFocus();
  }

  void refresh() {
    if (playback.notice != null && playback.noticeRevision != lastNotice) {
      lastNotice = playback.noticeRevision;
      showFeedback(playback.notice!);
    }
    syncOverload();
    final next = playback.session?.id;
    if (next != sessionId) {
      final previous = preview;
      preview = SeekPreview.of(playback.session, hwdec: playback.hwdec);
      if (previous != null) unawaited(previous.dispose());
    }
    setState(() {
      if (next != sessionId) {
        sessionId = next;
        danmakuHint = _danmakuHint();
        dragging.value = seekFrom = null;
        seekTicket++;
        danmakuMenu = false;
        returnTo = lastPosition = null;
        lastJumpAt = null;
      }
    });
  }

  @override
  void dispose() {
    playback.removeListener(refresh);
    widget.panelOpen.removeListener(refresh);
    playback.cancelAutoplay(notify: false);
    unawaited(playingSubscription.cancel());
    unawaited(positionSubscription.cancel());
    if (preview case final preview?) unawaited(preview.dispose());
    boostTimer?.cancel();
    if (boosting) unawaited(playback.boost(false));
    focus.dispose();
    preparingFocus.dispose();
    menuCloseFocus.dispose();
    danmakuMenuFocus.dispose();
    danmakuDraft.dispose();
    danmakuInput.dispose();
    hideTimer?.cancel();
    feedbackTimer?.cancel();
    dragging.dispose();
    overloadLeft.dispose();
    super.dispose();
  }

  /// Shows the controls and starts their wait to hide again: short over the
  /// picture, longer while the pointer rests on them.
  void reveal({bool force = false}) {
    if (!mounted) return;
    final now = DateTime.now();
    if (!controls) {
      setState(() => controls = true);
    } else if (!force &&
        hideTimer?.isActive == true &&
        _lastRevealAt != null &&
        now.difference(_lastRevealAt!) < const Duration(milliseconds: 200)) {
      return;
    }
    _lastRevealAt = now;
    hideTimer?.cancel();
    hideTimer = Timer(controlsHovered ? _restingHide : _idleHide, hideControls);
  }

  /// Something the controls are in use for keeps them up.
  bool get controlsHeld =>
      !playback.playing ||
      dragging.value != null ||
      danmakuMenu ||
      controlsFocused ||
      controlsPopup ||
      resourcesOpen;

  void hideControls() {
    hideTimer?.cancel();
    if (!mounted || !controls || controlsHeld) return;
    setState(() => controls = false);
  }

  void endDanmakuInput() {
    focus.requestFocus();
    reveal();
  }

  /// Brief on-screen confirmation for actions without a visible control.
  void showFeedback(String text) {
    if (!mounted) {
      // A comment that failed to send after the player was left.
      playback.notices.show(Notice(text, tone: NoticeTone.failed));
      return;
    }
    feedbackTimer?.cancel();
    setState(() => feedback = text);
    // Long enough to read: a word flashes by, a sentence stays a little.
    feedbackTimer = Timer(Duration(milliseconds: 400 + 40 * text.length), () {
      setState(() => feedback = null);
    });
  }

  /// A new overload suggestion goes away by itself after a while.
  void syncOverload() {
    if (playback.overloaded == overload) return;
    overload = playback.overloaded;
    if (overload != null) {
      overloadLeft.value = 1;
      overloadLeft.reverse();
    } else {
      overloadLeft.stop();
    }
  }

  void showPanel(PlayerPanelTab tab) {
    setState(() {
      panelTab = tab;
      danmakuMenu = false;
    });
    widget.panelOpen.value = true;
    focus.requestFocus();
    reveal();
  }

  void startBoost() {
    if (playback.uri == null || playback.opening) return;
    setState(() => boosting = true);
    unawaited(playback.boost(true));
    reveal();
  }

  void endBoost() {
    boostTimer?.cancel();
    if (!boosting) return;
    setState(() => boosting = false);
    unawaited(playback.boost(false));
  }

  /// A tap of → seeks 5 seconds on release; holding it plays at 3×.
  KeyEventResult handleRight(KeyEvent event) {
    if (event is KeyUpEvent) {
      if (boosting) {
        endBoost();
      } else if (boostTimer?.isActive ?? false) {
        boostTimer!.cancel();
        unawaited(seekRelative(5));
        reveal();
      }
      return KeyEventResult.handled;
    }
    if (danmakuMenu || _modifierHeld) return KeyEventResult.ignored;
    if (event is KeyDownEvent) {
      boostTimer?.cancel();
      boostTimer = Timer(_boostDelay, startBoost);
    }
    return KeyEventResult.handled;
  }

  /// The episode broadcast next. Unlike autoplay this keeps one Bangumi dates
  /// in the future: an early release may already be cached or online.
  Episode? get nextEpisode => switch (playback.session?.episodeId) {
    final id? => widget.subject?.after(
      id,
      skipExtras: playback.settings.skipExtras,
    ),
    null => null,
  };

  /// The episode broadcast before, chosen as [nextEpisode] is.
  Episode? get previousEpisode => switch (playback.session?.episodeId) {
    final id? => widget.subject?.before(
      id,
      skipExtras: playback.settings.skipExtras,
    ),
    null => null,
  };

  void toggleMenu() {
    playback.userActed();
    resourcesOpen = false;
    if (danmakuMenu) {
      closeMenu();
      return;
    }
    setState(() => danmakuMenu = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && danmakuMenu) menuCloseFocus.requestFocus();
    });
    reveal();
  }

  /// Closes the danmaku settings. Focus returns to their button for the
  /// keyboard, else to the video, where Space plays and pauses; a tap
  /// outside the player leaves it where the tap put it.
  void closeMenu({bool refocus = true}) {
    if (!danmakuMenu) return;
    setState(() => danmakuMenu = false);
    if (refocus) {
      FocusManager.instance.highlightMode == FocusHighlightMode.traditional
          ? danmakuMenuFocus.requestFocus()
          : focus.requestFocus();
    }
    reveal();
  }

  /// Opens the resource sheet over the video for [episode], leaving the
  /// small window, which has no room for it.
  void findResources(Episode? episode) {
    playback.cancelAutoplay();
    if (widget.mini) unawaited(widget.onMiniChanged(false));
    setState(() {
      resourceEpisode = episode?.id;
      resourcesOpen = true;
      danmakuMenu = false;
    });
    reveal();
  }

  void closeResources() {
    setState(() => resourcesOpen = false);
    focus.requestFocus();
    reveal();
  }

  /// Seeks to [seconds] and keeps showing that position until the player
  /// reports it, so a slow network seek never flashes the previous one.
  Future<void> seekTo(double seconds) async {
    playback.userActed();
    final ticket = ++seekTicket;
    // The getter would open another player once this one closes.
    final player = this.player;
    final duration = player.state.duration.inMilliseconds / 1000;
    // Before the duration is known only the start bounds the seek.
    final value = duration > 0
        ? seconds.clamp(0.0, duration)
        : math.max(0.0, seconds);
    dragging.value = value;
    reveal(force: true);
    final target = Duration(milliseconds: (value * 1000).round());
    bool arrived(Duration position) =>
        (position - target).abs() < const Duration(seconds: 2);
    await player.seek(target);
    if (!arrived(player.state.position)) {
      await player.stream.position
          // The player can close first.
          .firstWhere(arrived, orElse: () => target)
          .timeout(const Duration(seconds: 10), onTimeout: () => target);
    }
    if (mounted && ticket == seekTicket) dragging.value = null;
  }

  /// The seeks of one run of presses one way, which the feedback sums.
  int _seekRun = 0;
  DateTime? _seekAt;

  /// Relative seeks add up while an earlier one is still in flight, and so
  /// does what the feedback says while the presses keep coming.
  Future<void> seekRelative(int seconds) async {
    final from = dragging.value ?? player.state.position.inMilliseconds / 1000;
    final now = DateTime.now();
    final continuing =
        _seekRun.sign == seconds.sign &&
        _seekAt != null &&
        now.difference(_seekAt!) < const Duration(milliseconds: 1200);
    _seekRun = continuing ? _seekRun + seconds : seconds;
    _seekAt = now;
    showFeedback(_seekRun > 0 ? '快进 $_seekRun 秒' : '快退 ${-_seekRun} 秒');
    await seekTo(from + seconds);
  }

  Future<void> changeVolume(double delta) async {
    final volume = await playback.adjustVolume(delta);
    if (mounted) showFeedback('音量 ${volume.round()}%');
  }

  Future<void> fullscreen() async {
    playback.userActed();
    await widget.onFullScreenChanged(!widget.fullScreen);
    if (mounted) {
      focus.requestFocus();
      reveal();
    }
  }

  Future<void> exitImmersive() async {
    if (widget.mini) {
      await widget.onMiniChanged(false);
    } else if (widget.fullScreen) {
      await widget.onFullScreenChanged(false);
    } else if (widget.windowFullScreen) {
      await widget.onWindowFullScreenChanged(false);
    }
  }

  /// The preparing view has no controls; Escape and F still leave or enter
  /// fullscreen, which an episode autoplayed there would otherwise trap.
  KeyEventResult handlePreparingKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape && immersive) {
      unawaited(exitImmersive());
    } else if (key == LogicalKeyboardKey.keyF ||
        key == LogicalKeyboardKey.f11) {
      unawaited(widget.onFullScreenChanged(!widget.fullScreen));
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Future<void> windowFullscreen() async {
    playback.userActed();
    await widget.onWindowFullScreenChanged(!widget.windowFullScreen);
    if (mounted) {
      focus.requestFocus();
      reveal();
    }
  }

  /// A text field has the keys: the comment being written, or a time typed
  /// over the position.
  bool get typing =>
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<EditableText>() !=
      null;

  KeyEventResult handleKey(FocusNode _, KeyEvent event) {
    if (typing) return handleTypingKey(event);
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowRight) return handleRight(event);
    // Held arrows repeat seeks and volume steps like other players.
    final pressed =
        event is KeyDownEvent ||
        (event is KeyRepeatEvent && _repeatingKeys.contains(key));
    if (!pressed || _modifierHeld) return KeyEventResult.ignored;
    if (handleLayerKey(key) case final result?) return result;
    // A focused control takes Space and Enter as a press.
    if (_pressKeys.contains(key) &&
        FocusManager.instance.primaryFocus != focus) {
      return KeyEventResult.ignored;
    }
    final shortcut = shortcutFor(key);
    if (shortcut == null) return KeyEventResult.ignored;
    shortcut();
    reveal();
    return KeyEventResult.handled;
  }

  /// Typing: keys edit the text, and Escape returns to the video.
  KeyEventResult handleTypingKey(KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      focus.requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Escape first calls off autoplay, then closes the resource sheet; the
  /// open danmaku settings hold every other key. Null lets the key through
  /// to the video's shortcuts.
  KeyEventResult? handleLayerKey(LogicalKeyboardKey key) {
    final escape = key == LogicalKeyboardKey.escape;
    if (escape && playback.autoplayTarget != null) {
      playback.cancelAutoplay();
      return KeyEventResult.handled;
    }
    if (escape && resourcesOpen) {
      closeResources();
      return KeyEventResult.handled;
    }
    if (!danmakuMenu) return null;
    if (!escape) return KeyEventResult.ignored;
    closeMenu();
    return KeyEventResult.handled;
  }

  VoidCallback? shortcutFor(LogicalKeyboardKey key) => switch (key) {
    LogicalKeyboardKey.space => togglePlay,
    LogicalKeyboardKey.arrowLeft => () => unawaited(seekRelative(-5)),
    LogicalKeyboardKey.keyF ||
    LogicalKeyboardKey.f11 => () => unawaited(fullscreen()),
    LogicalKeyboardKey.escape => leaveImmersiveOrStats,
    LogicalKeyboardKey.keyM => toggleMute,
    LogicalKeyboardKey.arrowUp => () => unawaited(changeVolume(5)),
    LogicalKeyboardKey.arrowDown => () => unawaited(changeVolume(-5)),
    LogicalKeyboardKey.keyD => toggleDanmaku,
    LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter
        when playback.danmaku.sendBlocked == null &&
            danmakuInput.context != null =>
      danmakuInput.requestFocus,
    _ => null,
  };

  void togglePlay() {
    playback.userActed();
    unawaited(playback.playOrPause());
  }

  void leaveImmersiveOrStats() {
    if (immersive) {
      unawaited(exitImmersive());
    } else if (stats) {
      setState(() => stats = false);
    }
  }

  void toggleMute() {
    final muting = player.state.volume > 0;
    unawaited(playback.toggleMute());
    showFeedback(muting ? '已静音' : '已取消静音');
  }

  void toggleDanmaku() {
    playback.toggleDanmaku();
    showFeedback(playback.danmakuEnabled ? '弹幕已开启' : '弹幕已关闭');
  }

  Future<void> stepFrame(bool forward) async {
    reveal();
    try {
      final position = await playback.stepFrame(forward);
      if (!mounted) return;
      final milliseconds = position.inMilliseconds;
      final hours = (milliseconds ~/ 3600000).toString().padLeft(2, '0');
      final minutes = ((milliseconds ~/ 60000) % 60).toString().padLeft(2, '0');
      final seconds = ((milliseconds ~/ 1000) % 60).toString().padLeft(2, '0');
      final fraction = (milliseconds % 1000).toString().padLeft(3, '0');
      showFeedback(
        '${forward ? '下一帧' : '上一帧'}  $hours:$minutes:$seconds.$fraction',
      );
    } on Object catch (e, stack) {
      widget.onError(appLog.failed('逐帧播放', e, stack));
    }
  }

  Episode? get episode =>
      widget.subject?.episode(playback.session?.episodeId ?? -1);

  /// Saves the frame on screen in the pictures folder's MelonBanG folder.
  Future<void> screenshot() async {
    final notices = NoticesScope.of(context);
    final at = formatTime(player.state.position.inMilliseconds / 1000)
        .replaceAll(':', '-');
    final name = safeFileName(
      [
        widget.subject?.title ?? playback.session?.title ?? 'MelonBanG',
        ?episode?.label,
        at,
      ].join(' '),
    );
    try {
      final folder = p.join(await SystemSettings.picturesFolder(), 'MelonBanG');
      final file = await playback.screenshot(folder, name);
      notices.show(
        Notice(
          '已保存截图',
          detail: p.basename(file.path),
          tone: NoticeTone.done,
          key: 'screenshot',
          actions: [
            NoticeAction(
              showInFileManagerLabel,
              () => unawaited(
                showInFileManager(file.path, select: true).catchError(
                  (Object e, StackTrace stack) =>
                      widget.onError(appLog.failed('打开截图所在的文件夹', e, stack)),
                ),
              ),
            ),
          ],
        ),
      );
    } on Object catch (e) {
      notices.show(
        Notice(
          '截图失败',
          detail: appLog.failed('截图', e),
          tone: NoticeTone.failed,
          key: 'screenshot',
        ),
      );
    }
  }

  Future<void> openMenu(Offset position) async {
    playback.userActed();
    if (danmakuMenu) closeMenu(refocus: false);
    final previous = previousEpisode;
    final next = nextEpisode;
    final episodes =
        widget.subject != null && playback.session?.episodeId != null;
    final playable = playback.uri != null && !playback.opening;
    PopupMenuItem<String> item(
      String value,
      String label, {
      bool enabled = true,
      bool checked = false,
    }) => contextMenuItem(value, label, enabled: enabled, checked: checked);
    final choice = await showContextMenu<String>(
      context,
      position: position,
      theme: overlayThemeOf(context),
      borderRadius: controlBorderRadius,
      items: [
        item('screenshot', '截图', enabled: playable),
        if (!widget.mini) item('stats', '详细参数', checked: stats),
        if (episodes) ...[
          contextMenuDivider,
          item('previous', '上一话', enabled: previous != null),
          item('next', '下一话', enabled: next != null),
        ],
      ],
    );
    if (!mounted) return;
    focus.requestFocus();
    switch (choice) {
      case 'screenshot':
        unawaited(screenshot());
      case 'stats':
        setState(() => stats = !stats);
      case 'previous' when previous != null:
        widget.onEpisode(previous);
      case 'next' when next != null:
        widget.onEpisode(next);
    }
  }

  /// The notices in the bottom right of a page with no video, where the
  /// rest of the app shows them; the small window has no room for them.
  Widget notices() => Positioned(
    key: const ValueKey('player-notices'),
    bottom: pageGutter,
    right: pageGutter,
    child: widget.mini
        ? const SizedBox.shrink()
        : NoticeStack(notices: NoticesScope.of(context), glass: true),
  );

  /// Whether autoplay counts down or says why it did not, in the corner.
  bool get autoplayShown =>
      playback.autoplayTarget != null || playback.autoplayMessage != null;

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context);
    if (!identical(base, _baseTheme)) {
      _baseTheme = base;
      _playerTheme = playerTheme(base);
    }
    return Theme(
      data: _playerTheme,
      child: Material(
        color: base.colorScheme.surface,
        child: Builder(builder: body),
      ),
    );
  }

  Widget body(BuildContext _) {
    if (widget.preparing case final preparing?) {
      return preparingBody(preparing);
    }
    if (playback.uri == null) return emptyBody();
    return LayoutBuilder(builder: playerLayout);
  }

  /// Leaving fullscreen or the small window, offered where the controls are
  /// missing; null when the player shows in the window.
  VoidCallback? get exitImmersiveAction =>
      immersive ? () => unawaited(exitImmersive()) : null;

  String get exitImmersiveLabel => widget.mini ? '回到窗口 (Esc)' : '退出全屏 (Esc)';

  Widget preparingBody(PreparingPlayback preparing) => Stack(
    fit: StackFit.expand,
    children: [
      Focus(
        focusNode: preparingFocus,
        autofocus: true,
        onKeyEvent: handlePreparingKey,
        child: ValueListenableBuilder(
          valueListenable: widget.downloads.snapshot,
          builder: (context, snapshot, _) => PreparingView(
            preparing: preparing,
            task: switch (preparing.downloadId) {
              final id? => snapshot.task(id),
              null => null,
            },
            onRetry: widget.onRetryPreparing,
            onChoose: widget.onChoosePreparing,
            onExitFullScreen: exitImmersiveAction,
            exitLabel: exitImmersiveLabel,
          ),
        ),
      ),
      notices(),
    ],
  );

  Widget emptyBody() => Stack(
    fit: StackFit.expand,
    children: [
      Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.play_circle_outline, size: 48),
            const SizedBox(height: Gap.lg),
            Text(playback.error ?? '选一部作品，开始观看'),
            TextButton(onPressed: widget.onBack, child: const Text('返回')),
          ],
        ),
      ),
      notices(),
    ],
  );

  Widget playerLayout(BuildContext context, BoxConstraints constraints) {
    // Open the panel by default only when the video keeps room; it stays
    // out of the way in immersive modes and returns after them.
    final wide = constraints.maxWidth >= 1080;
    if (widget.panelOpen.value == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        widget.panelOpen.value ??= wide;
      });
    }
    final panelShown = !immersive && (widget.panelOpen.value ?? wide);
    return Stack(
      children: [
        Row(
          children: [
            Expanded(
              child: SkinHush(child: video(context, panel: panelShown)),
            ),
            _FoldOut(
              open: panelShown,
              child: SizedBox(
                width: sidePanelWidth(constraints.maxWidth),
                child: sidePanel(visible: panelShown),
              ),
            ),
          ],
        ),
        if (widget.subject case final subject?)
          Positioned(
            key: const ValueKey('player-resource-overlay'),
            left: 16,
            right: 16,
            bottom: _transportInset,
            child: Align(
              alignment: Alignment.bottomCenter,
              child: _RiseIn(
                open: resourcesOpen,
                child: SizedBox(
                  width: 1000,
                  height: math.max(
                    0,
                    math.min(560, constraints.maxHeight - _transportInset - 24),
                  ),
                  child: resourceSheet(subject),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget sidePanel({required bool visible}) => PlayerSidePanel(
    playback: playback,
    community: widget.community,
    subject: widget.subject,
    session: playback.session,
    source: widget.source,
    remembered: widget.remembered,
    onForgetSource: widget.onForgetSource,
    downloads: widget.downloads.snapshot,
    tab: panelTab,
    visible: visible,
    onTab: (tab) => setState(() => panelTab = tab),
    onEpisode: widget.onEpisode,
    onFindResources: findResources,
    onPlayFile: widget.onPlayFile,
    onToggleTask: widget.downloads.toggle,
    onMarkEpisode: widget.onMarkEpisode,
    onOpenSubject: widget.onOpenSubject,
    onError: widget.onError,
  );

  Widget resourceSheet(Subject subject) => PlayerResourceSheet(
    key: ValueKey('resource-sheet:${subject.id}'),
    newSearch: widget.newResourceSearch,
    playback: playback,
    onPlay: widget.onPlayCandidate,
    onOpenPage: widget.onOpenResources,
    onOpenSources: widget.onOpenSources,
    onOpenDownloads: widget.onOpenDownloads,
    subject: subject,
    episodeId: resourceEpisode,
    visible: resourcesOpen,
    onClose: closeResources,
  );

  /// The controls and the title show while either is wanted.
  bool get controlsShown => controls || danmakuMenu;

  /// The pointer over a control holds the controls up longer. Hiding them
  /// takes the pointer off them too, which must not bring them back.
  void hoverControls({required bool hovered}) {
    controlsHovered = hovered;
    if (controls) reveal(force: true);
  }

  Widget video(BuildContext _, {required bool panel}) => LayoutBuilder(
    builder: (context, constraints) {
      final toast = feedback != null || boosting;
      if (toast) {
        shownBoost = boosting;
        shownFeedback = boosting ? '3× 快进中' : feedback!;
      }
      // The prompts and popovers over the video read the picture behind
      // their glass once between them.
      return BackdropGroup(
        // A tap on the video closes the danmaku settings itself, without
        // also playing or pausing; one beside it closes them as well.
        child: TapRegion(
          groupId: menuTapGroup,
          child: Focus(
            focusNode: focus,
            autofocus: true,
            onKeyEvent: handleKey,
            onFocusChange: (focused) {
              // A key released elsewhere never reaches us; stop the 3× there.
              if (!focused) endBoost();
            },
            child: MouseRegion(
              onHover: (_) => reveal(),
              // Leaving the picture hides them at once.
              onExit: (_) => hideControls(),
              cursor: controlsShown
                  ? SystemMouseCursors.basic
                  : SystemMouseCursors.none,
              child: videoLayers(
                context,
                constraints,
                panel: panel,
                toast: toast,
              ),
            ),
          ),
        ),
      );
    },
  );

  Widget videoLayers(
    BuildContext context,
    BoxConstraints constraints, {
    required bool panel,
    required bool toast,
  }) {
    final failure = widget.failure?.reason ?? playback.error;
    return Stack(
      fit: StackFit.expand,
      children: [
        videoSurface(),
        DanmakuLayer(playback: playback, onJump: jumpTo),
        PlayerBufferingIndicator(
          playback: playback,
          downloads: widget.downloads.snapshot,
          failed: failure != null,
        ),
        if (failure != null) failureCard(failure),
        PausedPlayButton(
          playback: playback,
          failed: failure != null,
          menuOpen: danmakuMenu,
        ),
        // In the middle, just above the paused play button.
        Positioned.fill(
          key: const ValueKey('player-feedback'),
          bottom: 144,
          child: PlayerFeedbackToast(
            visible: toast,
            boost: shownBoost,
            text: shownFeedback,
          ),
        ),
        Positioned(
          key: const ValueKey('player-title'),
          top: 0,
          left: 0,
          right: 0,
          child: PlayerTitleBar(
            visible: controlsShown,
            title: widget.subject?.title ?? playback.session?.title ?? '播放器',
            episode: episode,
          ),
        ),
        if (!immersive) panelHandle(context, panel: panel),
        Positioned(
          key: const ValueKey('player-controls'),
          left: 0,
          right: 0,
          bottom: 0,
          child: controlsLayer(context, constraints),
        ),
        if (playback.overloaded case final mode? when failure == null)
          overloadCard(context, mode),
        if (stats && !widget.mini) statsPanel(),
        // Above the controls, whose gradient would catch its clicks:
        // the window's notices, then the player's prompts nearest the
        // corner, over the transport bar while it shows and while
        // autoplay counts down, so its buttons stay put.
        cornerPrompts(context, constraints, failed: failure != null),
      ],
    );
  }

  void jumpTo(double seconds) {
    noteJump(
      dragging.value ?? player.state.position.inMilliseconds / 1000,
      seconds,
    );
    focus.requestFocus();
    showFeedback('跳到 ${formatTime(seconds)}');
    unawaited(seekTo(seconds));
  }

  /// Marks where the viewer was before a jump of [_jumpReach] or more, to go
  /// back to: the place left by the latest jump. Jumps within [_lookAround]
  /// of the one before are one search, which keeps the place it started
  /// from, unless they land back there.
  void noteJump(double from, double to) {
    if ((to - from).abs() < _jumpReach) return;
    final now = DateTime.now();
    final previous = lastJumpAt;
    lastJumpAt = now;
    final back = returnTo;
    final searching =
        back != null &&
        previous != null &&
        now.difference(previous) < _lookAround &&
        (to - back).abs() >= _jumpReach;
    if (!searching) setState(() => returnTo = from);
  }

  /// Going back is a jump too: the place left is marked in turn, so two
  /// places can be switched between.
  void jumpBack() {
    final back = returnTo;
    if (back == null) return;
    final from = dragging.value ?? player.state.position.inMilliseconds / 1000;
    if ((back - from).abs() < _jumpReach) {
      setState(() => returnTo = null);
    } else {
      noteJump(from, back);
    }
    focus.requestFocus();
    showFeedback('回到 ${formatTime(back)}');
    unawaited(seekTo(back));
  }

  /// Playing on past the place to go back to makes it moot.
  void followReturn(Duration value) {
    final now = value.inMilliseconds / 1000;
    final previous = lastPosition;
    lastPosition = now;
    final back = returnTo;
    if (back != null &&
        previous != null &&
        previous < back &&
        now >= back &&
        now - previous < 2 &&
        mounted) {
      setState(() => returnTo = null);
    }
  }

  Widget videoSurface() => GestureDetector(
    onTap: tapVideo,
    onSecondaryTapUp: (details) => unawaited(openMenu(details.globalPosition)),
    // The small window has no title bar: the video moves
    // it, and a double click brings the window back.
    onPanStart: widget.mini ? (_) => widget.onDragWindow() : null,
    onDoubleTap: widget.mini
        ? () => unawaited(widget.onMiniChanged(false))
        : fullscreen,
    child: RepaintBoundary(child: PlayerVideoView(playback: playback)),
  );

  void tapVideo() {
    playback.userActed();
    if (danmakuMenu) {
      closeMenu();
      return;
    }
    focus.requestFocus();
    if (playback.uri != null && !playback.opening && widget.failure == null) {
      showFeedback(player.state.playing ? '暂停' : '播放');
      unawaited(playback.playOrPause());
    }
    reveal();
  }

  Widget failureCard(String failure) => Center(
    child: MotionAppear(
      offset: 10,
      milliseconds: 280,
      child: FailureCard(
        reason: failure,
        onRetry: widget.failure == null ? null : widget.onRetryFailure,
        onChoose: widget.subject == null
            ? null
            : () => findResources(widget.failure?.episode ?? episode),
        onBack: widget.onBack,
        onExitFullScreen: exitImmersiveAction,
        exitLabel: exitImmersiveLabel,
      ),
    ),
  );

  Widget panelHandle(BuildContext context, {required bool panel}) => Positioned(
    key: const ValueKey('player-panel-handle'),
    top: 0,
    right: 0,
    bottom: 0,
    // Folded, it stays out of sight until the pointer comes
    // near the right edge, anywhere along its height; clicks
    // there still reach the video.
    child: MouseRegion(
      opaque: false,
      onEnter: (_) => setState(() => handleHovered = true),
      onExit: (_) => setState(() => handleHovered = false),
      child: SizedBox(
        width: panel ? null : _handleReach,
        child: Align(
          alignment: Alignment.centerRight,
          child: IgnorePointer(
            ignoring: panel && !controlsShown,
            child: AnimatedOpacity(
              opacity: (panel ? controlsShown : handleHovered) ? 1 : 0,
              duration: motionOpacityDuration(context),
              curve: MotionCurves.fade,
              child: MouseRegion(
                onEnter: (_) => hoverControls(hovered: true),
                onExit: (_) => hoverControls(hovered: false),
                child: _PanelHandle(
                  open: panel,
                  onPressed: () => widget.panelOpen.value = !panel,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget controlsLayer(BuildContext context, BoxConstraints constraints) {
    final reduced = motionReduced(context);
    return ExcludeFocus(
      excluding: !controlsShown,
      child: IgnorePointer(
        ignoring: !controlsShown,
        child: AnimatedSlide(
          offset: controlsShown || reduced ? Offset.zero : const Offset(0, .06),
          duration: motionDuration(context, controlsShown ? 200 : 140),
          curve: controlsShown
              ? MotionCurves.standard
              : MotionCurves.exitForward,
          child: AnimatedOpacity(
            opacity: controlsShown ? 1 : 0,
            duration: motionOpacityDuration(context, 140),
            curve: controlsShown ? MotionCurves.fade : MotionCurves.exitForward,
            child: MouseRegion(
              onEnter: (_) => hoverControls(hovered: true),
              onExit: (_) => hoverControls(hovered: false),
              child: Focus(
                canRequestFocus: false,
                onFocusChange: (value) {
                  controlsFocused = value;
                  reveal();
                },
                child: RepaintBoundary(child: playerControls(constraints)),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget playerControls(BoxConstraints constraints) => PlayerControls(
    playback: playback,
    controlsVisible: controlsShown,
    fullScreen: widget.fullScreen,
    windowFullScreen: widget.windowFullScreen,
    danmakuMenuOpen: danmakuMenu,
    danmakuMenuFocus: danmakuMenuFocus,
    danmakuMenuGroup: menuTapGroup,
    onDanmakuMenuOutside: () => closeMenu(refocus: false),
    onDanmakuMenu: toggleMenu,
    dragging: dragging,
    onDragStart: (value) {
      playback.userActed();
      seekTicket++;
      seekFrom = dragging.value ?? player.state.position.inMilliseconds / 1000;
      dragging.value = value;
      hideTimer?.cancel();
    },
    onDragChanged: (value) => dragging.value = value,
    onDragEnd: (value) {
      if (seekFrom case final from?) noteJump(from, value);
      seekFrom = null;
      unawaited(seekTo(value));
    },
    returnTo: returnTo,
    onReturn: jumpBack,
    preview: preview,
    onJump: jumpTo,
    onTimeDone: () {
      focus.requestFocus();
      reveal();
    },
    onFeedback: showFeedback,
    onStepFrame: (forward) => unawaited(stepFrame(forward)),
    danmakuDraft: danmakuDraft,
    danmakuHint: danmakuHint,
    danmakuInput: danmakuInput,
    onDanmakuInputDone: endDanmakuInput,
    onDanmakuSent: (text) {
      // Text typed while it was sending is the next comment: it stays, and
      // so do the keys.
      if (!mounted || danmakuDraft.text != text) return;
      danmakuDraft.clear();
      endDanmakuInput();
    },
    danmakuMenu: (visibility) => ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: math.max(120, constraints.maxHeight - 160),
      ),
      child: DanmakuQuickSettings(
        visibility: visibility,
        closeFocusNode: menuCloseFocus,
        preferences: playback.danmaku.preferences,
        onClose: closeMenu,
        // The panel is hidden in immersive modes.
        onOpenSources: immersive
            ? null
            : () => showPanel(PlayerPanelTab.danmaku),
      ),
    ),
    mini: widget.mini,
    onMini: () => unawaited(widget.onMiniChanged(!widget.mini)),
    onPopupChanged: (value) {
      controlsPopup = value;
      reveal();
    },
    onReveal: reveal,
    onFullscreen: () => unawaited(fullscreen()),
    onWindowFullScreen: () => unawaited(windowFullscreen()),
  );

  Widget overloadCard(BuildContext context, String mode) => AnimatedPositioned(
    duration: motionDuration(context),
    curve: MotionCurves.standard,
    left: pageGutter,
    right: pageGutter,
    bottom: controls ? _transportInset : pageGutter,
    child: Align(
      alignment: Alignment.centerLeft,
      child: MotionAppear(
        offset: 8,
        milliseconds: 260,
        child: MouseRegion(
          onEnter: (_) => overloadLeft.stop(),
          onExit: (_) {
            if (overload != null) {
              overloadLeft.reverse();
            }
          },
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: NoticeStack.width),
            child: NoticeCard(
              title: mode == 'quality' ? '画面卡顿，可改用效率档' : '画面卡顿，可关闭超分',
              tone: NoticeTone.warning,
              actions: [
                if (mode == 'quality')
                  NoticeAction(
                    '改用效率档',
                    () => unawaited(playback.setSuperResolution('fast')),
                  ),
                NoticeAction(
                  '关闭超分',
                  () => unawaited(playback.setSuperResolution('off')),
                ),
              ],
              onClose: playback.dismissOverload,
              remaining: overloadLeft,
              glass: true,
            ),
          ),
        ),
      ),
    ),
  );

  Widget statsPanel() => Positioned(
    key: const ValueKey('player-stats'),
    top: 56,
    left: pageGutter,
    child: MotionAppear(
      offset: 6,
      milliseconds: 200,
      child: PlayerStatsPanel(
        playback: playback,
        source: widget.source,
        downloads: widget.downloads.snapshot,
        onClose: () {
          setState(() => stats = false);
          focus.requestFocus();
        },
      ),
    ),
  );

  Widget cornerPrompts(
    BuildContext context,
    BoxConstraints constraints, {
    required bool failed,
  }) => AnimatedPositioned(
    key: const ValueKey('player-corner'),
    duration: motionDuration(context),
    curve: MotionCurves.standard,
    right: pageGutter,
    bottom: controls || autoplayShown ? _transportInset : pageGutter,
    // Holds the controls, and so the corner's place, while
    // the pointer is in it. It stays when its cards go, so
    // leaving is always heard, and lets the pointer through
    // where nothing is drawn.
    child: MouseRegion(
      opaque: false,
      onEnter: (_) => hoverControls(hovered: true),
      onExit: (_) => hoverControls(hovered: false),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          // The small window has no room for them.
          if (!widget.mini)
            NoticeStack(notices: NoticesScope.of(context), glass: true),
          if (playback.openingEnding != null)
            SkipPrompt(
              playback: playback,
              failed: failed,
              controlsShown: controlsShown,
              onSkip: (label, target) {
                showFeedback(label);
                unawaited(seekTo(target));
              },
              onSettled: focus.requestFocus,
            ),
          if (autoplayShown)
            AutoplayPrompt(
              playback: playback,
              videoWidth: constraints.maxWidth,
              onFindResources: findResources,
            ),
        ],
      ),
    ),
  );
}

/// The shortest seek that leaves a place to go back to, in seconds.
const _jumpReach = 10;

/// Jumps this soon after the one before belong to the same search.
const _lookAround = Duration(seconds: 5);

/// How long the controls wait, while playing, for the pointer to move.
const _idleHide = Duration(seconds: 2);
const _restingHide = Duration(seconds: 5);

/// Room the transport bar takes at the bottom of the video.
const _transportInset = 108.0;

/// How far from the right edge the folded panel handle shows up; wide
/// enough to still steer onto it on the way there.
const _handleReach = 160.0;

const _danmakuHints = ['发个友善的弹幕见证当下', '请输入文本', '前方高能？', '我掌握了弹幕的核心！'];

String _danmakuHint() =>
    _danmakuHints[math.Random().nextInt(_danmakuHints.length)];

const List<LogicalKeyboardKey> _repeatingKeys = [
  LogicalKeyboardKey.arrowLeft,
  LogicalKeyboardKey.arrowUp,
  LogicalKeyboardKey.arrowDown,
];

const List<LogicalKeyboardKey> _pressKeys = [
  LogicalKeyboardKey.space,
  LogicalKeyboardKey.enter,
  LogicalKeyboardKey.numpadEnter,
];

bool get _modifierHeld {
  final keyboard = HardwareKeyboard.instance;
  return keyboard.isControlPressed ||
      keyboard.isMetaPressed ||
      keyboard.isAltPressed ||
      keyboard.isShiftPressed;
}

/// The side panel folding out from the video's right edge; under reduced
/// motion it appears and goes at once.
class _FoldOut extends StatelessWidget {
  const _FoldOut({required this.open, required this.child});
  final bool open;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduced = motionReduced(context);
    return ExcludeFocus(
      excluding: !open,
      child: IgnorePointer(
        ignoring: !open,
        child: MotionToggle(
          shown: open,
          enter: 240,
          exit: 160,
          child: child,
          builder: (_, animation, child) {
            final t = animation.value;
            final factor = reduced
                ? (open ? 1.0 : 0.0)
                : motionReversing(animation)
                ? MotionCurves.exit.transform(t)
                : MotionCurves.standard.transform(t);
            return Offstage(
              offstage: factor == 0,
              child: TickerMode(
                enabled: factor > 0,
                child: ClipRect(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    widthFactor: factor,
                    child: child,
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// The resource sheet rising and fading in over the video; under reduced
/// motion it only fades. Closed, it stays in the tree offstage, so the
/// sheet keeps its state.
class _RiseIn extends StatelessWidget {
  const _RiseIn({required this.open, required this.child});
  final bool open;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduced = motionReduced(context);
    return ExcludeFocus(
      excluding: !open,
      child: IgnorePointer(
        ignoring: !open,
        child: MotionToggle(
          shown: open,
          enter: 240,
          exit: 160,
          child: child,
          builder: (_, animation, child) {
            final t = animation.value;
            final reversing = motionReversing(animation);
            final opacity = reduced
                ? MotionCurves.fade.transform(t)
                : reversing
                ? MotionCurves.exit.transform(t)
                : MotionCurves.fade.transform((t / 0.62).clamp(0.0, 1.0));
            final p = reduced || !reversing
                ? MotionCurves.standard.transform(t)
                : MotionCurves.exit.transform(t);
            return Offstage(
              offstage: t == 0 && !open,
              child: Opacity(
                opacity: opacity,
                child: Transform.translate(
                  offset: Offset(0, reduced ? 0 : 24 * (1 - p)),
                  child: child,
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Sits on the video's edge beside the side panel, so folding or unfolding
/// it is a short move from either side.
class _PanelHandle extends StatelessWidget {
  const _PanelHandle({required this.open, required this.onPressed});
  final bool open;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: open ? '收起侧边栏' : '展开侧边栏',
    child: Material(
      color: overlaySurface,
      borderRadius: BorderRadius.horizontal(left: controlBorderRadius.topLeft),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        child: SizedBox(
          width: 24,
          height: 64,
          child: Icon(
            open ? Icons.chevron_right_rounded : Icons.chevron_left_rounded,
            size: 22,
            color: overlayText,
          ),
        ),
      ),
    ),
  );
}
