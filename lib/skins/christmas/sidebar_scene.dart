import 'package:material_ui/material_ui.dart';

import '../../ui/core/theme.dart';
import 'art.dart';
import 'baked.dart';
import 'clock.dart';
import 'colors.dart';
import 'frost.dart';
import 'mist.dart';
import 'snow/drift.dart';
import 'snow/flake.dart';

/// What is outside the window in the sidebar's empty middle: a fir in the
/// snow with others in the distance, behind glass with frost on it.
class SidebarScene extends StatelessWidget {
  const SidebarScene({
    super.key,
    required this.clock,
    required this.weather,
    required this.snow,
    required this.mist,
  });
  final SkinClock clock;
  final Weather weather;
  final bool snow;
  final bool mist;

  /// Below this there is no room for it.
  static const _least = 170.0;

  /// At this height the ferns are as long as they get.
  static const _tall = 320.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.maxHeight < _least) return const SizedBox.expand();
      final colors = ChristmasColors.of(context);
      final fit = (constraints.maxHeight / _tall).clamp(.55, 1.0);
      return Stack(
        clipBehavior: Clip.none,
        children: [
          // Out to the sidebar's own edges, past its padding.
          Positioned(
            left: -Gap.md,
            right: -Gap.md,
            top: Gap.sm,
            bottom: 0,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Baked(_LandPainter(colors)),
                if (snow) Drift(clock: clock, weather: weather, room: 3000),
                const Positioned(
                  right: 38,
                  bottom: 22,
                  child: SkinArt('fir', width: 92),
                ),
                if (mist)
                  MistPane(
                    clock: clock,
                    shape: MistShape.window,
                    color: colors.mist,
                  ),
                // From the sill up along the glass.
                Transform.flip(
                  flipY: true,
                  child: Baked(
                    FrostPainter(
                      color: colors.frost,
                      ferns: frostAlong(
                        Axis.vertical,
                        start: .16,
                        length: 74 * fit,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    },
  );
}

/// Two snowy slopes with firs on them under a pale sky. It has no frame, so
/// it fades out on every side the sidebar goes on.
class _LandPainter extends CustomPainter {
  const _LandPainter(this.colors);
  final ChristmasColors colors;

  /// As tall as the land gets, whatever the room above it.
  static const _tall = 190.0;

  @override
  void paint(Canvas canvas, Size size) {
    final width = size.width;
    final bounds = Offset.zero & size;
    canvas
      ..saveLayer(bounds, Paint())
      ..drawRect(bounds, Paint()..color = colors.sky)
      ..save()
      ..translate(0, size.height - _tall)
      ..drawPath(
        _slope(width, (.62, .44, .7, .5)),
        Paint()..color = colors.farHill,
      );
    for (final (x, foot, tall) in const [
      (.1, .6, 34.0),
      (.22, .59, 46.0),
      (.36, .61, 30.0),
      (.93, .56, 38.0),
    ]) {
      _fir(canvas, Offset(width * x, _tall * foot), tall, colors.farFir);
    }
    canvas.drawPath(
      _slope(width, (.8, .7, .8, .74)),
      Paint()..color = colors.nearHill,
    );
    _fir(canvas, Offset(width * .17, _tall * .84), 62, colors.nearFir);
    canvas.restore();
    _fade(canvas, bounds, const [0, 1, 1, 0], const [0, .16, .4, .95]);
    _fade(canvas, bounds, const [1, 1, 0], const [0, .8, 1], across: true);
    canvas.restore();
  }

  /// The ground under a curve through these heights, as shares of [_tall].
  Path _slope(double width, (double, double, double, double) heights) {
    final (start, first, second, end) = heights;
    return Path()
      ..moveTo(0, _tall * start)
      ..cubicTo(
        width * .3,
        _tall * first,
        width * .56,
        _tall * second,
        width,
        _tall * end,
      )
      ..lineTo(width, _tall)
      ..lineTo(0, _tall)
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
  void _fir(Canvas canvas, Offset foot, double tall, Color color) {
    final path = Path();
    for (final (top, bottom, half) in const [
      (1.0, .56, .17),
      (.76, .3, .24),
      (.5, .04, .31),
    ]) {
      final wide = half * tall;
      final low = foot.dy - bottom * tall;
      path
        ..moveTo(foot.dx, foot.dy - top * tall)
        ..quadraticBezierTo(
          foot.dx + wide * .4,
          low - tall * .16,
          foot.dx + wide,
          low,
        )
        ..quadraticBezierTo(foot.dx, low + tall * .07, foot.dx - wide, low)
        ..quadraticBezierTo(
          foot.dx - wide * .4,
          low - tall * .16,
          foot.dx,
          foot.dy - top * tall,
        );
    }
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_LandPainter old) => old.colors != colors;
}
