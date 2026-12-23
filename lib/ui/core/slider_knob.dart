import 'package:material_ui/material_ui.dart';

import 'skin.dart';

/// The thumb of every slider: a knob raised off its track on a close
/// shadow, with a hairline so a white knob keeps its edge on a pale track.
/// Under the pointer or while dragged it swells a little along the track,
/// and settles back when let go.
class SliderKnob extends SliderComponentShape {
  const SliderKnob({this.radius = 8, this.face});
  final double radius;

  /// What a skin draws on the knob.
  final KnobFace? face;

  static final _contact = Paint()
    ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1);
  static final _ambient = Paint()
    ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.5);
  static final _fill = Paint();
  static final _hairline = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = .5;

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) =>
      Size.fromRadius(radius);

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final canvas = context.canvas;
    final enabled = enableAnimation.value;
    final knob = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: center,
        width: 2 * radius * (1 + .18 * activationAnimation.value),
        height: 2 * radius,
      ),
      Radius.circular(radius),
    );
    final color = Color.lerp(
      sliderTheme.disabledThumbColor,
      sliderTheme.thumbColor,
      enabled,
    )!;
    canvas
      ..drawRRect(
        knob.shift(const Offset(0, 1)),
        _contact..color = Colors.black.withValues(alpha: .2 * enabled),
      )
      ..drawRRect(
        knob.shift(const Offset(0, 1.5)),
        _ambient..color = Colors.black.withValues(alpha: .12 * enabled),
      )
      ..drawRRect(knob, _fill..color = color)
      ..drawRRect(
        knob.deflate(.25),
        _hairline..color = Colors.black.withValues(alpha: .1),
      );
    // Rolls along its track.
    if (enabled == 1) face?.call(canvas, knob, color, value * 4);
  }
}
