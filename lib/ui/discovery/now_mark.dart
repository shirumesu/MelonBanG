import 'package:material_ui/material_ui.dart';

import '../core/theme.dart';

/// The present moment on the line of a timeline.
class NowDot extends StatelessWidget {
  const NowDot({super.key});

  @override
  Widget build(BuildContext context) => Container(
    width: 12,
    height: 12,
    decoration: BoxDecoration(
      color: coral,
      shape: BoxShape.circle,
      boxShadow: [
        BoxShadow(color: coral.withValues(alpha: .25), spreadRadius: 3),
      ],
    ),
  );
}

/// From [NowDot] across the timeline, between what aired and what has not.
class NowRule extends StatelessWidget {
  const NowRule({super.key});

  @override
  Widget build(BuildContext context) =>
      Container(height: Stroke.hairline, color: coral.withValues(alpha: .45));
}
