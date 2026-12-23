import 'package:flutter/material.dart';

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
  Widget build(BuildContext context) => LinearProgressIndicator(
    value: value,
    minHeight: height,
    color: color,
    backgroundColor: track,
    borderRadius: rounded ? pillBorderRadius : null,
    semanticsLabel: semanticsLabel,
  );
}
