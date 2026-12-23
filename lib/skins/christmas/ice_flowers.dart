import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// A snow crystal on the glass: where its middle is, how far its arms reach,
/// how it is turned and how strongly it shows.
typedef IceFlower = ({Offset at, double radius, double turn, double strength});

/// Snow crystals frozen to a pane, each with six arms that branch at 60° as
/// ice does. Offsets are from the pane's top left corner.
class IceFlowersPainter extends CustomPainter {
  const IceFlowersPainter({required this.flowers, required this.color});
  final List<IceFlower> flowers;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    for (final (index, flower) in flowers.indexed) {
      canvas
        ..save()
        ..translate(flower.at.dx, flower.at.dy)
        ..rotate(flower.turn);
      _grow(
        canvas,
        flower.radius,
        color.withValues(alpha: color.a * flower.strength),
        // The same crystal every time it is drawn.
        math.Random(index * 7 + 3),
      );
      canvas.restore();
    }
  }

  /// One arm is made up, the other five are its copies.
  static void _grow(Canvas canvas, double radius, Color color, math.Random r) {
    final branches = (radius / 4.5).round().clamp(2, 7);
    final widest = .3 + r.nextDouble() * .25;
    final arm = Path()
      ..moveTo(0, -radius * .1)
      ..lineTo(0, -radius);
    final twigs = Path();
    for (var i = 0; i < branches; i++) {
      final along = .24 + .68 * i / (branches - 1);
      // Longest where the crystal grew best, short toward its tip.
      final length =
          radius *
          (.36 *
                  (1 - ((along - widest).abs() / .75)) *
                  (.8 + r.nextDouble() * .3))
              .clamp(.07, .4);
      for (final side in const [-1.0, 1.0]) {
        _twig(twigs, Offset(0, -radius * along), side, length);
      }
    }
    final hub = Path();
    for (var i = 0; i < 6; i++) {
      final at = Offset.fromDirection(i * math.pi / 3, radius * .15);
      i == 0 ? hub.moveTo(at.dx, at.dy) : hub.lineTo(at.dx, at.dy);
    }
    hub.close();

    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = color;
    final thick = (radius * .055).clamp(.7, 1.6);
    canvas.drawPath(hub, paint..strokeWidth = thick * .8);
    for (var i = 0; i < 6; i++) {
      canvas
        ..drawPath(arm, paint..strokeWidth = thick)
        ..drawPath(twigs, paint..strokeWidth = thick * .68)
        ..rotate(math.pi / 3);
    }
  }

  /// A side branch at 60° to its arm; a long one bears two of its own.
  static void _twig(Path path, Offset foot, double side, double length) {
    const lean = math.pi / 3;
    final way = Offset(math.sin(lean) * side, -math.cos(lean));
    final tip = foot + way * length;
    path
      ..moveTo(foot.dx, foot.dy)
      ..lineTo(tip.dx, tip.dy);
    if (length < 6) return;
    final knee = foot + way * (length * .55);
    final small = length * .34;
    path
      // Along the arm, and out at 60° to the branch on its other side.
      ..moveTo(knee.dx, knee.dy)
      ..relativeLineTo(0, -small)
      ..moveTo(knee.dx, knee.dy)
      ..relativeLineTo(
        math.sin(lean * 2) * side * small,
        -math.cos(lean * 2) * small,
      );
  }

  @override
  bool shouldRepaint(IceFlowersPainter old) =>
      old.color != color || !listEquals(old.flowers, flowers);
}
