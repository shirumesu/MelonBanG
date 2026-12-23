import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../ui/core/motion.dart';
import 'art.dart';
import 'colors.dart';

/// [child] with a small gift at its far end that opens once, throwing up a
/// few ribbons. It takes no room and no clicks.
class Gifted extends StatefulWidget {
  const Gifted({super.key, required this.child, required this.onOpen});
  final Widget child;
  final VoidCallback onOpen;

  @override
  State<Gifted> createState() => _GiftedState();
}

class _GiftedState extends State<Gifted> with SingleTickerProviderStateMixin {
  late final AnimationController _open = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1700),
  );
  final List<_Ribbon> _ribbons = _Ribbon.throwUp(math.Random());
  bool _begun = false;

  static const _width = 26.0;
  static const double _height = _width * 100 / 96;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_begun) return;
    _begun = true;
    if (motionReduced(context)) return;
    _open.forward();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onOpen();
    });
  }

  @override
  void dispose() {
    _open.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.none,
    children: [
      widget.child,
      Positioned(
        right: 2,
        bottom: 2,
        width: _width,
        height: _height,
        child: IgnorePointer(
          child: RepaintBoundary(
            child: CustomPaint(
              painter: _RibbonPainter(_ribbons, _open),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  const SkinArt('gift-box', width: _width),
                  AnimatedBuilder(
                    animation: _open,
                    builder: (_, lid) => _lift(_open.value, lid!),
                    child: const SkinArt('gift-lid', width: _width),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ],
  );

  /// The lid tips back on its right edge, stays up while the ribbons leave,
  /// and falls shut.
  static Widget _lift(double t, Widget lid) {
    final up = switch (t) {
      < .16 => Curves.easeOutBack.transform(t / .16),
      < .5 => 1.0,
      < .68 => 1 - Curves.easeInQuad.transform((t - .5) / .18),
      _ => 0.0,
    };
    return Transform.translate(
      offset: Offset(1.5 * up, -4.5 * up),
      child: Transform.rotate(
        alignment: const Alignment(.8, -.1),
        angle: .42 * up,
        child: lid,
      ),
    );
  }
}

class _Ribbon {
  const _Ribbon({
    required this.across,
    required this.up,
    required this.length,
    required this.turn,
    required this.spin,
    required this.color,
  });

  /// Pixels a second as it leaves the box.
  final double across;
  final double up;
  final double length;
  final double turn;
  final double spin;
  final Color color;

  static const _colors = <Color>[
    ChristmasColors.cane,
    Color(0xffffc044),
    Color(0xff35b98d),
  ];

  static List<_Ribbon> throwUp(math.Random random) {
    double between(double low, double high) =>
        low + (high - low) * random.nextDouble();
    const count = 12;
    return [
      for (var i = 0; i < count; i++)
        _Ribbon(
          // More to the left: the gift stands at the panel's right edge.
          across: -62 + 92 * i / (count - 1) + between(-8, 8),
          up: between(70, 125),
          length: between(4, 6.5),
          turn: between(0, 6),
          spin: between(-5, 5),
          color: _colors[i % _colors.length],
        ),
    ];
  }
}

class _RibbonPainter extends CustomPainter {
  _RibbonPainter(this.ribbons, this.time) : super(repaint: time);
  final List<_Ribbon> ribbons;
  final Animation<double> time;

  /// The box opens before anything leaves it.
  static const _begin = .08;
  static const _seconds = 1.55;
  static const _fall = 95.0;

  @override
  void paint(Canvas canvas, Size size) {
    if (!time.isAnimating || time.value < _begin) return;
    final t = (time.value - _begin) / (1 - _begin);
    final seconds = t * _seconds;
    // Air slows them down, so they flutter rather than drop.
    final flown = (1 - math.exp(-2.2 * seconds)) / 2.2;
    final paint = Paint();
    for (final ribbon in ribbons) {
      final turn = ribbon.turn + ribbon.spin * seconds;
      canvas
        ..save()
        ..translate(
          size.width / 2 + ribbon.across * flown,
          size.height * .4 -
              ribbon.up * flown +
              _fall * (seconds - flown) / 2.2,
        )
        ..rotate(turn)
        ..scale(1, math.cos(turn * 2.4));
      paint.color = ribbon.color.withValues(
        alpha: (1 - (t - .6) / .4).clamp(0.0, 1.0),
      );
      canvas
        ..drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(
              center: Offset.zero,
              width: ribbon.length,
              height: ribbon.length * .42,
            ),
            const Radius.circular(.6),
          ),
          paint,
        )
        ..restore();
    }
  }

  @override
  bool shouldRepaint(_RibbonPainter old) => old.ribbons != ribbons;
}
