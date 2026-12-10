import 'package:flutter/material.dart';

import '../core/byte_units.dart';
import '../core/motion.dart';
import '../core/selection_controls.dart';
import '../core/theme.dart';

/// Floats at the foot of the cache page while several rows are picked:
/// how many and how large, with the way to delete them or let them go. It
/// keeps showing where the page has scrolled away from the picks.
class CacheSelectionBar extends StatefulWidget {
  const CacheSelectionBar({
    super.key,
    required this.count,
    required this.bytes,
    required this.onDelete,
    required this.onClear,
  });

  /// Shown from two picks; one row is acted on from its own buttons.
  static bool shows(int count) => count > 1;

  final int count;
  final int bytes;
  final VoidCallback onDelete;
  final VoidCallback onClear;

  @override
  State<CacheSelectionBar> createState() => _CacheSelectionBarState();
}

class _CacheSelectionBarState extends State<CacheSelectionBar> {
  /// The picks last shown, kept while the bar leaves so its count does not
  /// drop to the one or none left.
  late int _count = widget.count;
  late int _bytes = widget.bytes;

  @override
  void didUpdateWidget(CacheSelectionBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!CacheSelectionBar.shows(widget.count)) return;
    _count = widget.count;
    _bytes = widget.bytes;
  }

  @override
  Widget build(BuildContext context) {
    final visible = CacheSelectionBar.shows(widget.count);
    final reduced = motionReduced(context);
    return IgnorePointer(
      ignoring: !visible,
      child: MotionToggle(
        shown: visible,
        enter: 220,
        exit: 120,
        builder: (context, animation, _) {
          final t = animation.value.clamp(0.0, 1.0);
          if (t == 0 && !visible) return const SizedBox.shrink();
          if (reduced) {
            return Opacity(
              opacity: Curves.easeOut.transform(t),
              child: _surface(context, 1, 0),
            );
          }
          final reversing = motionReversing(animation);
          // The bar settles in the first half; its buttons follow from a
          // tenth in, sliding the last 8 pixels.
          final surfaceOpacity = reversing
              ? MotionCurves.exit.transform(t)
              : Curves.easeOut.transform((t / 0.45).clamp(0.0, 1.0));
          final surfaceP = reversing
              ? MotionCurves.exit.transform(t)
              : MotionCurves.standard.transform((t / 0.52).clamp(0.0, 1.0));
          final buttonsP = reversing
              ? MotionCurves.exit.transform(t)
              : MotionCurves.standard.transform(
                  ((t - 0.10) / 0.90).clamp(0.0, 1.0),
                );
          return Opacity(
            opacity: surfaceOpacity,
            child: Transform.translate(
              offset: Offset(0, 4 * (1 - surfaceP)),
              child: Transform.scale(
                scale: 0.96 + 0.04 * surfaceP,
                child: _surface(
                  context,
                  reversing ? buttonsP : 0.72 + 0.28 * buttonsP,
                  reversing ? 0 : -8 * (1 - buttonsP),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _surface(
    BuildContext context,
    double buttonsOpacity,
    double buttonsSlide,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: menuSurface(context),
      elevation: 3,
      shadowColor: Theme.of(context).popupMenuTheme.shadowColor,
      shape: const RoundedRectangleBorder(borderRadius: panelBorderRadius),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Gap.lg, Gap.sm, Gap.sm, Gap.sm),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '已选 $_count 项',
              style: const TextStyle(fontSize: FontSize.body),
            ),
            if (_bytes > 0) ...[
              const SizedBox(width: Gap.sm),
              Text(
                ByteUnitsScope.of(context).format(_bytes),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
            const SizedBox(width: Gap.lg),
            Opacity(
              opacity: buttonsOpacity,
              child: Transform.translate(
                offset: Offset(buttonsSlide, 0),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextButton(
                      onPressed: widget.onClear,
                      child: const Text('取消选择'),
                    ),
                    const SizedBox(width: Gap.xs),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: scheme.errorContainer,
                        foregroundColor: scheme.onErrorContainer,
                      ),
                      onPressed: widget.onDelete,
                      icon: const Icon(Icons.delete_outline, size: 18),
                      label: const Text('删除'),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
