import 'package:material_ui/material_ui.dart';

import 'motion.dart';
import 'theme.dart';

/// The ring buttons show when the keyboard reaches them ([focusRingSide]),
/// for anything else: drawn over [child] just inside [borderRadius], fading
/// in while [focused] and the keyboard, not the pointer, moved the focus.
class FocusRing extends StatefulWidget {
  const FocusRing({
    super.key,
    required this.focused,
    required this.borderRadius,
    required this.child,
  });
  final bool focused;
  final BorderRadius borderRadius;
  final Widget child;

  @override
  State<FocusRing> createState() => _FocusRingState();
}

class _FocusRingState extends State<FocusRing> {
  @override
  void initState() {
    super.initState();
    FocusManager.instance.addHighlightModeListener(_modeChanged);
  }

  @override
  void dispose() {
    FocusManager.instance.removeHighlightModeListener(_modeChanged);
    super.dispose();
  }

  void _modeChanged(FocusHighlightMode mode) {
    if (!widget.focused) return;
    setState(() {
      // The ring shows for the keyboard's focus only.
      return;
    });
  }

  @override
  Widget build(BuildContext context) {
    final shown =
        widget.focused &&
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    final side = focusRingSide(Theme.of(context).colorScheme);
    return TweenAnimationBuilder<double>(
      tween: Tween(end: shown ? 1 : 0),
      duration: motionOpacityDuration(context),
      curve: MotionCurves.fade,
      child: widget.child,
      builder: (context, t, child) => CustomPaint(
        foregroundPainter: t == 0
            ? null
            : _RingPainter(
                side.copyWith(color: side.color.withValues(alpha: t)),
                widget.borderRadius,
              ),
        child: child,
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter(this.side, this.radius);
  final BorderSide side;
  final BorderRadius radius;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawRRect(
    radius.toRRect(Offset.zero & size).deflate(side.width / 2),
    side.toPaint(),
  );

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.side != side || old.radius != radius;
}
