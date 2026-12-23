import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'colors.dart';

/// A snowball in place of the plain [knob] of a switch or slider, rolling
/// as it moves. A dark knob, as on a white switch over the video, stays as it
/// is: it would be a lump of coal.
void paintSnowball(Canvas canvas, RRect knob, Color color, double turn) {
  final shown = ((color.computeLuminance() - .3) / .4).clamp(0.0, 1.0);
  if (shown == 0) return;
  final center = knob.center;
  final radius = knob.shortestSide / 2;
  if (radius < 3) return;
  canvas
    ..save()
    ..clipRRect(knob)
    ..drawRRect(
      knob,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-.35, -.45),
          radius: .95,
          colors: [
            const Color(0x00a9c6cf),
            const Color(0x00a9c6cf),
            const Color(0xffa9c6cf).withValues(alpha: .6 * shown),
          ],
          stops: const [0, .5, 1],
        ).createShader(knob.outerRect),
    );
  // Dents in the snow, which show it rolling.
  final dent = Paint()
    ..color = const Color(0xff8fb4c0).withValues(alpha: .24 * shown);
  for (final (angle, out, size) in const [
    (.4, .5, .15),
    (2.3, .42, .2),
    (4.0, .56, .13),
    (5.3, .2, .11),
  ]) {
    final at = angle + turn * math.pi * 2;
    canvas.drawCircle(
      center + Offset(math.cos(at), math.sin(at)) * (radius * out),
      radius * size,
      dent,
    );
  }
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
