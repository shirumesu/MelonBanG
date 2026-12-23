import 'package:material_ui/material_ui.dart';

import 'skin.dart';
import 'theme.dart';

/// How far something is, as a line [height] high: running back and forth
/// while [value] is null. Filled in the primary colour on the theme's track
/// unless [color] and [track] say otherwise. [rounded] ends suit a line
/// standing on its own; one along an edge keeps them square.
class ProgressLine extends StatelessWidget {
  const ProgressLine({
    super.key,
    this.value,
    this.height = 4,
    this.color,
    this.track,
    this.rounded = false,
    this.semanticsLabel,
  });
  final double? value;
  final double height;
  final Color? color;
  final Color? track;
  final bool rounded;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final filled = value;
    final line = LinearProgressIndicator(
      value: filled,
      minHeight: height,
      color: color,
      backgroundColor: track,
      borderRadius: rounded ? pillBorderRadius : null,
      semanticsLabel: semanticsLabel,
    );
    final fill = SkinScope.lookOf(context)?.progress?.call(height);
    if (fill == null || filled == null) return line;
    return CustomPaint(
      foregroundPainter: _Filled(filled.clamp(0, 1), fill, rounded: rounded),
      child: line,
    );
  }
}

/// What a skin fills the line with, over its plain colour.
class _Filled extends CustomPainter {
  const _Filled(this.value, this.fill, {required this.rounded});
  final double value;
  final ProgressFill fill;
  final bool rounded;

  @override
  void paint(Canvas canvas, Size size) => fill(
    canvas,
    RRect.fromRectAndRadius(
      Offset.zero & Size(size.width * value, size.height),
      rounded ? Radius.circular(size.height / 2) : Radius.zero,
    ),
  );

  @override
  bool shouldRepaint(_Filled old) =>
      old.value != value || old.fill != fill || old.rounded != rounded;
}
