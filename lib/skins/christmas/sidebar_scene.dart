import 'package:material_ui/material_ui.dart';

import '../../ui/core/theme.dart';
import 'art.dart';
import 'baked.dart';
import 'clock.dart';
import 'colors.dart';
import 'ice_flowers.dart';
import 'land.dart';
import 'mist.dart';
import 'snow/drift.dart';
import 'snow/flake.dart';

/// What is outside the window in the sidebar's empty middle: a lit fir in the
/// snow before a wood on the hills, behind glass with ice crystals on it.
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

  /// At this height the crystals are as large as they get.
  static const _tall = 340.0;

  /// Gathered at the glass's left edge, fewer and fainter away from it.
  static List<IceFlower> _flowers(double tall) {
    final fit = (tall / _tall).clamp(.6, 1.0);
    IceFlower at(
      double x,
      double y,
      double radius,
      double turn,
      double strength,
    ) => (
      at: Offset(x, y * tall),
      radius: radius * fit,
      turn: turn,
      strength: strength,
    );
    return [
      at(16, .27, 34, .2, 1),
      at(66, .14, 14, .5, .75),
      at(38, .49, 19, .05, .8),
      at(86, .34, 9, .3, .6),
      at(12, .62, 11, .4, .6),
      at(182, .1, 11, .15, .5),
      at(150, .25, 7, .45, .4),
    ];
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.maxHeight < _least) return const SizedBox.expand();
      final colors = ChristmasColors.of(context);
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
                Baked(LandPainter(colors, lamp: 84, fades: true)),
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
                Baked(
                  IceFlowersPainter(
                    color: colors.frost,
                    flowers: _flowers(constraints.maxHeight),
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
