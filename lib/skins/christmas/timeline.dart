import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'colors.dart';
import 'lights.dart';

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

/// A string of small lights wound round a stretch of the line down today's
/// timeline, [lit] where the time has passed. Every stretch starts and ends
/// on the line, so those of the rows join into one string.
class RailGarland extends StatelessWidget {
  const RailGarland({
    super.key,
    required this.lit,
    required this.seed,
    required this.child,
  });
  final bool lit;
  final int seed;

  /// The line itself, which the string goes behind and in front of.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = ChristmasColors.of(context);
    return CustomPaint(
      painter: _GarlandPainter(colors, seed, lit: lit, front: false),
      foregroundPainter: _GarlandPainter(colors, seed, lit: lit, front: true),
      child: child,
    );
  }
}

/// The part of the string [front] of the line, bulbs included, or the part
/// behind it.
class _GarlandPainter extends CustomPainter {
  const _GarlandPainter(
    this.colors,
    this.seed, {
    required this.lit,
    required this.front,
  });
  final ChristmasColors colors;
  final int seed;
  final bool lit;
  final bool front;

  /// How far out it swings, and about how long one swing is.
  static const _swing = 5.5;
  static const _length = 16.0;

  @override
  void paint(Canvas canvas, Size size) {
    // A short stretch has one swing, to the side the next one leaves free.
    final swings = size.height < _length * 1.5
        ? 1
        : (size.height / _length / 2).round() * 2;
    final step = size.height / swings;
    final middle = size.width / 2;
    final wire = Paint()
      ..color = colors.wire
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < swings; i++) {
      final side = (swings == 1 ? seed.isEven : i.isEven) ? 1.0 : -1.0;
      final top = i * step;
      final out = middle + side * _swing;
      // Out in front of the line, and back round behind it.
      final path = Path();
      if (front) {
        path
          ..moveTo(middle - side * 1.6, top - 1)
          ..cubicTo(
            middle + side * _swing * .7,
            top + step * .08,
            out + side * .6,
            top + step * .3,
            out,
            top + step * .52,
          );
      } else {
        path
          ..moveTo(out, top + step * .52)
          ..quadraticBezierTo(
            out - side * .6,
            top + step * .85,
            middle,
            top + step,
          );
      }
      canvas.drawPath(path, wire);
      if (front && _bears(i, swings)) {
        _paintBulb(canvas, Offset(out, top + step * .5), side, i);
      }
    }
  }

  /// Not beside the row's own bulb, at the end the two halves share.
  bool _bears(int swing, int swings) =>
      swings > 1 && (seed.isEven ? swing < swings - 1 : swing > 0);

  void _paintBulb(Canvas canvas, Offset at, double side, int swing) {
    final color = ChristmasColors
        .bulbs[(seed * 2 + swing + 1) % ChristmasColors.bulbs.length];
    canvas
      ..save()
      ..translate(at.dx, at.dy)
      // Away from the line, a little downward.
      ..rotate(-side * math.pi * .36);
    paintBulb(canvas, colors, color, glow: lit ? .8 : 0, size: .55);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GarlandPainter old) =>
      old.colors != colors || old.seed != seed || old.lit != lit;
}
