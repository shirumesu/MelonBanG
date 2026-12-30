import 'package:material_ui/material_ui.dart';

import 'motion.dart';

/// Fades the edges of a scrolling [child] into [color] wherever more
/// content lies beyond, so a list or a row cut off by its panel reads as one
/// that scrolls. Drawn over the list rather than masking it, which would need
/// an offscreen layer.
class ScrollEdgeFade extends StatefulWidget {
  const ScrollEdgeFade({
    super.key,
    required this.child,
    this.color,
    this.axis = Axis.vertical,
  });
  final Widget child;

  /// The way [child] scrolls; what scrolls the other way, or within what
  /// scrolls, does not count.
  final Axis axis;

  /// The panel behind the list; [ColorScheme.surface] by default.
  final Color? color;

  @override
  State<ScrollEdgeFade> createState() => _ScrollEdgeFadeState();
}

class _ScrollEdgeFadeState extends State<ScrollEdgeFade> {
  static const _depth = 18.0;

  final ValueNotifier<bool> _before = ValueNotifier(false);
  final ValueNotifier<bool> _after = ValueNotifier(false);

  bool _update(int depth, ScrollMetrics metrics) {
    if (depth == 0 && metrics.axis == widget.axis) {
      _before.value = metrics.extentBefore > 1;
      _after.value = metrics.extentAfter > 1;
    }
    return false;
  }

  @override
  void dispose() {
    _before.dispose();
    _after.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? Theme.of(context).colorScheme.surface;
    final down = widget.axis == Axis.vertical;
    final start = down ? Alignment.topCenter : Alignment.centerLeft;
    final end = down ? Alignment.bottomCenter : Alignment.centerRight;
    Widget edge(ValueNotifier<bool> shown, bool first) => Positioned(
      left: down || first ? 0 : null,
      right: down || !first ? 0 : null,
      top: !down || first ? 0 : null,
      bottom: !down || !first ? 0 : null,
      height: down ? _depth : null,
      width: down ? null : _depth,
      child: IgnorePointer(
        child: ValueListenableBuilder(
          valueListenable: shown,
          builder: (context, value, child) => AnimatedOpacity(
            opacity: value ? 1 : 0,
            duration: motionOpacityDuration(context, 150),
            child: child,
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: first ? start : end,
                end: first ? end : start,
                colors: [color, color.withValues(alpha: 0)],
              ),
            ),
          ),
        ),
      ),
    );
    return Stack(
      children: [
        NotificationListener<ScrollMetricsNotification>(
          onNotification: (notification) =>
              _update(notification.depth, notification.metrics),
          child: NotificationListener<ScrollUpdateNotification>(
            onNotification: (notification) =>
                _update(notification.depth, notification.metrics),
            child: widget.child,
          ),
        ),
        edge(_before, true),
        edge(_after, false),
      ],
    );
  }
}
