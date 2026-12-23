import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// A fern of frost: where on the pane it starts, from (0, 0) to (1, 1),
/// which way it grows and how far.
typedef Fern = ({Alignment from, double angle, double length});

/// Ferns crowding the top or left [edge] of a pane, from [start] of the way
/// along it: up to [length] long, and shorter the farther from the top left
/// corner.
List<Fern> frostAlong(Axis edge, {required double length, double start = 0}) {
  const count = 9;
  // The same frost every time it is drawn.
  final random = math.Random(5 + edge.index);
  double about(double value, double by) =>
      value + (random.nextDouble() - .5) * 2 * by;
  return [
    for (var i = 0; i < count; i++)
      (
        from: switch (edge) {
          Axis.horizontal => Alignment(-1 + start * 2 + i * .2, -1),
          Axis.vertical => Alignment(-1, -1 + start * 2 + i * .2),
        },
        // In from the edge, leaning away from the corner.
        angle: about(math.pi * (edge == Axis.horizontal ? .4 : .1), .3),
        length: length * about(1 - i / count * .86, .15),
      ),
  ];
}

/// Ferns of frost growing in from the edges of a pane.
class FrostPainter extends CustomPainter {
  const FrostPainter({required this.ferns, required this.color});
  final List<Fern> ferns;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final frost = _Frost(canvas, color);
    for (final fern in ferns) {
      frost.grow(
        fern.from.alongSize(size),
        fern.angle,
        fern.length,
        width: 1.5,
        order: 2,
      );
    }
  }

  @override
  bool shouldRepaint(FrostPainter old) =>
      old.color != color || !listEquals(old.ferns, ferns);
}

class _Frost {
  _Frost(this.canvas, this.color);
  final Canvas canvas;
  final Color color;

  /// The same frost every time it is drawn.
  final _random = math.Random(11);

  static const _joint = 8.0;

  /// A stem with side stems at 60°, as ice grows, each bearing [order] - 1
  /// more of its own; thinner and fainter toward the tips.
  void grow(
    Offset from,
    double angle,
    double length, {
    required double width,
    required int order,
  }) {
    final stem = order > 0;
    final joints = stem ? (length / _joint).ceil() : 1;
    final step = stem ? _joint : length;
    var at = from;
    var heading = angle;
    for (var i = 0; i < joints; i++) {
      final along = i / joints;
      final next = at + Offset(math.cos(heading), math.sin(heading)) * step;
      canvas.drawLine(
        at,
        next,
        Paint()
          ..color = color.withValues(
            alpha: color.a * (order == 2 ? 1 - along * .55 : .8),
          )
          ..strokeWidth = width * (1 - along * .6)
          ..strokeCap = StrokeCap.round,
      );
      if (stem && i > 0 && (order == 1 || i.isEven)) {
        for (final side in const [-1, 1]) {
          grow(
            next,
            heading + side * math.pi / 3,
            order == 2
                ? (length - i * _joint) *
                      .34 *
                      (.85 + _random.nextDouble() * .3)
                : 3.2 + _random.nextDouble() * 1.8,
            width: width * .66,
            order: order - 1,
          );
        }
      }
      at = next;
      heading += (_random.nextDouble() - .5) * .06;
    }
  }
}
