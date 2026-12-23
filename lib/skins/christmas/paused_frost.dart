import 'package:material_ui/material_ui.dart';

import '../../ui/core/motion.dart';
import 'baked.dart';
import 'clock.dart';
import 'colors.dart';
import 'frost.dart';
import 'mist.dart';

/// A paused video ices over at the edges; playing on clears it.
class PausedFrost extends StatelessWidget {
  const PausedFrost({
    super.key,
    required this.clock,
    required this.paused,
    required this.mist,
  });
  final SkinClock clock;
  final bool paused;
  final bool mist;

  /// How large a corner of frost is.
  static const _corner = Size(250, 190);

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: paused ? 1 : 0),
    duration: motionOpacityDuration(context, paused ? 900 : 260),
    curve: paused ? MotionCurves.fade : MotionCurves.exitForward,
    // Gone from the tree while the video plays, so it costs nothing then.
    builder: (_, shown, child) => shown == 0
        ? const SizedBox.expand()
        : IgnorePointer(
            child: Opacity(opacity: shown, child: child),
          ),
    child: LayoutBuilder(
      builder: (context, constraints) {
        // The small window has no room for it.
        if (constraints.maxWidth < 560) return const SizedBox.expand();
        return Stack(
          fit: StackFit.expand,
          children: [
            if (mist)
              MistPane(
                clock: clock,
                shape: MistShape.picture,
                color: ChristmasColors.mistOnVideo,
              ),
            for (final corner in const [
              Alignment.topLeft,
              Alignment.topRight,
              Alignment.bottomLeft,
              Alignment.bottomRight,
            ])
              Align(
                alignment: corner,
                child: SizedBox.fromSize(
                  size: _corner,
                  child: Transform.flip(
                    flipX: corner.x > 0,
                    flipY: corner.y > 0,
                    child: Baked(
                      FrostPainter(
                        ferns: _ferns,
                        color: ChristmasColors.frostOnVideo,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    ),
  );

  /// For the top left corner; the others mirror it.
  static final List<Fern> _ferns = [
    for (final edge in Axis.values) ...frostAlong(edge, length: 78),
  ];
}
