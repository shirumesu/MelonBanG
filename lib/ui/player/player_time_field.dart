import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/motion.dart';
import '../core/overlay_glass.dart';
import '../core/theme.dart';
import 'player_progress_bar.dart';

/// The position over the duration. Hovering lights it up; a click turns the
/// position into a field where a typed time and Enter jump there. Escape or
/// a click elsewhere leaves it as it was.
class PlayerTimeField extends StatefulWidget {
  const PlayerTimeField({
    super.key,
    required this.position,
    required this.duration,
    required this.onJump,
    required this.onFeedback,
    required this.onDone,
  });
  final double position;
  final double duration;
  final ValueChanged<double> onJump;
  final ValueChanged<String> onFeedback;

  /// Gives the keys back to the video after a click elsewhere.
  final VoidCallback onDone;

  @override
  State<PlayerTimeField> createState() => _PlayerTimeFieldState();
}

class _PlayerTimeFieldState extends State<PlayerTimeField> {
  final input = TextEditingController();
  late final focus = FocusNode()..addListener(focusChanged);
  bool hovered = false;
  bool editing = false;

  bool get enabled => widget.duration > 0;

  @override
  void dispose() {
    focus
      ..removeListener(focusChanged)
      ..dispose();
    input.dispose();
    super.dispose();
  }

  void focusChanged() {
    if (!focus.hasFocus && editing) setState(() => editing = false);
  }

  void edit() {
    final text = formatTime(widget.position);
    input.value = TextEditingValue(
      text: text,
      selection: TextSelection(baseOffset: 0, extentOffset: text.length),
    );
    setState(() => editing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && editing) focus.requestFocus();
    });
  }

  void submit(String text) {
    final seconds = parseTime(text);
    if (seconds == null) {
      widget.onFeedback('时间写成 12:34、12.34 或 1:02:03');
      focus.requestFocus();
      return;
    }
    setState(() => editing = false);
    widget.onJump(seconds.clamp(0, widget.duration).toDouble());
  }

  @override
  Widget build(BuildContext context) {
    const style = TextStyle(
      fontSize: FontSize.small,
      fontFeatures: [FontFeature.tabularFigures()],
    );
    final total = Text(
      ' / ${formatTime(widget.duration)}',
      style: style.copyWith(color: overlayMuted),
    );
    if (editing) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(width: 72, child: field(style)),
          total,
        ],
      );
    }
    final lit = hovered && enabled;
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.text : MouseCursor.defer,
      onEnter: (_) => setState(() => hovered = true),
      onExit: (_) => setState(() => hovered = false),
      child: Tooltip(
        message: enabled ? '输入时间跳转' : '',
        child: GestureDetector(
          onTap: enabled ? edit : null,
          child: AnimatedScale(
            scale: lit ? 1.06 : 1,
            duration: motionDuration(context, 160),
            curve: MotionCurves.standard,
            child: AnimatedContainer(
              duration: motionDuration(context, 160),
              curve: MotionCurves.fade,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: lit ? Colors.white12 : Colors.transparent,
                borderRadius: badgeBorderRadius,
              ),
              child: AnimatedDefaultTextStyle(
                duration: motionDuration(context, 160),
                // Replaces the inherited style, so it starts from it.
                style: DefaultTextStyle.of(context).style
                    .merge(style)
                    .copyWith(color: lit ? Colors.white : overlayMuted),
                child: Text(
                  '${formatTime(widget.position)} / '
                  '${formatTime(widget.duration)}',
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget field(TextStyle style) => TextField(
    controller: input,
    focusNode: focus,
    style: style.copyWith(color: Colors.white),
    textAlign: TextAlign.center,
    cursorColor: Colors.white,
    cursorWidth: 1.5,
    inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[\d:：.。．]'))],
    decoration: const InputDecoration(
      isDense: true,
      filled: true,
      fillColor: overlayFillActive,
      contentPadding: EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      border: OutlineInputBorder(
        borderRadius: badgeBorderRadius,
        borderSide: BorderSide.none,
      ),
    ),
    onSubmitted: submit,
    onTapOutside: (_) {
      focus.unfocus();
      widget.onDone();
    },
  );
}
