import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../ui/core/motion.dart';
import 'colors.dart';
import 'snow/sprites.dart';

/// A round [child] as a glass bauble on a thread, which takes no room of its
/// own. It swings as it comes and whenever the pointer reaches it.
class Bauble extends StatefulWidget {
  const Bauble({super.key, required this.child, required this.onPress});
  final Widget child;
  final VoidCallback onPress;

  @override
  State<Bauble> createState() => _BaubleState();
}

class _BaubleState extends State<Bauble> with SingleTickerProviderStateMixin {
  late final _swing = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1500),
  );
  bool _hung = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_hung) return;
    _hung = true;
    _push();
  }

  void _push() {
    if (motionReduced(context) || _swing.isAnimating) return;
    _swing.forward(from: 0);
  }

  @override
  void dispose() {
    _swing.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (_) => widget.onPress(),
    child: MouseRegion(
      opaque: false,
      onEnter: (_) => _push(),
      child: AnimatedBuilder(
        animation: _swing,
        child: RepaintBoundary(
          child: CustomPaint(
            foregroundPainter: _BaublePainter(ChristmasColors.of(context)),
            child: widget.child,
          ),
        ),
        builder: (_, child) {
          final t = _swing.value;
          return Transform.rotate(
            alignment: Alignment.topCenter,
            origin: const Offset(0, -_BaublePainter.drop),
            angle: _swing.isAnimating
                ? .16 * math.exp(-3 * t) * math.sin(t * math.pi * 5)
                : 0,
            child: child,
          );
        },
      ),
    ),
  );
}

/// The thread, the cap, and what makes the button under it glass: a green
/// rim, frost along its foot and a light on its shoulder. The middle is left
/// to the arrow.
class _BaublePainter extends CustomPainter {
  const _BaublePainter(this.colors);
  final ChristmasColors colors;

  /// From the ball's top up to where the thread hangs from.
  static const drop = 24.0;

  /// The crystals along its foot: where, as shares of its size, and how large.
  static const _frost = [(.5, .93, 6.0), (.22, .8, 4.2), (.79, .79, 4.6)];

  @override
  void paint(Canvas canvas, Size size) {
    _paintGlass(canvas, Offset.zero & size);
    _paintHanger(canvas, size.width / 2);
  }

  void _paintGlass(Canvas canvas, Rect ball) {
    canvas
      ..save()
      ..clipRRect(
        RRect.fromRectAndRadius(ball, Radius.circular(ball.width / 2)),
      )
      ..drawRect(
        ball,
        Paint()
          ..shader = RadialGradient(
            center: const Alignment(-.2, -.3),
            radius: .72,
            colors: [
              ChristmasColors.glass.withValues(alpha: 0),
              ChristmasColors.glass.withValues(alpha: .12),
              ChristmasColors.glass.withValues(alpha: .62),
            ],
            stops: const [.45, .72, 1],
          ).createShader(ball),
      );
    for (final (x, y, radius) in _frost) {
      canvas
        ..save()
        ..translate(ball.width * x, ball.height * y);
      paintCrystal(
        canvas,
        radius,
        colors.snow.withValues(alpha: .85),
        .9,
        const [(.55, .38)],
      );
      canvas.restore();
    }
    canvas
      ..restore()
      ..drawArc(
        ball.deflate(4.5),
        math.pi * 1.08,
        math.pi * .3,
        false,
        Paint()
          ..color = const Color(0xccffffff)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round,
      );
  }

  /// The thread, which comes out of nothing, the ring and the cap, at
  /// [middle].
  void _paintHanger(Canvas canvas, double middle) {
    final cap = RRect.fromLTRBR(
      middle - 6,
      -4,
      middle + 6,
      2.5,
      const Radius.circular(1.8),
    );
    canvas
      ..drawLine(
        Offset(middle, -drop),
        Offset(middle, -8),
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [colors.wire.withValues(alpha: 0), colors.wire],
          ).createShader(Rect.fromLTRB(middle - 1, -drop, middle + 1, -8))
          ..strokeWidth = 1,
      )
      ..drawCircle(
        Offset(middle, -6),
        2.6,
        Paint()
          ..color = ChristmasColors.gold
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3,
      )
      ..drawRRect(
        cap,
        Paint()
          ..shader = const LinearGradient(
            colors: [
              Color(0xffb8842a),
              Color(0xffffe3a0),
              ChristmasColors.gold,
              Color(0xffa87322),
            ],
            stops: [0, .32, .6, 1],
          ).createShader(cap.outerRect),
      );
  }

  @override
  bool shouldRepaint(_BaublePainter old) => old.colors != colors;
}
