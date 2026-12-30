import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_log.dart';
import '../../domain/danmaku.dart';
import '../../features/danmaku/danmaku_preferences.dart';
import '../../features/playback/playback.dart';
import '../core/motion.dart';
import '../core/overlay_glass.dart';
import '../core/selection_controls.dart';
import '../core/theme.dart';
import 'player_popovers.dart';

/// The comment field: its look on the left, sending on the right. Enter
/// sends, an empty Enter or Escape gives the keys back to the video.
class DanmakuComposer extends StatefulWidget {
  const DanmakuComposer({
    super.key,
    required this.playback,
    required this.draft,
    required this.focusNode,
    required this.onPopupChanged,
    required this.onFeedback,
    required this.onSent,
    required this.onDone,
    required this.hint,
    this.compact = false,
  });
  final Playback playback;
  final TextEditingController draft;
  final FocusNode focusNode;
  final ValueChanged<bool> onPopupChanged;
  final ValueChanged<String> onFeedback;

  /// The text that went out, which can be after this has gone.
  final ValueChanged<String> onSent;
  final VoidCallback onDone;

  /// The empty field's line while it can send.
  final String hint;

  /// The small window's: the field and sending only, the look kept as set
  /// in the full window.
  final bool compact;

  /// The narrowest it is shown at; the field keeps about eight characters.
  static const minWidth = 220.0;

  /// The narrowest the [compact] one is shown at, about six characters.
  static const compactMinWidth = 136.0;

  @override
  State<DanmakuComposer> createState() => _DanmakuComposerState();
}

class _DanmakuComposerState extends State<DanmakuComposer> {
  /// The session whose comment is still going out: it holds up the next one
  /// of its episode only.
  String? _sendingFor;
  bool get _sending =>
      _sendingFor != null && _sendingFor == widget.playback.session?.id;

  /// Counts down the wait between comments.
  Timer? _tick;

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  /// Whole seconds until the next comment may go.
  int get _wait {
    final after = widget.playback.danmaku.sendAfter;
    if (after == null) return 0;
    final left = after.difference(DateTime.now()).inMilliseconds;
    return left <= 0 ? 0 : (left / 1000).ceil();
  }

  void _countDown() {
    _tick?.cancel();
    if (_wait == 0) return;
    _tick = Timer.periodic(const Duration(milliseconds: 250), (timer) {
      setState(() {
        // Refresh the remaining cooldown countdown.
        return;
      });
      if (_wait == 0) timer.cancel();
    });
  }

