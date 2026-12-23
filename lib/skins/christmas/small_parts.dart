import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'colors.dart';
import 'snow/sprites.dart';

/// A snow crystal engraved on the plain [knob] of a switch or slider, turning
/// as it moves. White on a dark knob, as on a white switch over the video.
void paintEngraving(Canvas canvas, RRect knob, Color color, double turn) {
  final radius = knob.shortestSide / 2;
  if (radius < 5) return;
  final light = color.computeLuminance() > .4;
  canvas
    ..save()
    ..translate(knob.center.dx, knob.center.dy)
    ..rotate(turn * math.pi);
  paintCrystal(
    canvas,
    radius * .64,
    (light ? ChristmasColors.engraving : const Color(0xffffffff)).withValues(
      alpha: color.a,
    ),
    math.max(.9, radius * .13),
    const [(.55, .38)],
  );
  canvas.restore();
}

/// A candy cane, for progress lines thick enough to show its stripes. They
/// hold on to its head: they walk while there is progress and stand still
/// when it does, and nothing has to be redrawn for them alone.
void paintCane(Canvas canvas, RRect filled) {
  if (filled.width <= 0) return;
  final rect = filled.outerRect;
  canvas
    ..save()
    ..clipRRect(filled)
    ..drawRect(rect, Paint()..color = const Color(0xffffffff));
  final height = rect.height;
  // Thin lines take longer stripes, or they would flicker into dots.
  final band = math.max(6.0, height * .95);
  final lean = height * .8;
  final stripes = Path();
  final first = rect.left - lean - band * 2 + rect.width % (band * 2);
  for (var x = first; x < rect.right; x += band * 2) {
    stripes
      ..moveTo(x, rect.bottom)
      ..lineTo(x + lean, rect.top)
      ..lineTo(x + lean + band, rect.top)
      ..lineTo(x + band, rect.bottom)
      ..close();
  }
  canvas
    ..drawPath(stripes, Paint()..color = ChristmasColors.cane)
    // Round, not flat: light along the top, shade along the foot.
    ..drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x40ffffff), Color(0x00ffffff), Color(0x33500a19)],
        ).createShader(rect),
    )
    ..restore();
}
