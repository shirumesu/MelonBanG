import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../ui/core/motion.dart';
import 'art.dart';
import 'colors.dart';
import 'lights.dart';
import 'snow/sprites.dart';

/// [child] with a picture laid over it, which takes no room and no clicks.
class Adorned extends StatelessWidget {
  const Adorned({
    super.key,
    required this.child,
    required this.art,
    required this.width,
    this.left,
    this.top,
    this.turn = 0,
  });
  final Widget child;
  final String art;
  final double width;
  final double? left;
  final double? top;

  /// In radians.
  final double turn;

  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.none,
    children: [
      child,
      Positioned(
        left: left,
        top: top,
        child: Transform.rotate(
          angle: turn,
          child: SkinArt(art, width: width),
        ),
      ),
    ],
  );
}

/// [child] in the middle of a wreath of [size], which takes no room.
class Wreathed extends StatelessWidget {
  const Wreathed({
    super.key,
    required this.child,
    required this.art,
    required this.size,
  });
  final Widget child;
  final String art;
  final double size;

  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.none,
    alignment: Alignment.center,
    children: [
      child,
      Positioned.fill(
        child: OverflowBox(
          maxWidth: size,
          maxHeight: size,
          child: SkinArt(art, width: size),
        ),
      ),
    ],
  );
}

/// A bell in place of the mark that something is done; it swings as it
/// comes in.
class DoneBell extends StatefulWidget {
  const DoneBell({super.key, required this.onRing});
  final VoidCallback onRing;

  @override
  State<DoneBell> createState() => _DoneBellState();
}

class _DoneBellState extends State<DoneBell>
    with SingleTickerProviderStateMixin {
  late final _swing = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1300),
  );
  bool _rung = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_rung) return;
    _rung = true;
    if (!motionReduced(context)) _swing.forward();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onRing();
    });
  }

  @override
  void dispose() {
    _swing.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 18,
    child: OverflowBox(
      maxWidth: 22,
      maxHeight: 24,
      child: AnimatedBuilder(
        animation: _swing,
        child: const SkinArt('bell', width: 22),
        builder: (_, child) {
          final t = _swing.value;
          return Transform.rotate(
            alignment: Alignment.topCenter,
            angle: _swing.isAnimating
                ? .5 * math.exp(-3.2 * t) * math.sin(t * math.pi * 7)
                : 0,
            child: child,
          );
        },
      ),
    ),
  );
}

/// A bulb in place of a show's dot on today's timeline, lit once the show
/// has aired.
class TimelineBulb extends StatelessWidget {
  const TimelineBulb({super.key, required this.lit, required this.seed});
  final bool lit;
  final int seed;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size.square(10),
    painter: _BulbPainter(
      ChristmasColors.of(context),
      ChristmasColors.bulbs[seed % ChristmasColors.bulbs.length],
      lit: lit,
    ),
  );
}

class _BulbPainter extends CustomPainter {
  const _BulbPainter(this.colors, this.color, {required this.lit});
  final ChristmasColors colors;
  final Color color;
  final bool lit;

  @override
  void paint(Canvas canvas, Size size) {
    const scale = 1.25;
    canvas
      ..save()
      ..translate(size.width / 2, size.height / 2 - 5.6 * scale);
    paintBulb(canvas, colors, color, glow: lit ? 1 : 0, size: scale);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_BulbPainter old) =>
      old.colors != colors || old.color != color || old.lit != lit;
}

/// A snow crystal turning in place of the ring that says something is
/// under way.
class CrystalSpinner extends StatefulWidget {
  const CrystalSpinner({super.key, required this.color});
  final Color color;

  @override
  State<CrystalSpinner> createState() => _CrystalSpinnerState();
}

class _CrystalSpinnerState extends State<CrystalSpinner>
    with SingleTickerProviderStateMixin {
  late final _turn = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2400),
  )..repeat();

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: RotationTransition(
      turns: _turn,
      child: CustomPaint(
        size: Size.infinite,
        painter: _CrystalPainter(widget.color),
      ),
    ),
  );
}

class _CrystalPainter extends CustomPainter {
  const _CrystalPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..save()
      ..translate(size.width / 2, size.height / 2);
    final radius = size.shortestSide / 2;
    paintCrystal(
      canvas,
      radius - 1,
      color,
      math.max(1.2, radius * .13),
      radius < 10 ? const [(.55, .32)] : const [(.38, .24), (.66, .28)],
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CrystalPainter old) => old.color != color;
}

/// Has the string of lights chase for as long as it is shown.
class BusyLights extends StatefulWidget {
  const BusyLights({super.key, required this.lights, required this.child});
  final Lights lights;
  final Widget child;

  @override
  State<BusyLights> createState() => _BusyLightsState();
}

class _BusyLightsState extends State<BusyLights> {
  @override
  void initState() {
    super.initState();
    widget.lights.busy(end: false);
  }

  @override
  void dispose() {
    widget.lights.busy(end: true);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