  Future<void> _send() async {
    final text = widget.draft.text.trim();
    if (text.isEmpty) {
      widget.onDone();
      return;
    }
    if (_wait case final wait when wait > 0) {
      widget.onFeedback('$wait 秒后才能再发送');
      return;
    }
    if (_sending) return;
    final session = widget.playback.session?.id;
    setState(() => _sendingFor = session);
    final player = widget.playback.player;
    final sent = widget.draft.text;
    try {
      await widget.playback.danmaku.send(
        player.state.position.inMilliseconds / 1000,
        text,
      );
      widget.onSent(sent);
    } on Object catch (e) {
      final reason = appLog.failed('发送弹幕', e);
      widget.onFeedback(e is StateError ? reason : '弹幕发送失败：$reason');
    } finally {
      if (mounted && _sendingFor == session) {
        setState(() => _sendingFor = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final danmaku = widget.playback.danmaku;
    final blocked = danmaku.sendBlocked;
    final wait = _wait;
    // The wait can come from sending or from the quota read when a source
    // loads; either way it counts down here.
    if (wait > 0 && !(_tick?.isActive ?? false)) _countDown();
    return ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: widget.compact
            ? DanmakuComposer.compactMinWidth
            : DanmakuComposer.minWidth,
        maxWidth: 400,
      ),
      child: ListenableBuilder(
        listenable: Listenable.merge([widget.focusNode, widget.draft]),
        builder: (context, _) {
          final focused = widget.focusNode.hasFocus;
          final sendable =
              blocked == null &&
              !_sending &&
              wait == 0 &&
              widget.draft.text.trim().isNotEmpty;
          return AnimatedContainer(
            duration: motionDuration(context, 160),
            height: 34,
            decoration: BoxDecoration(
              color: focused ? overlayFillActive : overlayFill,
              borderRadius: pillBorderRadius,
              border: Border.all(color: focused ? overlayOutline : overlayWash),
            ),
            child: Row(
              children: [
                if (widget.compact)
                  const SizedBox(width: Gap.md)
                else ...[
                  _SendStyleMenu(
                    preferences: danmaku.preferences,
                    onPopupChanged: widget.onPopupChanged,
                  ),
                  Container(width: 1, height: 16, color: overlayWash),
                  const SizedBox(width: Gap.sm),
                ],
                Expanded(
                  child: _DraftField(
                    draft: widget.draft,
                    focusNode: widget.focusNode,
                    blocked: blocked,
                    hint: widget.hint,
                    onSubmitted: () => unawaited(_send()),
                  ),
                ),
                _SendButton(
                  message:
                      blocked ??
                      (_sending
                          ? '正在发送…'
                          : wait > 0
                          ? '$wait 秒后才能再发送'
                          : '发送 (Enter)'),
                  wait: wait,
                  sending: _sending,
                  onSend: sendable ? () => unawaited(_send()) : null,
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _DraftField extends StatelessWidget {
  const _DraftField({
    required this.draft,
    required this.focusNode,
    required this.blocked,
    required this.hint,
    required this.onSubmitted,
  });
  final TextEditingController draft;
  final FocusNode focusNode;

  /// Why it cannot send, shown in place of [hint].
  final String? blocked;
  final String hint;
  final VoidCallback onSubmitted;

  @override
  Widget build(BuildContext context) => TextField(
    controller: draft,
    focusNode: focusNode,
    enabled: blocked == null,
    textInputAction: TextInputAction.send,
    inputFormatters: [LengthLimitingTextInputFormatter(100)],
    onSubmitted: (_) => onSubmitted(),
    cursorColor: overlayText,
    cursorHeight: 15,
    style: const TextStyle(fontSize: FontSize.body, color: overlayText),
    // The theme's outlines would draw a box inside the pill.
    decoration: InputDecoration(
      isCollapsed: true,
      filled: false,
      border: InputBorder.none,
      enabledBorder: InputBorder.none,
      focusedBorder: InputBorder.none,
      disabledBorder: InputBorder.none,
      contentPadding: const EdgeInsets.symmetric(vertical: Gap.sm),
      hintText: blocked ?? hint,
      hintMaxLines: 1,
      hintStyle: const TextStyle(
        fontSize: FontSize.body,
        color: overlayHint,
        overflow: TextOverflow.ellipsis,
      ),
    ),
  );
}

/// Sends while [onSend] is set; during a [wait] it counts the seconds left,
/// and a send that takes a moment spins in its place.
class _SendButton extends StatelessWidget {
  const _SendButton({
    required this.message,
    required this.wait,
    required this.sending,
    required this.onSend,
  });
  final String message;
  final int wait;
  final bool sending;
  final VoidCallback? onSend;

  @override
  Widget build(BuildContext context) {
    final sendable = onSend != null;
    return Padding(
      padding: const EdgeInsets.all(3),
      child: Tooltip(
        message: message,
        child: Material(
          color: sendable ? overlayText : Colors.transparent,
          shape: const StadiumBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onSend,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 34, minHeight: 26),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Gap.sm),
                child: Center(
                  widthFactor: 1,
                  child: wait > 0
                      ? Text(
                          '$wait 秒',
                          style: const TextStyle(
                            fontSize: FontSize.small,
                            color: overlayMuted,
                            fontFeatures: tabularFigures,
                          ),
                        )
                      : DelayedBusy(
                          busy: sending,
                          builder: (context, spinning) => spinning
                              ? const BusyIndicator(
                                  size: 14,
                                  color: overlayMuted,
                                )
                              : Icon(
                                  Icons.send_rounded,
                                  size: IconSize.small,
                                  color: sendable
                                      ? overlayInk
                                      : overlayDisabled,
                                ),
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// How a sent comment looks: where it runs and its colour. The A shows the
/// colour chosen.
class _SendStyleMenu extends StatelessWidget {
  const _SendStyleMenu({
    required this.preferences,
    required this.onPopupChanged,
  });
  final DanmakuPreferences preferences;
  final ValueChanged<bool> onPopupChanged;

  /// Bilibili's palette for sending.
  static const colors = [
    0xfe0302, 0xff7204, 0xffaa02, 0xffd302, 0xffff00, 0xa0ee00, 0x00cd00, //
    0x019899, 0x4266be, 0x89d5ff, 0xcc0273, 0x222222, 0x9b9b9b, 0xffffff,
  ];
  static const Map<DanmakuMode, String> modes = {
    DanmakuMode.scroll: '滚动',
    DanmakuMode.top: '顶部',
    DanmakuMode.bottom: '底部',
  };

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: preferences.sendStyle,
    builder: (context, style, _) => HoverPopover(
      onPopupChanged: onPopupChanged,
      anchor: (popover) => Material(
        type: MaterialType.transparency,
        child: InkWell(
          customBorder: const CircleBorder(),
          overlayColor: const WidgetStatePropertyAll(overlayWash),
          onTap: popover.toggle,
          child: SizedBox(
            width: 36,
            height: ControlHeight.small,
            child: Center(
              child: Text(
                'A',
                style: TextStyle(
                  fontSize: FontSize.emphasis,
                  fontWeight: FontWeight.w700,
                  color: Color(0xff000000 | style.color),
                  shadows: const [Shadow(blurRadius: 3)],
                ),
              ),
            ),
          ),
        ),
      ),
      popover: (popover) =>
          _SendStylePicker(preferences: preferences, style: style),
    ),
  );
}

class _SendStylePicker extends StatelessWidget {
  const _SendStylePicker({required this.preferences, required this.style});
  final DanmakuPreferences preferences;
  final ({DanmakuMode mode, int color}) style;

  @override
  Widget build(BuildContext context) {
    const modes = _SendStyleMenu.modes;
    return Padding(
      padding: const EdgeInsets.all(Gap.md),
      child: SizedBox(
        width: 7 * 26 + 6 * Gap.sm,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            MelonSegmentedControl<DanmakuMode>(
              dense: true,
              options: modes,
              value: style.mode,
              onChanged: (mode) => preferences.sendStyle.value = (
                mode: mode,
                color: style.color,
              ),
            ),
            const SizedBox(height: Gap.md),
            Wrap(
              spacing: Gap.sm,
              runSpacing: Gap.sm,
              children: [
                for (final color in _SendStyleMenu.colors)
                  _ColorSwatch(
                    color: color,
                    selected: color == style.color,
                    onTap: () => preferences.sendStyle.value = (
                      mode: style.mode,
                      color: color,
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ColorSwatch extends StatelessWidget {
  const _ColorSwatch({
    required this.color,
    required this.selected,
    required this.onTap,
  });
  final int color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    selected: selected,
    label: '#${color.toRadixString(16).padLeft(6, '0')}',
    child: InkWell(
      borderRadius: badgeBorderRadius,
      onTap: onTap,
      child: Container(
        width: 26,
        height: 26,
        decoration: BoxDecoration(
          color: Color(0xff000000 | color),
          borderRadius: badgeBorderRadius,
          border: Border.all(
            color: selected ? overlayText : overlayTrack,
            width: selected ? 2 : 1,
          ),
        ),
      ),
    ),
  );
}
