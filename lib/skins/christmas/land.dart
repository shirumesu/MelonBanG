import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'colors.dart';

/// The ends and the handles of a curve, as shares of the land's height.
typedef _Heights = (double, double, double, double);

/// Two snowy slopes, the far one wooded, under a pale sky that fades out
/// upward.
class LandPainter extends CustomPainter {
  const LandPainter(
    this.colors, {
    this.tall = 190,
    this.sky = true,
    this.lamp,
    this.fades = false,
  });
  final ChristmasColors colors;

  /// As tall as the land gets, whatever the room above it.
  final double tall;
  final bool sky;

  /// How far from the right a lit fir stands on it, null for none.
  final double? lamp;

  /// Fades out toward the right as well, where the sidebar runs on.
  final bool fades;

  @override
  void paint(Canvas canvas, Size size) {
    final width = size.width;
    final bounds = Offset.zero & size;
    canvas.saveLayer(bounds, Paint());
    if (sky) canvas.drawRect(bounds, Paint()..color = colors.sky);
    canvas.translate(0, size.height - tall);
    if (sky) _glow(canvas, Offset(width * .34, tall * .3), 92, colors.moon);
    const far = (.6, .4, .68, .46);
    _wood(
      canvas,
      width,
      far,
      count: 17,
      height: (.09, .18),
      color: colors.farFir,
    );
    canvas.drawPath(_slope(width, far), Paint()..color = colors.farHill);
    const near = (.76, .66, .82, .7);
    _wood(
      canvas,
      width,
      near,
      count: 6,
      height: (.17, .3),
      color: colors.nearFir,
    );
    canvas.drawPath(_slope(width, near), Paint()..color = colors.nearHill);
    // What the fir's lights throw on the snow.
    if (lamp case final lamp?) {
      _glow(canvas, Offset(width - lamp, tall - 40), 74, colors.lamplight);
    }
    canvas.translate(0, tall - size.height);
    if (sky) _fade(canvas, bounds, const [0, 1, 1, 0], const [0, .16, .4, .95]);
    if (fades) {
      _fade(canvas, bounds, const [1, 1, 0], const [0, .8, 1], across: true);
    }
    canvas.restore();
  }

  void _glow(Canvas canvas, Offset center, double radius, Color color) {
    final rect = Rect.fromCircle(center: center, radius: radius);
    canvas.drawOval(
      rect,
      Paint()
        ..shader = RadialGradient(
          colors: [
            color,
            color.withValues(alpha: color.a * .35),
            color.withValues(alpha: 0),
          ],
          stops: const [0, .45, 1],
        ).createShader(rect),
    );
  }

  /// Firs of all sizes along the top of a slope, the same every time. Their
  /// [height] is a share of [tall].
  void _wood(
    Canvas canvas,
    double width,
    _Heights slope, {
    required int count,
    required (double, double) height,
    required Color color,
  }) {
    final random = math.Random(count);
    final step = 1.06 / count;
    for (var i = 0; i < count; i++) {
      final along = (i + random.nextDouble() * .7) * step - .02;
      // Clearings, or it reads as a fence.
      if (random.nextDouble() < .16) continue;
      final share =
          height.$1 +
          (height.$2 - height.$1) * math.pow(random.nextDouble(), 1.4);
      _fir(
        canvas,
        Offset(width * along, tall * (_heightAt(slope, along) + .02)),
        tall * share,
        color,
      );
    }
  }

  /// How low a slope is at [along] of its width.
  static double _heightAt(_Heights heights, double along) {
    final (start, first, second, end) = heights;
    final left = 1 - along;
    return left * left * left * start +
        3 * left * left * along * first +
        3 * left * along * along * second +
        along * along * along * end;
  }

  /// The ground under a curve through these heights, as shares of [tall].
  Path _slope(double width, _Heights heights) {
    final (start, first, second, end) = heights;
    return Path()
      ..moveTo(0, tall * start)
      ..cubicTo(
        width / 3,
        tall * first,
        width * 2 / 3,
        tall * second,
        width,
        tall * end,
      )
      ..lineTo(width, tall)
      ..lineTo(0, tall)
      ..close();
  }

  /// Leaves [alphas] of what is drawn at each of [stops], from the foot up
  /// or [across] from the left.
  void _fade(
    Canvas canvas,
    Rect bounds,
    List<double> alphas,
    List<double> stops, {
    bool across = false,
  }) => canvas.drawRect(
    bounds,
    Paint()
      ..blendMode = BlendMode.dstIn
      ..shader = LinearGradient(
        begin: across ? Alignment.centerLeft : Alignment.bottomCenter,
        end: across ? Alignment.centerRight : Alignment.topCenter,
        colors: [for (final a in alphas) Color.fromRGBO(0, 0, 0, a)],
        stops: stops,
      ).createShader(bounds),
  );

  /// A fir in outline, three tiers standing on [foot].
  void _fir(Canvas canvas, Offset foot, double height, Color color) {
    final path = Path();
    for (final (top, bottom, half) in const [
      (1.0, .56, .17),
      (.76, .3, .24),
      (.5, .04, .31),
    ]) {
      final wide = half * height;
      final low = foot.dy - bottom * height;
      path
        ..moveTo(foot.dx, foot.dy - top * height)
        ..quadraticBezierTo(
          foot.dx + wide * .4,
          low - height * .16,
          foot.dx + wide,
          low,
        )
        ..quadraticBezierTo(foot.dx, low + height * .07, foot.dx - wide, low)
        ..quadraticBezierTo(
          foot.dx - wide * .4,
          low - height * .16,
          foot.dx,
          foot.dy - top * height,
        );
    }
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(LandPainter old) =>
      old.colors != colors ||
      old.tall != tall ||
      old.sky != sky ||
      old.lamp != lamp ||
      old.fades != fades;
}
